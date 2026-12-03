#!/usr/bin/env python3
"""CI only: does a change edit what orchestrates App's macOS jobs? (gatefold#630)

    python3 -I scripts/ci-orchestration.py <file with changed paths, one per line>   # prints "yes" or "no"
    python3 -I scripts/ci-orchestration.py <file> --base <rev> --head <rev>        # "yes", "canary" or "no"
    python3 -I scripts/ci-orchestration.py --selftest

A pull request runs no macOS shard (app.yml's `native`), so a change to what those jobs run would first run on main,
where a mistake turns main red. Such a change runs them on its own pull request (fast-honest-ci 2.5: shared files run
everything). An empty or unreadable list fails closed: "yes".

With --base and --head, "what they run" is read from the workflows on both sides (macos_map), not kept by hand: App's
macOS jobs, the jobs they need and that need them, the workflows they call and the actions they use, the scripts named
in those and what each loads. A Linux-only script, another workflow, a comment, app.yml's run-level concurrency or a
job no macOS job is tied to is not orchestration (2026-12-01: #822 changed App's concurrency group and two Linux-only
scripts, and would have run every macOS shard). A macOS step that runs a file the map can't place is a problem: the
answer falls back to the fixed list below, and `check` (in `CI scripts, offline`) fails. A change that reaches them but
not how a shard runs (helpers they run or load, a step of a job of theirs that isn't a shard, a workflow they call other
than ui-tests.yml) answers "canary": one shard per device runs, not every shard, and main's full run is its full test.
So does one to the lane a shard waits in (the `lane` app.yml passes it, a matrix entry's lane, the lane group), a retry
caller (retry-<group>, which runs only after a shard failed) or the shard job's steps after "This shard's tests" (what
it reports), and an input's description runs nothing. One that changes how a shard runs (the runner, the simulator,
the app's build, the test harness: the shard job's keys and its steps through its tests, its other inputs, or what else
app.yml passes it) answers "shards": the full suite runs on its pull request, since it can break every shard and a red
main holds back every TestFlight build.

    python3 -I scripts/ci-orchestration.py reaches <file> --base <rev> --head <rev> --jobs unit,unit-retry,build

"yes" when the change reaches those App jobs (their own steps, the workflow's keys, a file they run or load), so a
canary runs the unit tests and the Release build only when it reaches them.

    python3 -I scripts/ci-orchestration.py check   # this checkout's map; fails on a run it can't place

    python3 -I scripts/ci-orchestration.py <changed paths file> --base <rev> --head <rev>

With the pull request's base and head, a change to the UI shard lists alone is a test change, not orchestration
(gatefold#639): adding a test class to a shard's `tests`, `skip` or `pr_tests` in app.yml, its `pr_when` (one of the
changes job's groups), its `timeout`, the comments
among the matrix entries, the store scripts/ci-shards/ (one file per test) and scripts/ci-shards.unrun. Such a pull
request runs no macOS shard, like any app change: `CI scripts, offline` runs scripts/ci-shards.py check on it (every
listed test exists, each runs in one shard per device, every UI test runs on main or is in scripts/ci-shards.unrun,
and every test has a slowest pass in the store, from which `changes` derives the timeouts), and the class runs in its
shard on main. Anything else in app.yml is
orchestration: a step, a job, a shard added, removed or renamed, a lane, `cold`, the caller's inputs, a list, group or
timeout that isn't plain names, a known group or digits. app.yml is read at the merge base of base and head (the diff's own
range) and at head; a side git can't read fails closed.
"""
import os
import re
import subprocess
import sys

ORCHESTRATION = re.compile(
    r"^(\.github/(workflows/(app|ui-tests)\.yml|actions/.+|scripts/.+)|scripts/ci-[^/]+|scripts/ci-shards/.+)$"
)


APP = ".github/workflows/app.yml"
# Data, not orchestration: scripts/ci-shards.py check judges them on the pull request. The store's files, its README
# and the unrun file; the one-file lists the store replaced stay data too, for a branch from before it (check fails on
# them and says to run `write`).
DATA = {"scripts/ci-shards.expect", "scripts/ci-shards.times", "scripts/ci-shards.unrun"}
DATA_DIR = "scripts/ci-shards/"
LISTS = {"tests", "skip", "pr_tests"}
# The groups the changes job writes to `fired`; a shard's `pr_when` names one. A new group is a step change, so
# orchestration.
GROUPS = {"smoke", "place-undo", "place-jumps", "taps"}
NAMES = re.compile(r"^[A-Za-z0-9_/ ]*$")  # class or Class/test names, "none", or nothing


class NotLists(Exception):
    pass


def unquote(value):
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        value = value[1:-1]
    return value


def normalized(text):
    """app.yml without each UI shard's lists (`tests`, `skip`, `pr_tests`), `pr_when`, `timeout` and the comments
    among the matrix entries, so two versions that differ in those alone compare equal; scripts/ci-shards.py check
    judges what they hold. A list that isn't plain names, a `pr_when` that isn't one of GROUPS or a timeout that isn't
    digits raises NotLists."""
    out, chunk = [], []

    def flush():
        body = "\n".join(chunk)
        out.extend(entries(chunk) if "uses: ./.github/workflows/ui-tests.yml" in body else chunk)
        chunk.clear()

    inside = False
    for line in text.splitlines():
        if line.startswith("jobs:"):
            flush()
            inside = True
            out.append(line)
            continue
        if inside and re.match(r"  [A-Za-z0-9_-]+:\s*$", line):
            flush()
        chunk.append(line)
    flush()
    return "\n".join(out)


def entries(lines):
    """A shard job's lines with its matrix `include:` entries normalized (see normalized)."""
    out, region, key_indent, folding = [], None, None, None
    for line in lines:
        stripped, indent = line.strip(), len(line) - len(line.lstrip())
        if folding is not None:
            key, words, at = folding
            if not stripped or indent > at:
                words.append(stripped)
                continue
            names(" ".join(words))
            folding = None
        if region is None:
            out.append(line)
            if re.match(r"\s*include:\s*$", line):
                region = indent
            continue
        if not stripped or stripped.startswith("#"):
            continue  # a blank line or a comment among the entries
        if indent <= region:
            region = None
            out.append(line)
            continue
        m = re.match(r"(\s*)- shard:\s*(.+)$", line)
        if m:
            key_indent = indent + 2
            shard = unquote(re.sub(r"\s+#.*$", "", m.group(2)))
            out.append(f"{m.group(1)}- shard: {shard}")
            continue
        m = re.match(r"\s*([A-Za-z_]+):\s*(.*)$", line)
        if m and indent == key_indent and m.group(1) in LISTS:
            value = m.group(2).strip()
            if value in (">-", ">", "|", "|-"):
                folding = (m.group(1), [], indent)
            else:
                names(unquote(value))
            continue
        if m and indent == key_indent and m.group(1) == "pr_when":
            if unquote(re.sub(r"\s+#.*$", "", m.group(2))) not in GROUPS:
                raise NotLists(f"pr_when {m.group(2).strip()}")
            continue
        if m and indent == key_indent and m.group(1) == "timeout":
            if not re.fullmatch(r"\d+(\s+#.*)?", m.group(2).strip()):
                raise NotLists(f"timeout {m.group(2).strip()}")
            continue
        out.append(line)
    if folding is not None:  # a folded list that ends the job
        names(" ".join(folding[1]))
    return out


def names(value):
    if not NAMES.match(value):
        raise NotLists(value)


def lists_only(base, head):
    """Do these two versions of app.yml differ only in the UI shard lists (see normalized)?"""
    if base is None or head is None:
        return False
    try:
        return normalized(base) == normalized(head)
    except NotLists:
        return False


def touches(paths, read=None, listing=None):
    """Does this change edit what App's macOS jobs run? `read(path, side)` gives a file's text at "base" or "head"
    (None when it can't), `listing(side)` every file there. With both, the answer comes from the workflows on each side
    (macos_map); without them, or when the map has a problem, every CI script, action and app.yml edit counts, as
    before."""
    return answer(paths, read, listing) != "no"


def answer(paths, read=None, listing=None):
    """"no": nothing App's macOS jobs run changed. "canary": what they run changed, but not how a shard runs (a helper
    they run or load, a step of a job of theirs that isn't a shard, a workflow they call other than the shards'), so
    one shard per device runs and main's full run is the full test. "shards": how a shard runs changed (the shard job
    in ui-tests.yml, its inputs there, or what app.yml passes it): the full suite on the pull request. "yes": app.yml's
    own keys changed, or it can't tell: the full suite."""
    paths = [p.strip() for p in paths if p.strip()]
    if not paths:
        return "yes"
    if read is None or listing is None:
        return "yes" if legacy(paths, read) else "no"
    files = {side: listing(side) for side in ("base", "head")}
    maps = {side: macos_map(lambda path, side=side: read(path, side), files[side]) for side in ("base", "head")}
    if any(problems for _, problems in maps.values()):
        return "yes" if legacy(paths, read) else "no"
    mapped = maps["base"][0] | maps["head"][0]
    helpers = False
    for p in paths:
        if p in DATA or p.startswith(DATA_DIR):
            continue
        before, after = read(p, "base"), read(p, "head")
        if p == APP:
            if lists_only(before, after):
                continue
            kind = app_change(before, after, lambda f: read(f, "base"), lambda f: read(f, "head"))
            if kind in ("yes", "shards"):
                return kind
            helpers = helpers or kind == "canary"
            continue
        if not in_map(p, mapped):
            continue
        if p == SHARDS:
            kind = shards_change(before, after)
            if kind == "shards":
                return kind
            helpers = helpers or kind == "canary"
            continue
        if p.startswith((WORKFLOWS, ACTIONS)) and before is not None and after is not None and code(before) == code(after):
            continue  # only comments changed
        helpers = True  # a helper, or a workflow App's macOS side calls that isn't the shards'
    return "canary" if helpers else "no"


SHARDS = ".github/workflows/ui-tests.yml"


def job_key(body, key):
    """The lines of a job's `key:` (at the job's own indent) and what is nested under it."""
    out, inside = [], False
    for line in (body or "").splitlines():
        if re.match(rf"    {key}:", line):
            inside = True
        elif inside and line.strip() and not line.lstrip().startswith("#") and len(line) - len(line.lstrip()) <= 4:
            inside = False
        if inside:
            out.append(line)
    return "\n".join(out)


def without_key(body, key):
    drop = set(job_key(body, key).splitlines())
    return "\n".join(line for line in (body or "").splitlines() if line not in drop)


def side_parts(text, read):
    """side_text in parts: (the workflow's own keys but its run-level concurrency, {macOS-side job: its code}), without
    comments or the shard lists."""
    text = normalized(text)
    top, _ = workflow_parts(text)
    kept, skipping = [], False
    for line in top:
        if re.match(r"concurrency:", line):
            skipping = True
            continue
        if skipping and (not line.strip() or line[0] in " \t#"):
            continue
        skipping = False
        kept.append(line)
    jobs, side = macos_side(text, read)
    return code("\n".join(kept)), {name: code(jobs[name]) for name in side}


def caller_inputs(body, lane=True):
    """What app.yml passes a shard: the workflow it calls, whether it runs (its `if`), its inputs and the matrix they're
    drawn from; with lane=False, without the `lane` input and the matrix entries' `lane:`, which pick only the lane
    group it waits in."""
    text = "\n".join(code(job_key(body, key)) for key in ("uses", "if", "with", "strategy"))
    if lane:
        return text
    return "\n".join(line for line in text.splitlines()
                     if not re.match(r"      lane:", line) and not re.match(r"\s+lane: \d+\s*$", line))


# The shard job's step that runs its tests: the steps after it only report (why a test failed, the logs, the uploads).
TESTS_STEP = "      - name: This shard's tests"
RETRY_CALLER = re.compile(r"retry-")


def lane_in_group_only(text):
    """Does the shards' workflow read `inputs.lane` in its jobs' lane groups (`concurrency`) alone? Unreadable: no."""
    if text is None:
        return False
    _, jobs = workflow_parts(text)
    return all("inputs.lane" not in code(without_key(body, "concurrency")) for body in jobs.values())


def through_tests(body):
    """The shard job up to and including its tests step (its keys, setup, the simulator and the tests), or None when
    it has no tests step."""
    lines = code(body).splitlines()
    at = next((i for i, line in enumerate(lines) if line.rstrip() == TESTS_STEP), None)
    if at is None:
        return None
    end = next((i for i in range(at + 1, len(lines)) if lines[i].startswith("      - ") or
                (lines[i].strip() and len(lines[i]) - len(lines[i].lstrip()) <= 4)), len(lines))
    return "\n".join(lines[:end])


def app_change(before, after, read_base, read_head):
    """How app.yml's macOS side changed: "same", "canary" (a job of it that isn't a shard caller, or when a shard job
    starts), "shards" (a shard caller's `if` or inputs, or a shard caller added or removed) or "yes" (the workflow's own keys,
    or a side that can't be read)."""
    if before is None or after is None:
        return "yes"
    try:
        top_b, jobs_b = side_parts(before, read_base)
        top_a, jobs_a = side_parts(after, read_head)
        all_b, all_a = workflow_parts(normalized(before))[1], workflow_parts(normalized(after))[1]
    except NotLists:
        return "yes"
    if top_b != top_a:
        return "yes"
    lanes_only = lane_in_group_only(read_base(SHARDS)) and lane_in_group_only(read_head(SHARDS))
    kind = "same"
    for name in sorted(set(jobs_b) | set(jobs_a)):
        if jobs_b.get(name) == jobs_a.get(name):
            continue
        bodies = [all_b.get(name), all_a.get(name)]
        callers = [b for b in bodies if b is not None and called(b) == SHARDS]
        # A retry caller (retry-<group>) runs only after a shard failed, so the full suite proves no more of it than a
        # canary does; a change to the lane a caller passes picks only the lane group its shard waits in, while the
        # shards' workflow reads it there alone.
        if callers and not RETRY_CALLER.match(name) and (
                len(callers) < 2 or caller_inputs(bodies[0], lane=not lanes_only) != caller_inputs(bodies[1], lane=not lanes_only)):
            return "shards"
        kind = "canary"
    return kind


def undescribed(lines):
    """A workflow's keys without comments or its inputs' `description:` (and a folded one's lines): they document."""
    out, at = [], None
    for line in code("\n".join(lines)).splitlines():
        indent = len(line) - len(line.lstrip())
        if at is not None and (not line.strip() or indent > at):
            continue
        at = None
        if re.match(r"\s+description:", line):
            at = indent
            continue
        out.append(line)
    return "\n".join(out)


def shards_change(before, after):
    """How ui-tests.yml changed: "same" (comments), "canary" (a job that doesn't run the shard, or the lane group the
    shard job waits in) or "shards" (its inputs or the shard job, the one on a Mac; unreadable: "shards")."""
    if before is None or after is None:
        return "shards"
    top_b, jobs_b = workflow_parts(before)
    top_a, jobs_a = workflow_parts(after)
    if undescribed(top_b) != undescribed(top_a):
        return "shards"
    kind = "same"
    for name in sorted(set(jobs_b) | set(jobs_a)):
        b, a = jobs_b.get(name), jobs_a.get(name)
        if code(b) == code(a):
            continue
        mac = any(x is not None and not (job_field(x, "runs-on") or "").startswith("ubuntu") for x in (b, a))
        if mac and (b is None or a is None or code(without_key(b, "concurrency")) != code(without_key(a, "concurrency"))):
            # Only the steps after its tests step changed (what it reports): the canary runs them on each device.
            before = b and through_tests(without_key(b, "concurrency"))
            if before is None or before != (a and through_tests(without_key(a, "concurrency"))):
                return "shards"
        kind = "canary"
    return kind


def reaches(paths, read, listing, jobs):
    """Does this change reach these App jobs: their own text in app.yml, the workflow's own keys, or a file they run or
    load (macos_map over those jobs alone)? Anything it can't tell: yes."""
    paths = [p.strip() for p in paths if p.strip()]
    if not paths or read is None or listing is None:
        return True
    files = {side: listing(side) for side in ("base", "head")}
    maps = {side: macos_map(lambda path, side=side: read(path, side), files[side], only=jobs) for side in ("base", "head")}
    if any(problems for _, problems in maps.values()):
        return True
    mapped = maps["base"][0] | maps["head"][0]
    for p in paths:
        if p in DATA or p.startswith(DATA_DIR):
            continue
        before, after = read(p, "base"), read(p, "head")
        if p == APP:
            if before is None or after is None:
                return True
            try:
                top_b, jobs_b = side_parts(before, lambda f: read(f, "base"))
                top_a, jobs_a = side_parts(after, lambda f: read(f, "head"))
            except NotLists:
                return True
            if top_b != top_a or any(jobs_b.get(j) != jobs_a.get(j) for j in jobs):
                return True
            continue
        if not in_map(p, mapped):
            continue
        if p.startswith((WORKFLOWS, ACTIONS)) and before is not None and after is not None and code(before) == code(after):
            continue
        return True
    return False


# What App's macOS jobs run (gatefold#630, narrowed 2026-12-01). Read from the workflows on each side of the change, not
# kept by hand: App's macOS jobs (a job on a runner that isn't ubuntu-*, or one calling a workflow that has one), the
# jobs they need and the jobs that need them (the plan before them, the gates and retries after), every workflow they
# call and every action they use, whole; the scripts named in those, and what each script loads.
WORKFLOWS = ".github/workflows/"
ACTIONS = ".github/actions/"
SCRIPT_DIRS = ("scripts/", ".github/scripts/")
REF = re.compile(r"(?:\.github/)?scripts/[A-Za-z0-9_./-]*[A-Za-z0-9_-]")
# A command that runs a file: the file it names. And any name with a script's extension, wherever it stands.
RUNS = re.compile(r"""(?<![\w/-])(?:python3?|bash|sh|zsh|node|ruby|swift|source)\s+(?:-[A-Za-z]+\s+)*["']?([^\s"';|&)<>]+)""")
SCRIPT_NAME = re.compile(r"[A-Za-z0-9_$./{}-]*[A-Za-z0-9_-]\.(?:py|sh|mjs|js|rb)\b")
OUTSIDE = ("$RUNNER_TEMP", "${RUNNER_TEMP}", "$HOME", "${HOME}", "~", "/tmp", "/usr", "/opt", "/bin", "/Applications",
           "$(", "$TMPDIR", "${TMPDIR}")
LITERAL = re.compile(r"""["']([A-Za-z0-9_./-]*?[A-Za-z0-9_-]+\.[A-Za-z]+)["']""")
WORD = re.compile(r"[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.[A-Za-z]+")


def code(text):
    """Text without its comment lines (YAML's and the shell's in run blocks): they run nothing."""
    return "\n".join(line for line in (text or "").splitlines() if not line.strip().startswith("#"))


def workflow_parts(text):
    """(the lines outside `jobs:`, {job id: its lines}), by indentation."""
    top, jobs, current, inside = [], {}, None, False
    for line in text.splitlines():
        if re.match(r"jobs:\s*$", line):
            inside = True
            continue
        if inside and re.match(r"[^\s#]", line):
            inside, current = False, None
        if not inside:
            top.append(line)
            continue
        m = re.match(r"  ([A-Za-z0-9_-]+):\s*$", line)
        if m:
            current = m.group(1)
            jobs[current] = []
        elif current:
            jobs[current].append(line)
    return top, {name: "\n".join(lines) for name, lines in jobs.items()}


def job_field(body, key):
    m = re.search(rf"^    {key}:[ \t]*(.*)$", body, re.M)
    return m.group(1).strip() if m else None


def job_needs(body):
    value = job_field(body, "needs")
    if value is None:
        return []
    if value == "":
        return re.findall(r"^      - ([A-Za-z0-9_-]+)", body.split("    needs:", 1)[1], re.M)
    return [n.strip() for n in value.strip("[]").split(",") if n.strip()]


def called(body):
    uses = job_field(body, "uses") or ""
    return uses[2:].split("@")[0] if uses.startswith("./" + WORKFLOWS) else None


def has_macos(read, path, seen=()):
    """Does this workflow run a macOS job, itself or through one it calls? Unreadable: yes."""
    text = read(path)
    if text is None:
        return True
    for body in workflow_parts(text)[1].values():
        sub = called(body)
        if sub:
            if sub not in seen and has_macos(read, sub, seen + (path,)):
                return True
        elif not (job_field(body, "runs-on") or "").startswith("ubuntu"):
            return True
    return False


def macos_side(text, read):
    """The ids of the jobs in App that are macOS jobs, that they need, or that need them."""
    jobs = workflow_parts(text)[1]
    mac = set()
    for name, body in jobs.items():
        sub = called(body)
        if (has_macos(read, sub, (APP,)) if sub else not (job_field(body, "runs-on") or "").startswith("ubuntu")):
            mac.add(name)
    side, stack = set(mac), list(mac)
    while stack:
        for need in job_needs(jobs.get(stack.pop(), "")):
            if need in jobs and need not in side:
                side.add(need)
                stack.append(need)
    grew = True
    while grew:
        grew = False
        for name, body in jobs.items():
            if name not in side and set(job_needs(body)) & mac:
                mac.add(name)
                side.add(name)
                grew = True
    return jobs, side


def side_text(text, read):
    """What of app.yml the macOS jobs run with: the workflow's own keys but its run-level `concurrency:` (which group a
    run waits in, not what it runs), and the macOS side's jobs, without comments or the shard lists."""
    top, jobs = side_parts(text, read)
    return top + "\n" + "\n".join(f"{name}:\n{jobs[name]}" for name in sorted(jobs))


def macos_map(read, files, only=None):
    """(the paths App's macOS side runs or loads, problems). `read(path)` gives a file's text (None when it can't),
    `files` every file in the tree. A problem is a run the map can't place, so the map can't be trusted. `only`: map
    just these of App's jobs (`reaches`)."""
    if files is None:
        return set(), ["no listing of the tree"]
    text = read(APP)
    if text is None:
        return set(), [f"{APP} is unreadable"]
    try:
        jobs, side = macos_side(text, read)
    except NotLists as e:
        return set(), [f"{APP}: {e}"]
    if only is not None:
        side = {name for name in side if name in only}
    dirs = {"/".join(f.split("/")[:i]) for f in files for i in range(1, f.count("/") + 1)}

    def place(ref):
        ref = ref.strip("\"'").rstrip("/.")
        for prefix in ("$GITHUB_WORKSPACE/", "${GITHUB_WORKSPACE}/", "./"):
            if ref.startswith(prefix):
                ref = ref[len(prefix):]
        if ref in files or ref in dirs:
            return ref
        at = ref.find("scripts/")
        if at >= 0:
            ref = ref[at - 8:] if ref[max(0, at - 8):at] == ".github/" else ref[at:]
            if ref in files or ref in dirs:
                return ref
        return None

    texts = [code(jobs[name]) for name in side]
    mapped, problems = set(), []
    queue = [called(jobs[name]) for name in side if called(jobs[name])]
    while queue:
        path = queue.pop()
        if path in mapped:
            continue
        mapped.add(path)
        body = read(path)
        if body is None:
            problems.append(f"{path} is unreadable")
            continue
        texts.append(code(body))
        queue += [called(b) for b in workflow_parts(body)[1].values() if called(b)]
    i = 0
    while i < len(texts):  # the actions they use, and the actions those use
        for action in re.findall(r"uses: \./(\.github/actions/[A-Za-z0-9_.-]+)", texts[i]):
            if action not in mapped:
                mapped.add(action)
                body = read(action + "/action.yml") or read(action + "/action.yaml")
                if body is None:
                    problems.append(f"{action} has no readable action.yml")
                else:
                    texts.append(code(body))
        i += 1
    for t in texts:
        for ref in REF.findall(t):
            if place(ref):
                mapped.add(place(ref))
        for ran in RUNS.findall(t):
            if ran.startswith(OUTSIDE) or ("/" not in ran and not SCRIPT_NAME.fullmatch(ran)):
                continue
            if place(ran):
                mapped.add(place(ran))
            else:
                problems.append(f"a macOS-side step runs {ran}, which the map can't place")
    # What the mapped scripts load: a quoted file name in a Python script (outside its selftest), any file name on a
    # shell script's lines, that exists beside it or in a scripts folder.
    stack = [p for p in mapped if p.endswith((".py", ".sh"))]
    while stack:
        path = stack.pop()
        body = read(path)
        if body is None or not path.startswith(SCRIPT_DIRS):
            continue
        names = LITERAL.findall(body.split("\ndef selftest", 1)[0]) if path.endswith(".py") else WORD.findall(code(body))
        for name in names:
            base = name.rsplit("/", 1)[-1]
            for cand in (name, f"{path.rsplit('/', 1)[0]}/{base}", f"scripts/{base}", f".github/scripts/{base}"):
                if cand.startswith(SCRIPT_DIRS) and cand in files and cand != path:
                    if cand not in mapped:
                        mapped.add(cand)
                        stack.append(cand)
                    break
    names = {p.rsplit("/", 1)[-1] for p in mapped} | {
        f.rsplit("/", 1)[-1] for f in files if any(f.startswith(d + "/") for d in mapped)}
    for t in texts:
        for name in SCRIPT_NAME.findall(t):
            if not name.startswith(OUTSIDE) and name.rsplit("/", 1)[-1] not in names:
                problems.append(f"a macOS-side step names {name}, which the map can't place")
    return mapped, sorted(set(problems))


# A helper can change what every shard runs (scripts/ci-shards.py expands the lists), and a canary runs two shards. So
# before a canary, every shard's list is expanded twice over the change's own tree: once with its scripts, and once with
# the base's versions of the scripts it changed (the lists' data, app.yml and scripts/ci-shards/, stay the change's).
# Any test a shard gains or loses that way, or an expansion that fails, runs the full suite instead.
EXPAND = ["python3", "-I", "scripts/ci-shards.py", "check", "--list"]


def expand(root):
    """Every "tier|device|test<TAB>shard" line ci-shards.py lists in this tree, or None when it fails."""
    try:
        out = subprocess.run(EXPAND, cwd=root, capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.SubprocessError):
        return None
    return sorted(out.stdout.splitlines()) if out.returncode == 0 else None


def lists_moved(root, changed, base_text, run=expand):
    """[how the shards' lists differ] between this tree and a copy with the changed scripts at the base's version
    (`base_text(path)`: their text there, None where the base has no such file). [] when they match."""
    import shutil
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        twin = os.path.join(tmp, "base")
        shutil.copytree(root, twin, ignore=shutil.ignore_patterns(".git"), symlinks=True)
        for path in changed:
            if not path.startswith(SCRIPT_DIRS):
                continue
            target = os.path.join(twin, path)
            text = base_text(path)
            if text is None:
                if os.path.lexists(target):
                    os.remove(target)
                continue
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with open(target, "w", encoding="utf-8") as fh:
                fh.write(text)
        head, base = run(root), run(twin)
    if head is None or base is None:
        return [f"the lists didn't expand ({'this change' if head is None else 'the base'}'s scripts)"]
    gained, lost = sorted(set(head) - set(base)), sorted(set(base) - set(head))
    return [f"+ {line}" for line in gained] + [f"- {line}" for line in lost]


def in_map(path, mapped):
    return any(path == m or path.startswith(m + "/") for m in mapped)


def legacy(paths, read):
    for p in paths:
        if not ORCHESTRATION.match(p):
            continue
        if read is not None and (p in DATA or p.startswith(DATA_DIR)):
            continue
        if read is not None and p == APP and lists_only(read(p, "base"), read(p, "head")):
            continue
        return True
    return False


def git_reader(base, head):
    """(read(path, side), listing(side)) from git: base is the merge base of base and head, as the pull request's
    diff is. Anything git can't give is None, which fails closed."""
    def git(*args):
        return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout

    try:
        revs = {"base": git("merge-base", base, head).strip(), "head": head}
    except (OSError, subprocess.CalledProcessError):
        return (lambda path, side: None), (lambda side: None)

    def read(path, side):
        try:
            return git("show", f"{revs[side]}:{path}")
        except Exception:  # noqa: BLE001 - anything unreadable (not UTF-8 too) fails closed
            return None

    def listing(side):
        try:
            return set(git("ls-tree", "-r", "--name-only", revs[side]).splitlines())
        except Exception:  # noqa: BLE001
            return None
    return read, listing


def check_tree():
    """`check`: map this checkout's App and fail on any run the map can't place, so a macOS-run script the map misses
    fails `CI scripts, offline` instead of skipping macOS on its next pull request."""
    try:
        files = set(subprocess.run(["git", "ls-files"], capture_output=True, text=True, check=True).stdout.splitlines())
    except (OSError, subprocess.CalledProcessError) as e:
        print(f"git ls-files failed: {e}")
        return 1

    def read(path):
        try:
            with open(path, encoding="utf-8") as fh:
                return fh.read()
        except (OSError, UnicodeDecodeError):
            return None
    mapped, problems = macos_map(read, files)
    for problem in problems:
        print(f"::error title=What App's macOS jobs run::{problem}: name the file as a repository path (scripts/...)")
    print(f"App's macOS side runs or loads {len(mapped)} paths; a pull request that changes one runs the macOS jobs:")
    print("\n".join(f"  {p}" for p in sorted(mapped)))
    for must in ("scripts/ci-simulator.py", "scripts/ci-retry.py", "scripts/ci-runner-faults.py", ".github/workflows/ui-tests.yml"):
        if must not in mapped:
            problems.append(must)
            print(f"::error title=What App's macOS jobs run::{must} runs in App's macOS jobs, but the map misses it")
    return 1 if problems else 0


def selftest():
    bad = 0

    def check(ok, what):
        nonlocal bad
        if not ok:
            bad += 1
            print("FAIL:", what)

    check(touches([".github/workflows/app.yml"]), "app.yml")
    check(touches([".github/workflows/ui-tests.yml"]), "ui-tests.yml")
    check(touches(["README.md", "scripts/ci-retry.py"]), "a CI script among others")
    check(touches([".github/actions/await-build/action.yml"]), "a composite action")
    check(touches(["scripts/ci-shards/AUITests/testOne"]), "the shard lists, one file per test")
    check(touches([]), "an empty list fails closed")
    check(not touches(["README.md", "docs/a.md", "Gatefold/Reader/ReaderPage.swift"]), "app code and docs")
    check(not touches([".github/workflows/panel.yml", "scripts/changelog.py"]), "other workflows and scripts")

    # Only the shard lists (gatefold#639: a new UI test class in a shard's `tests`, its timeout and the two data files
    # ran every macOS shard on the pull request, 17 full runs and 9,928 macOS min in one day). With both sides of
    # app.yml readable, a change to the lists alone is a test change, not orchestration.
    base = """name: App
jobs:
  changes:
    runs-on: ubuntu-latest
    steps:
      - run: |
          # a shell comment
          echo plan
  one:
    name: One (${{ matrix.shard }})
    needs: changes
    strategy:
      matrix:
        include:
          # Slowest first
          - shard: s1
            # 120 + 60
            tests: >-
              AUITests/testOne
              BUITests
            skip: ""
            pr_tests: none
            pr_when: smoke
            cold: false
            timeout: 54 # 30 + 2 x 3.0 + 5 + 12
            lane: 3
          - shard: s2
            tests: CUITests
            pr_tests: >-
              CUITests/testOne
            timeout: 50 # 30 + 2 x 1.0 + 5 + 12
            lane: 4
    uses: ./.github/workflows/ui-tests.yml
    with:
      device: "iPad Pro 13-inch"
      tests: ${{ matrix.tests }}
      timeout: ${{ matrix.timeout }}
"""
    app = ".github/workflows/app.yml"
    data = ["scripts/ci-shards/NewUITests/testOne", "scripts/ci-shards/BUITests/testTwo"]

    def sides(head, before=base):
        return lambda path, side: {"base": before, "head": head}[side] if path == app else ""

    added = base.replace("              BUITests\n", "              BUITests NewUITests\n").replace(
        "# 120 + 60", "# 120 + 60, and about 90 for the new class").replace(
        "timeout: 54 # 30 + 2 x 3.0 + 5 + 12", "timeout: 57 # 30 + 2 x 4.5 + 5 + 12").replace(
        "          # Slowest first\n", "")
    check(lists_only(base, added), "a class added to a list, its timeout and comments: lists only")
    check(not touches([app] + data + ["GatefoldUITests/NewUITests.swift"], sides(added)),
          "a new class in a shard's list with its store files runs no macOS shard")
    check(not touches(data, sides(base)), "the store's files alone are data")
    # A test added to a shard through the store alone (its file's `tier|device|shard` lines; app.yml untouched) is
    # handled as narrowly as a class added to an inline list: no macOS shard runs on the pull request, and without
    # both sides it counts as a list change, as app.yml would.
    store_only = ["GatefoldUITests/NewUITests.swift", "scripts/ci-shards/NewUITests/testOne"]
    check(not touches(store_only, sides(base)), "a test placed in a shard by its store file alone runs no macOS shard")
    check(touches(store_only) == touches([app, "GatefoldUITests/NewUITests.swift"]),
          "without both sides, a store-only placement counts as an inline list change does")
    check(not touches(["scripts/ci-shards/README.md"], sides(base)), "the store's README is data")
    check(not touches(["scripts/ci-shards.expect", "scripts/ci-shards.times"], sides(base)),
          "the one-file lists the store replaced are data too (a branch from before it)")
    check(not touches(["scripts/ci-shards.unrun"], sides(base)), "the tests CI doesn't run, and why, are data")
    moved = base.replace("              BUITests\n", "").replace("tests: CUITests", "tests: CUITests BUITests")
    check(lists_only(base, moved), "a class moved between shards: lists only (ci-shards.py check judges it)")
    pr = base.replace("pr_tests: none", "pr_tests: AUITests/testOne")
    check(lists_only(base, pr), "a PR list: lists only")
    # gatefold#661: a PR list and its group added to a shard that had neither.
    grouped = base.replace("            timeout: 50 #", "            pr_when: place-jumps\n            timeout: 50 #")
    check(lists_only(base, grouped), "a shard's pr_when, one of the changes job's groups: lists only")
    check(lists_only(base, base.replace("pr_when: smoke", "pr_when: taps")), "a pr_when moved to another group")
    check(lists_only(base, base.replace("            skip: \"\"\n", "")), "an empty skip dropped")
    for what, edit in (
            ("a lane", ("lane: 3", "lane: 5")),
            ("a pr_when no group fires", ("pr_when: smoke", "pr_when: bogus")),
            ("a pr_when expression", ("pr_when: smoke", "pr_when: ${{ inputs.g }}")),
            ("cold", ("cold: false", "cold: true")),
            ("a new shard", ("          - shard: s2\n", "          - shard: s3\n            tests: DUITests\n"
                                                     "            timeout: 50\n            lane: 9\n"
                                                     "          - shard: s2\n")),
            ("a renamed shard", ("shard: s2", "shard: s2b")),
            ("a list's key", ("            skip: \"\"\n", "            skips: \"\"\n")),
            ("a list made an expression", ("tests: CUITests", "tests: ${{ needs.changes.outputs.x }}")),
            ("a timeout made an expression", ("timeout: 54 #", "timeout: ${{ 54 }} #")),
            ("a step", ("echo plan", "echo plan2")),
            ("a shell comment", ("# a shell comment", "# another")),
            ("the caller's inputs", ("device: \"iPad Pro 13-inch\"", "device: \"iPhone Duo\"")),
            ("the called workflow", ("ui-tests.yml\n", "ui-tests2.yml\n")),
            ("a needs", ("    needs: changes\n    strategy", "    needs: [changes, core]\n    strategy")),
    ):
        changed = base.replace(*edit)
        check(changed != base, f"the fixture has {what}")
        check(not lists_only(base, changed), f"{what} is orchestration")
        check(touches([app], sides(changed)), f"{what} runs the macOS jobs")
    check(touches([app] + data, sides(added, None)), "an unreadable base fails closed")
    check(touches([app], lambda path, side: None), "an unreadable app.yml fails closed")
    check(touches(["scripts/ci-shards/AUITests/testOne", "scripts/ci-shards.py"], sides(base)),
          "the shard script is orchestration")
    check(touches([app, ".github/workflows/ui-tests.yml"], sides(added)), "the shard workflow beside a list change")
    check(touches([], sides(base)), "an empty list still fails closed")
    # Trailing spaces outside the lists are behaviour: after a `\` in a run block, the space ends the line continuation.
    check(not lists_only(base, base.replace("echo plan", "echo plan \\ ")),
          "a trailing space in a run block is orchestration")
    check(not lists_only(base, base.replace("          # a shell comment", "          # a shell comment ")),
          "any trailing space outside the matrix entries is orchestration")
    # A folded list that ends its job is judged too.
    tail = base.replace("    uses: ./.github/workflows/ui-tests.yml\n    with:\n      device: \"iPad Pro 13-inch\"\n"
                        "      tests: ${{ matrix.tests }}\n      timeout: ${{ matrix.timeout }}\n", "")
    last = tail.replace("    strategy:", "    uses: ./.github/workflows/ui-tests.yml\n    strategy:").replace(
        "            pr_tests: >-\n              CUITests/testOne\n            timeout: 50 # 30 + 2 x 1.0 + 5 + 12\n            lane: 4\n",
        "            timeout: 50 # 30 + 2 x 1.0 + 5 + 12\n            lane: 4\n            pr_tests: >-\n              CUITests/testOne\n")
    check(last.rstrip().endswith("CUITests/testOne"), "the fixture ends its job with a folded list")
    check(last != tail and lists_only(last, last.replace("CUITests/testOne", "CUITests/testTwo")),
          "a folded list at the end of a job: lists only")
    check(not lists_only(last, last.replace("              CUITests/testOne", "              ${{ github.event.pull_request.title }}")),
          "an expression in a folded list at the end of a job is orchestration")
    # What App's macOS jobs run, read from the workflows (gatefold#630's rule, narrowed 2026-12-01): a pull request
    # runs them only when it changes one of those, so a change to a Linux-only script or to app.yml outside the macOS
    # jobs (#822's concurrency group) spends no macOS minute, and one to a script a macOS job runs, or a script that
    # one loads, still runs them on its pull request rather than first on main.
    repo = {
        APP: """name: App
on: [push]
concurrency:
  group: app-${{ github.sha }}
env:
  A: 1
jobs:
  changes:
    runs-on: ubuntu-latest
    steps:
      - run: python3 -I scripts/ci-plan.py
  shard:
    needs: changes
    strategy:
      matrix:
        include:
          - shard: s1
            lane: 1
    uses: ./.github/workflows/ui-tests.yml
    with:
      device: iPad
      lane: ${{ matrix.lane }}
  unfold:
    needs: changes
    uses: ./.github/workflows/place.yml
  build:
    needs: changes
    runs-on: xcode-27
    steps:
      - uses: ./.github/actions/await-build
      # Each test's slowest pass (scripts/ci-mentioned.py)
      - run: |
          python3 -I "$GITHUB_WORKSPACE/scripts/ci-sim.py" start
          sh .github/scripts/boot.sh
          pkill -f ci-sim.py || true
  gate:
    needs: [changes, build]
    runs-on: ubuntu-latest
    steps:
      - run: python3 -I scripts/ci-judge.py
  ci-scripts:
    needs: changes
    runs-on: ubuntu-latest
    steps:
      - run: python3 -I scripts/ci-green.py --selftest
      - uses: ./.github/actions/linux-only
""",
        ".github/workflows/ui-tests.yml": """on:
  workflow_call:
    inputs:
      device:
        type: string
jobs:
  passed:
    runs-on: ubuntu-latest
    steps:
      - run: echo passed
  run:
    runs-on: xcode-27
    concurrency:
      group: lane-${{ inputs.lane }}
      queue: max
    steps:
      # A comment
      - run: bash scripts/ci-shard.sh
      - name: This shard's tests
        run: echo tests
      - name: Why each failed test failed
        if: always()
        run: echo why
""",
        ".github/workflows/place.yml": "on: workflow_call\njobs:\n  place:\n    runs-on: xcode-27\n    steps:\n      - run: echo unfold\n",
        ".github/workflows/other.yml": "jobs:\n  x:\n    runs-on: xcode-27\n    steps:\n      - run: sh scripts/ci-other.sh\n",
        ".github/actions/await-build/action.yml": "runs:\n  steps:\n    - run: python3 -I scripts/ci-await.py\n",
        ".github/actions/linux-only/action.yml": "runs:\n  steps:\n    - run: echo hi\n",
        "scripts/ci-plan.py": "print('plan')\n",
        "scripts/ci-sim.py": 'FAULTS = load("ci-faults.py")\n\ndef selftest():\n    check("scripts/ci-green.py")\n',
        "scripts/ci-faults.py": "STARVED = 1\n",
        "scripts/ci-await.py": "",
        "scripts/ci-shard.sh": 'labels="$(dirname "$0")/ci-shard.labels"\n# not ci-green.py\n',
        "scripts/ci-shard.labels": "",
        "scripts/ci-judge.py": "",
        "scripts/ci-green.py": "",
        "scripts/ci-mentioned.py": "",
        "scripts/ci-other.sh": "",
        "scripts/changelog.py": "",
        ".github/scripts/boot.sh": "",
    }

    def tree(head, base=None):
        both = {"base": dict(repo if base is None else base), "head": dict(head)}
        return (lambda path, side: both[side].get(path)), (lambda side: set(both[side]))

    same = tree(repo)
    mapped, problems = macos_map(lambda path: repo.get(path), set(repo))
    check(problems == [], f"the fixture's macOS jobs run only what the map can place: {problems}")
    for path in ("scripts/ci-plan.py", "scripts/ci-sim.py", "scripts/ci-faults.py", "scripts/ci-await.py",
                 "scripts/ci-shard.sh", "scripts/ci-shard.labels", "scripts/ci-judge.py", ".github/scripts/boot.sh"):
        check(path in mapped, f"{path} is run or loaded by a macOS job, or by a job one needs or that needs one")
    for path in ("scripts/ci-green.py", "scripts/ci-mentioned.py", "scripts/ci-other.sh", "scripts/changelog.py"):
        check(path not in mapped, f"{path}: only a Linux job, a comment, a selftest or another workflow names it")
    for paths, want, what in (
            (["scripts/ci-green.py"], False, "a script only a Linux job runs"),
            (["scripts/ci-green.py", "README.md"], False, "a Linux-only script and Markdown"),
            (["scripts/ci-other.sh", ".github/workflows/other.yml"], False, "another workflow and its script"),
            (["scripts/ci-new.py"], False, "a new script nothing runs yet"),
            (["scripts/ci-sim.py"], True, "a script a macOS job runs"),
            (["scripts/ci-faults.py"], True, "a script one loads"),
            (["scripts/ci-shard.labels"], True, "a file a macOS job's script reads"),
            (["scripts/ci-plan.py"], True, "a script the job the macOS jobs need runs"),
            (["scripts/ci-judge.py"], True, "a script the gate after them runs"),
            ([".github/scripts/boot.sh"], True, "a .github script a macOS job runs"),
            ([".github/actions/linux-only/action.yml"], False, "an action only a Linux job uses"),
    ):
        check(touches(paths, *same) is want, f"{what}: {'runs' if want else 'no'} macOS")

    def edited(path, old, new, also=None):
        head = dict(repo)
        head[path] = head[path].replace(old, new)
        assert head[path] != repo[path], (path, old)
        return touches([path] + (also or []), *tree(head))

    check(not edited(APP, "app-${{ github.sha }}", "app-${{ github.ref }}"), "app.yml's concurrency group: no macOS")
    check(not edited(APP, "      - run: python3 -I scripts/ci-green.py --selftest",
                     "      - run: python3 -I scripts/ci-green.py --selftest --more"), "a Linux-only job's step: no macOS")
    check(not edited(APP, "      # Each test's slowest pass", "      # Each test's slowest passes"), "a comment in a macOS job: no macOS")
    check(not edited(".github/workflows/ui-tests.yml", "# A comment", "# Another"), "a comment in the shards' workflow: no macOS")
    for path, old, new, what in (
            (APP, "pkill -f ci-sim.py", "pkill -f ci-sim.py -9", "a macOS job's step"),
            (APP, "python3 -I scripts/ci-plan.py", "python3 -I scripts/ci-plan.py --x", "the step of a job the macOS jobs need"),
            (APP, "python3 -I scripts/ci-judge.py", "python3 -I scripts/ci-judge.py --x", "the gate after them"),
            (APP, "  A: 1", "  A: 2", "the workflow's env"),
            (APP, "on: [push]", "on: [push, pull_request]", "the workflow's triggers"),
            (APP, "  ci-scripts:\n    needs: changes", "  ci-scripts:\n    needs: [changes, build]", "a Linux job made to need a macOS one"),
            (".github/workflows/ui-tests.yml", "bash scripts/ci-shard.sh", "bash scripts/ci-shard.sh x", "the shards' workflow"),
            (".github/actions/await-build/action.yml", "ci-await.py", "ci-await.py --x", "an action a macOS job uses"),
    ):
        check(edited(path, old, new), f"{what}: macOS runs")
    # Fail closed: a macOS job that runs something the map can't place, an unreadable side or an unknown listing.
    hidden = dict(repo)
    hidden[APP] = hidden[APP].replace('sh .github/scripts/boot.sh', 'python3 -I "$here/ci-hidden.py"')
    mapped, problems = macos_map(lambda path: hidden.get(path), set(hidden))
    check(problems and "ci-hidden.py" in problems[0], f"a run the map can't place is a problem: {problems}")
    check(touches(["scripts/ci-green.py"], *tree(hidden, hidden)), "with a problem in the map, every script runs macOS")
    check(touches(["scripts/ci-green.py"], lambda path, side: None, lambda side: None), "an unreadable tree runs macOS")
    check(touches([APP], *tree({**repo, APP: None})), "an unreadable app.yml runs macOS")
    check(touches([], *same), "an empty list still fails closed")

    # A change to macOS helpers alone (scripts and actions the macOS jobs run or load) runs one canary shard per device,
    # not every shard: the helper runs on a Mac before main, at a fraction of the full suite's Macs. Anything else
    # App's macOS side runs (app.yml's macOS jobs, a workflow they call) is the full suite; a map problem fails closed.
    answer_of = answer

    def answered(path, old, new):
        head = dict(repo)
        head[path] = head[path].replace(old, new)
        return answer_of([path], *tree(head))

    for paths, want, what in (
            (["scripts/ci-green.py"], "no", "a Linux-only script"),
            (["scripts/ci-sim.py"], "canary", "a script a macOS job runs"),
            (["scripts/ci-faults.py", "scripts/ci-green.py", "README.md"], "canary", "a loaded helper, a Linux-only script and Markdown"),
            ([".github/scripts/boot.sh"], "canary", "a .github script a macOS job runs"),
    ):
        check(answer_of(paths, *same) == want, f"{what}: {want}")
    check(answered(".github/actions/await-build/action.yml", "ci-await.py", "ci-await.py --x") == "canary",
          "an action a macOS job uses: canary")
    # A CI-only change that doesn't change how a shard runs takes the canary too, and main's full run is its full test
    # (2026-12-02: 15 full CI pull-request runs in a day, 1,072 Mac min each, against 58 for a canary). One that changes
    # how a shard runs (the shard job's steps in ui-tests.yml, its inputs there, or what app.yml passes it) still runs
    # the full suite on its pull request: it can break every shard, and a red main holds back every TestFlight build.
    for path, old, new, want, what in (
            (APP, "pkill -f ci-sim.py", "pkill -f ci-sim.py -9", "canary", "a macOS job's step in app.yml"),
            (APP, "python3 -I scripts/ci-plan.py", "python3 -I scripts/ci-plan.py --x", "canary", "the plan the shards need"),
            (APP, "python3 -I scripts/ci-judge.py", "python3 -I scripts/ci-judge.py --x", "canary", "the gate after them"),
            (APP, "  shard:\n    needs: changes", "  shard:\n    needs: [changes, build]", "canary", "when a shard job starts"),
            # A shard caller's `if` decides whether its shards run at all, so a change to it is a change to how shards run.
            (APP, "  shard:\n    needs: changes\n", "  shard:\n    needs: changes\n    if: ${{ !cancelled() }}\n", "shards",
             "whether a shard runs"),
            (APP, "      lane: ${{ matrix.lane }}", "      lane: ${{ matrix.lane }}\n      try: x", "shards", "an input app.yml passes a shard"),
            (APP, "      device: iPad", "      device: iPhone", "shards", "a changed input app.yml passes a shard"),
            (APP, "            lane: 1\n", "            lane: 1\n            cold: true\n", "shards", "a shard's matrix entry"),
            (APP, "          - shard: s1\n", "          - shard: s0\n            lane: 2\n          - shard: s1\n", "shards", "a shard added"),
            (APP, "  A: 1", "  A: 2", "yes", "the workflow's env"),
            (APP, "on: [push]", "on: [push, pull_request]", "yes", "the workflow's triggers"),
            (".github/workflows/ui-tests.yml", "bash scripts/ci-shard.sh", "bash scripts/ci-shard.sh x", "shards", "the shard job's step"),
            (".github/workflows/ui-tests.yml", "    runs-on: xcode-27", "    runs-on: xcode-28", "shards", "the shard job's runner"),
            (".github/workflows/ui-tests.yml", "        type: string", "        type: number", "shards", "the shards' inputs"),
            (".github/workflows/ui-tests.yml", "group: lane-", "group: shard-lane-", "canary", "the shard job's lane group"),
            (".github/workflows/ui-tests.yml", "echo passed", "echo passed here", "canary", "a Linux job in the shards' workflow"),
            (".github/workflows/ui-tests.yml", "# A comment", "# Another", "no", "a comment in the shards' workflow"),
            (".github/workflows/place.yml", "echo unfold", "echo unfold now", "canary", "another workflow App's macOS side calls"),
    ):
        got = answered(path, old, new)
        check(got == want, f"{what}: {want}, not {got}")
    # A CI-only change runs the full suite only when it changes how a shard runs (the runner, the simulator, the app's
    # build, the test harness), not when it changes the lane a shard waits in, its retries or what it reports after its
    # tests (2026-12-02: #932's rerun waited from 20:52 in lane 15 behind two CI pull requests' full suites, 112 shards
    # in the four CI lanes, and #944, which changes only the lane app.yml passes, would have queued 56 more).
    for path, old, new, want, what in (
            (APP, "      lane: ${{ matrix.lane }}", "      lane: ${{ github.run_attempt != '1' && 16 || matrix.lane }}",
             "canary", "the lane app.yml passes a shard"),
            (APP, "            lane: 1\n", "            lane: 2\n", "canary", "a shard's matrix lane"),
            (".github/workflows/ui-tests.yml", "run: echo why", "run: echo why; echo more", "canary",
             "a step after the shard's tests"),
            (".github/workflows/ui-tests.yml", "        run: echo why\n", "        run: echo why\n      - run: echo upload\n",
             "canary", "a step added after the shard's tests"),
            (".github/workflows/ui-tests.yml", "run: echo tests", "run: echo tests --more", "shards", "the shard's tests step"),
            (".github/workflows/ui-tests.yml", "      - name: This shard's tests\n", "      - name: Its tests\n", "shards",
             "a shards' workflow without its tests step"),
            (".github/workflows/ui-tests.yml", "    runs-on: xcode-27\n    concurrency",
             "    runs-on: xcode-27\n    timeout-minutes: 9\n    concurrency", "shards", "the shard job's own keys"),
    ):
        got = answered(path, old, new)
        check(got == want, f"{what}: {want}, not {got}")
    # An input's description documents it, like a comment (#932 renumbered the lanes in the `lane` input's description).
    got = answered(".github/workflows/ui-tests.yml", "      device:\n        type: string",
                   "      device:\n        description: >-\n          The device.\n        type: string")
    check(got == "no", f"an input's description: no, not {got}")
    got = answered(".github/workflows/ui-tests.yml", "      device:\n        type: string",
                   "      device:\n        description: The device.\n        type: number")
    check(got == "shards", f"an input's type beside its description: shards, not {got}")
    # The lane is only lane picking while the shards' workflow reads it in the lane group alone.
    reads_lane = {**repo, ".github/workflows/ui-tests.yml": repo[".github/workflows/ui-tests.yml"].replace(
        "run: echo tests", "run: echo tests ${{ inputs.lane }}")}
    moved = {**reads_lane, APP: reads_lane[APP].replace("            lane: 1\n", "            lane: 2\n")}
    got = answer_of([APP], *tree(moved, reads_lane))
    check(got == "shards", f"a lane a shard's step reads: shards, not {got}")
    # A retry caller (retry-<group>) runs only after a shard failed, so the full suite proves no more of it than a canary.
    retry = ("  retry-shard:\n    needs: changes\n    strategy:\n      matrix: ${{ fromJSON(needs.changes.outputs.retry) }}\n"
             "    uses: ./.github/workflows/ui-tests.yml\n    with:\n      device: iPad\n      lane: 16\n")
    with_retry = {**repo, APP: repo[APP].replace("  unfold:\n", retry + "  unfold:\n")}
    got = answer_of([APP], *tree(with_retry))
    check(got == "canary", f"a retry caller added: canary, not {got}")
    got = answer_of([APP], *tree({**with_retry, APP: with_retry[APP].replace("      lane: 16\n", "      lane: 16\n      try: -retry\n")}, with_retry))
    check(got == "canary", f"a retry caller's inputs: canary, not {got}")
    got = answer_of([APP], *tree({**with_retry, APP: with_retry[APP].replace("      device: iPad\n      lane: ${{", "      device: iPhone\n      lane: ${{")}, with_retry))
    check(got == "shards", f"a first try's inputs beside a retry caller: shards, not {got}")
    shards_too = {**repo, APP: repo[APP].replace("device: iPad", "device: iPhone")}
    check(answer_of(["scripts/ci-sim.py", APP], *tree(shards_too)) == "shards", "a helper beside a shard's inputs: the full suite")
    gone = {**repo, ".github/workflows/ui-tests.yml": None}
    check(answer_of([".github/workflows/ui-tests.yml"], *tree(gone)) in ("shards", "yes"), "an unreadable shards' workflow: the full suite")

    # Which of App's jobs a canary still runs (`reaches`): the Release build and the unit tests run only when the change
    # reaches them (their own steps in app.yml, the workflow's keys, or a file they run or load), so a CI pull request
    # that touches neither doesn't wait in the unit lanes ahead of product pull requests (2026-12-02: #792 and #840
    # ahead of #898 and #896 in PR unit lane 0).
    def reached(paths, head, jobs):
        return reaches(paths, *tree(head), jobs)

    build = {"build"}
    check(reached(["scripts/ci-sim.py"], repo, build), "a script the job runs reaches it")
    check(reached(["scripts/ci-faults.py"], repo, build), "a script that one loads reaches it")
    check(reached([".github/actions/await-build/action.yml"], {**repo, ".github/actions/await-build/action.yml": repo[
        ".github/actions/await-build/action.yml"].replace("ci-await.py", "ci-await.py --x")}, build), "an action it uses reaches it")
    check(not reached([".github/actions/await-build/action.yml"], repo, build), "...but not when it is as it was")
    check(not reached(["scripts/ci-judge.py"], repo, build), "a script only the gate runs doesn't")
    check(not reached(["scripts/ci-plan.py"], repo, build), "a script only the job it needs runs doesn't")
    check(reached([APP], {**repo, APP: repo[APP].replace("pkill -f ci-sim.py", "pkill -f ci-sim.py -9")}, build),
          "its own step in app.yml reaches it")
    check(not reached([APP], {**repo, APP: repo[APP].replace("ci-judge.py", "ci-judge.py --x")}, build),
          "another job's step in app.yml doesn't")
    check(reached([APP], {**repo, APP: repo[APP].replace("  A: 1", "  A: 2")}, build), "the workflow's env reaches it")
    check(reached([APP], {**repo, APP: None}, build), "an unreadable app.yml reaches it: fail closed")
    check(reaches(["scripts/ci-judge.py"], lambda path, side: None, lambda side: None, build), "an unreadable tree reaches it")
    check(reaches([], *same, build), "an empty list reaches it")
    check(answer_of(["scripts/ci-sim.py", APP], *tree({**repo, APP: repo[APP].replace("  A: 1", "  A: 2")})) == "yes",
          "a helper beside an app.yml edit the macOS jobs run with: the full suite")
    check(answer_of(["scripts/ci-sim.py"], *tree(hidden, hidden)) == "yes", "a helper with a problem in the map: the full suite")
    check(answer_of(["scripts/ci-sim.py"], lambda path, side: None, lambda side: None) == "yes", "an unreadable tree: the full suite")

    # A helper that changes what a shard runs: the lists expanded with the change's scripts and with the base's differ,
    # so the full suite runs. Real expansions of a small tree, with a stand-in for ci-shards.py.
    import tempfile
    lister = "import sys\nTESTS = {tests}\nprint('\\n'.join(f'main|iPad|{{t}}\\ts1' for t in TESTS))\nsys.exit({code})\n"
    with tempfile.TemporaryDirectory() as root:
        os.makedirs(os.path.join(root, "scripts"))
        os.makedirs(os.path.join(root, ".git"))
        with open(os.path.join(root, "scripts", "ci-shards.py"), "w") as fh:
            fh.write(lister.format(tests=["A/t", "B/t"], code=0))
        with open(os.path.join(root, "scripts", "ci-sim.py"), "w") as fh:
            fh.write("# new\n")
        same_base = {"scripts/ci-shards.py": lister.format(tests=["B/t", "A/t"], code=0), "scripts/ci-sim.py": "# old\n"}
        check(lists_moved(root, ["scripts/ci-sim.py", "scripts/ci-shards.py"], same_base.get) == [],
              "a helper that leaves every shard's list as it was: the canary")
        lost = {**same_base, "scripts/ci-shards.py": lister.format(tests=["A/t", "B/t", "C/t"], code=0)}
        check(lists_moved(root, ["scripts/ci-shards.py"], lost.get) == ["- main|iPad|C/t\ts1"],
              "a helper that drops a test from a shard: the full suite, naming the test")
        broken = {"scripts/ci-shards.py": lister.format(tests=["A/t"], code=1)}
        check(lists_moved(root, ["scripts/ci-shards.py"], broken.get) != [], "a base whose lists don't expand: the full suite")
        check(lists_moved(root, ["scripts/ci-shards.py"], lambda path: None) != [],
              "a lister the base doesn't have: the full suite")
        check(lists_moved(root, ["README.md"], lambda path: "x") == [], "only scripts are swapped for the base's")
    print("checks passed" if not bad else f"{bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    if sys.argv[1:] == ["check"]:
        sys.exit(check_tree())
    if sys.argv[1:2] == ["lists"]:
        # lists <changed paths file> --base <rev>: "same", or how the shards' lists move (see lists_moved).
        try:
            changed = open(sys.argv[2]).read().split()
            base_rev = sys.argv[sys.argv.index("--base") + 1]
            merge = subprocess.run(["git", "merge-base", base_rev, "HEAD"], capture_output=True, text=True, check=True).stdout.strip()

            def base_text(path):
                got = subprocess.run(["git", "show", f"{merge}:{path}"], capture_output=True, text=True)
                return got.stdout if got.returncode == 0 else None
            moved = lists_moved(".", changed, base_text)
        except Exception as e:  # noqa: BLE001 - anything unexpected runs the full suite
            moved = [f"couldn't compare the lists: {e}"]
        print("same" if not moved else "\n".join(["moved"] + moved[:20]))
        sys.exit(0)
    args = sys.argv[1:]
    if args[:1] == ["reaches"]:
        # reaches <changed paths file> --base <rev> --head <rev> --jobs <id,id>: "yes" or "no" (see reaches).
        try:
            r, lst = git_reader(args[args.index("--base") + 1], args[args.index("--head") + 1])
            jobs = set(args[args.index("--jobs") + 1].split(","))
            got = reaches(open(args[1]).read().splitlines(), r, lst, jobs)
        except Exception:  # noqa: BLE001 - anything unexpected: they run
            got = True
        print("yes" if got else "no")
        sys.exit(0)
    read = listing = None
    if "--base" in args and "--head" in args:
        try:
            read, listing = git_reader(args[args.index("--base") + 1], args[args.index("--head") + 1])
        except IndexError:
            read, listing = (lambda path, side: None), (lambda side: None)
    try:
        lines = open(args[0]).read().splitlines()
    except (IndexError, OSError):
        lines = []
    print(answer(lines, read, listing))

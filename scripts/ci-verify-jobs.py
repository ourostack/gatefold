#!/usr/bin/env python3
"""Which jobs a verify run runs: the ones red-main says failed on main, and nothing else.

When main's App run goes red, red-main (ourostack/.github tools/red-main, auto-revert) dispatches App at the same commit
on `auto-revert/verify-<sha>` to tell a flake from a break. Gatefold's row in tools/red-main/auto-revert.json names App's
workflow by its file's stem, so the dispatch passes the failed jobs' names, one per line, in the input `verify_jobs`:

    "verifyInput": { "app": { "input": "verify_jobs", "unrun": "^Full suite passed on tree ", "same": "\\(([a-z0-9-]+)\\) / Tests$" } }

`unrun` is the proof job, which a verify run of some jobs never runs, so red-main never asks for it or judges by it;
`same` makes a shard's retry and its first try one job. Real unfold isn't named, so red-main's verify run starts all
of its places, as it always has. Before this, every verify run was the full suite: on 2026-11-30 one failed shard's
verify run (46358714309) ran 59 macOS jobs, 934 runner-minutes, and held up to 35 of the enterprise's 50 macOS runners
while main's own retry of that shard waited 30 min for one.

    VERIFY_JOBS=<names> TIMEOUTS=<{"shard": limit, ...}> python3 -I scripts/ci-verify-jobs.py
    python3 -I scripts/ci-verify-jobs.py --selftest

It writes to $GITHUB_OUTPUT:
  - `subset`: true when this run runs only what follows; false for the full suite.
  - `only`: what this run runs beyond the jobs every run runs, space-separated (shards by name, `release`, `unit`).
  - `skip`: every other shard, space-separated with a space on each side. The shard jobs take it as `passed`
    (ui-tests.yml), so each of them reports "Not in this verify run" instead of running.
  - `release`, `unit`: true when this run runs the Release build or the unit tests.
  - `unfold`: false when Real unfold's places don't start: a person's dispatch whose list names none of Real unfold's
    jobs. #847's redispatched probes (runs 46654529417 and 46654536135) named one Duo shard and each still started
    Real unfold's five places, 12 Macs for 2 probes. True in red-main's verify runs and for the full suite.

A name it reads:
  - `<...> shard (<shard>) / Tests` or `Retry (<shard>) / Tests`: that shard, if it is one of TIMEOUTS' shards.
  - `Release build for devices`; `Unit tests (iPhone Duo)` or its `, once more`: that job.
  - The jobs every run runs anyway (What this change touches, Build for testing, CI scripts, offline, GatefoldCore tests)
    and the jobs that only judge others (the gates, the retry plans and verdicts, the proof): nothing more to run.
  - In a person's dispatch, Real unfold's jobs (`Unfold at <place> / Place`, `Retry (<place>) / Place`, the places'
    plan and judge, and the check `Real unfold`): Real unfold's places, and no shard. red-main's list maps none of them.
Anything else, a shard it doesn't know, or a list that names no job to run (only judges) runs the full suite in
red-main's verify runs (on `auto-revert/verify-<sha>`), so a name this script doesn't know can't turn a verify run green:
it fails closed. Its list can name jobs this doesn't map, Real unfold's places among them. A dispatch by anyone else (a
probe, by hand) fails instead, in `changes`, with an error naming each such name and the closest job name it maps, and
app.yml then cancels the run before any macOS job starts: #847's probes (runs 46653747024 and 46653752728) passed
"Duo shard (duo-contents)" without " / Tests", and about 12 iPad and Duo jobs held Macs some 10 min until cancelled.
"""
import contextlib
import difflib
import importlib.util
import io
import json
import os
import re
import sys

SHARD = re.compile(r"^(?:.+ shard|Retry) \(([a-z0-9-]+)\) / Tests$")
JOBS = {
    "Release build for devices": "release",
    "Unit tests (iPhone Duo)": "unit",
    "Unit tests (iPhone Duo), once more": "unit",
}
# Real unfold's jobs, which a person's list may name: a place (`Unfold at <place> / Place`, or its retry), the places'
# retry plan and judge, and the required check. Naming any starts its five places; a list that names none starts none.
PLACES = ("0.12", "0.31", "0.47", "0.66", "0.83")  # app.yml's `unfold` matrix; unfold_wiring_problems checks they agree
UNFOLD_PLACE = re.compile(r"^(?:Unfold at ([\d.]+)|Retry \(([\d.]+)\)) / Place$")
UNFOLD_JUDGES = ("Real unfold", "Which places were cancelled", "Judge the places after their retries")
RED_MAIN_REF = "auto-revert/verify-"  # red-main's verify branches: auto-revert/verify-<sha>
ALWAYS = {"What this change touches", "Build for testing", "CI scripts, offline", "GatefoldCore tests"}
JUDGES = re.compile(
    r"^(?:(?:iPad|Duo) \(.+\)|Build and unit-test the app|Full suite passed on tree \S*"
    r"|Which [a-z-]+ shards to retry|Judge the [a-z-]+ shards after their retries)$")


def unfolds(name):
    """Whether `name` is one of Real unfold's jobs: one of its places or their retry, plan or judge, or its check."""
    m = UNFOLD_PLACE.match(name.strip())
    return bool(m and (m[1] or m[2]) in PLACES) or name.strip() in UNFOLD_JUDGES


def select(names, shards, places=False):
    """(only, skip, notice): `only` is the list this run runs, None for the full suite. With `places` (a person's
    dispatch), Real unfold's jobs map too: they start its places (`unfolds`) and add no shard."""
    names = [n.strip() for n in names.splitlines() if n.strip()]
    if not names:
        return None, [], ""
    picked, runs = [], False
    for n in names:
        m = SHARD.match(n)
        if m and m[1] in shards:
            picked.append(m[1])
            runs = True
        elif n in JOBS:
            picked.append(JOBS[n])
            runs = True
        elif n in ALWAYS or places and unfolds(n):
            runs = True
        elif not JUDGES.match(n):
            return None, [], f"The verify run was given a job it can't map ({n}): the full suite runs."
    if not runs:
        return None, [], "The verify run was given only jobs that judge others: the full suite runs."
    only = sorted(set(picked))
    skip = sorted(s for s in shards if s not in only)
    # Who chose them: red-main, from main's failed jobs, or the person (or probe) who dispatched the run.
    chosen = "asked for in verify_jobs" if places else "red-main's failed jobs"
    return only, skip, f"Verify run: only {' '.join(only) or 'the jobs every run runs'} ({chosen}); {len(skip)} shards don't run."


def closest(name, shards):
    """The job name this maps that is closest to `name`, or None: a shard job's in its own words (`<...> shard (<shard>)
    / Tests`) when `name` reads as one, else any job it maps."""
    name = name.strip()
    m = re.match(r"^(.+ shard|Retry) \(([^)]*)\)", name)
    if m:
        near = difflib.get_close_matches(m[2], list(shards), n=1, cutoff=0.6)
        if near:
            return f"{m[1]} ({near[0]}) / Tests"
    names = (list(JOBS) + sorted(ALWAYS) + [f"Retry ({s}) / Tests" for s in sorted(shards)]
             + [f"Unfold at {p} / Place" for p in PLACES] + list(UNFOLD_JUDGES))
    near = difflib.get_close_matches(name, names, n=1, cutoff=0.5)
    return near[0] if near else None


def unmapped(name, shards):
    """Whether a person's dispatch can't map `name` (Real unfold's jobs map there; see `select`)."""
    m = SHARD.match(name)
    return (not (m and m[1] in shards) and name not in JOBS and name not in ALWAYS and not JUDGES.match(name)
            and not unfolds(name))


def problem(names, shards):
    """Why a person's dispatch can't run as a verify run of `names` (None when it can): a name this can't map, with the
    closest it can, or a list of only judges. Either way the full suite would run instead."""
    listed = [n.strip() for n in names.splitlines() if n.strip()]
    if not listed or select(names, shards, places=True)[0] is not None:
        return None
    bad = [n for n in listed if unmapped(n, shards)]
    if bad:
        said = []
        for n in bad:
            near = closest(n, shards)
            said.append(f'"{n}" (did you mean "{near}"?)' if near else f'"{n}" (no job name is close)')
        return f"verify_jobs names a job this can't map: {'; '.join(said)}."
    return ("verify_jobs names only jobs that judge others (gates, retry plans and verdicts, the proof): name the jobs "
            "that ran the tests, such as `<...> shard (<shard>) / Tests`.")


UI_TEST = re.compile(r"^GatefoldUITests/[^/]+\.swift$")
TEST_CLASS = re.compile(r"\bclass ([A-Za-z0-9_]+): XCTestCase\b")


TOKENS = re.compile(
    r"\b(?P<kind>extension|class|struct|enum|actor|protocol)\s+(?P<type>[A-Za-z_][\w.]*)[^{};]*\{"
    r"|\btypealias\s+(?P<alias>[A-Za-z_]\w*)"
    r"|\bfunc\s+(?P<func>[A-Za-z_]\w*)"
    r"|\b(?:var|let)\s+(?P<prop>[A-Za-z_]\w*)"
    r"|(?P<open>\{)|(?P<close>\})")
PRIVATE = re.compile(r"\b(?:private|fileprivate)\s+(?:(?:static|final|class|override|@\w+(?:\([^)]*\))?)\s+)*$")
QUIET = re.compile(r'//[^\n]*|"(?:\\.|[^"\\\n])*"')
COMMON = {"init", "deinit", "setUp", "tearDown", "setUpWithError", "tearDownWithError", "body", "description", "main",
          "run", "app"}


def defined(text):
    """The names a Swift file defines that other files reach it by: its types, and the functions and properties at its
    top level or directly in an extension (an extension of XCUIElement adds methods its callers name). A type's own
    members aren't counted: a caller reaches them through the type's name, or through a helper that names it (`users`
    follows those). Not private or fileprivate ones, nor names every file has (COMMON) or too short to mean one thing."""
    text = QUIET.sub(lambda m: " " * len(m[0]), text)
    names, stack = set(), []
    for m in TOKENS.finditer(text):
        line = text[text.rfind("\n", 0, m.start()) + 1:m.start()]
        private = bool(PRIVATE.search(line))
        if m["kind"]:
            stack.append("ext" if m["kind"] == "extension" else "type")
            if m["kind"] != "extension" and not private:
                names.add(m["type"].split(".")[-1])
        elif m["open"]:
            stack.append("block")
        elif m["close"]:
            if stack:
                stack.pop()
        else:
            name = m["alias"] or m["func"] or m["prop"]
            if m["alias"] and not private:
                names.add(name)
            elif (not stack or stack[-1] == "ext") and not private:
                names.add(name)
    return {n for n in names if n not in COMMON and len(n) >= 3}


# A helper that acts on every test without any test naming it: IdleGuard (an XCTestObservation) and LogMirrorOff (the
# bundle's principal class, which swaps a method).
EVERY_TEST = re.compile(r"\bXCTestObservation\b|\bmethod_exchangeImplementations\b|\bNSPrincipalClass\b")


def users(helper, read, files):
    """The test classes that use what `helper` defines, through other helpers too, by name: [(class, via)]."""
    found, seen, queue = [], {helper}, [helper]
    while queue:
        path = queue.pop(0)
        names = defined(read(path) or "")
        if not names:
            continue
        uses = re.compile(r"\b(?:" + "|".join(sorted(map(re.escape, names))) + r")\b")
        for other in files:
            if other in seen:
                continue
            text = read(other) or ""
            if not uses.search(text):
                continue
            seen.add(other)
            classes = TEST_CLASS.findall(text)
            if classes:
                found += [(c, path) for c in classes]
            else:
                queue.append(other)
    return found


def edited_shards(changed, read, listed, files=(), said=None):
    """(shards, problems) for a branch's changed files: every shard main's lists (`ci-shards.py check --list`, `listed`)
    run a test of each UI test class a changed file in GatefoldUITests/ holds, on every device. A changed helper (a file
    with no test class) counts as each test class in `files` that uses a type or function it defines, through other
    helpers too. `read(path)` is a file's text, None when the branch deleted it (nothing to run). It fails closed: a
    changed class in no shard's list, or a helper no listed class uses, is a problem, and the dispatch fails. `said`,
    when given, gets a line for each helper: the classes it was mapped to."""
    where = {}
    for line in listed.splitlines():
        head, _, shard = line.partition("\t")
        parts = head.split("|")
        if len(parts) == 3 and parts[0] == "main" and shard.strip():
            where.setdefault(parts[2].split("/")[0], set()).add(shard.strip())
    full = "dispatch again with verify_jobs empty to run the full suite"
    shards, problems = set(), []
    for path in changed:
        if not UI_TEST.match(path):
            continue
        text = read(path)
        if text is None:
            continue
        classes = TEST_CLASS.findall(text)
        if not classes:
            used = sorted({c for c, _ in users(path, read, files) if c in where})
            if not used:
                names = sorted(defined(text))
                if EVERY_TEST.search(text):
                    why = "it runs around every test (an XCTestObservation, a swapped method or the bundle's principal class)"
                else:
                    why = f"no test class main runs uses a type or function it defines ({', '.join(names[:8]) or 'it defines none'})"
                problems.append(f"{path} changed and has no test class, and {why}: {full}")
                continue
            for c in used:
                shards |= where[c]
            if said is not None:
                said.append(f"{path.split('/')[-1]} is used by {' '.join(used)}")
        for c in classes:
            if c in where:
                shards |= where[c]
            else:
                problems.append(f"{c} ({path}) changed and is in no shard's list on main: place it in a shard "
                                f"(scripts/ci-shards.py), or {full}")
    return sorted(shards), problems


def ui_files():
    """Every UI test source in the repository, as paths from its root."""
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "GatefoldUITests")
    try:
        return sorted(f"GatefoldUITests/{n}" for n in os.listdir(root) if n.endswith(".swift"))
    except OSError:
        return []


def read_source(path):
    """A file's text from the repository's root, None when it isn't there."""
    full = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", path)
    try:
        with open(full, errors="replace") as f:
            return f.read()
    except OSError:
        return None


def write(only, skip, unfold=True):
    out = os.environ.get("GITHUB_OUTPUT")
    subset = only is not None
    lines = [f"subset={'true' if subset else 'false'}", f"only={' '.join(only or [])}", f"skip= {' '.join(skip)} " if skip else "skip=",
             f"release={'true' if not subset or 'release' in only else 'false'}",
             f"unit={'true' if not subset or 'unit' in only else 'false'}",
             f"unfold={'true' if unfold else 'false'}"]
    if out:
        with open(out, "a") as f:
            f.write("\n".join(lines) + "\n")
    print("\n".join(lines))


VERIFY_REF = "${{ github.event.inputs.sha }}"


def unpinned(text):
    """The 1-based lines of each `actions/checkout` step in a workflow that doesn't check out the verify run's commit
    (`ref: ${{ github.event.inputs.sha }}`), which empty is the run's own commit."""
    lines = text.splitlines()
    out = []
    for i, line in enumerate(lines):
        m = re.match(r"(\s*)- uses: actions/checkout@", line)
        if not m:
            continue
        step = []
        for nxt in lines[i + 1:]:
            if not nxt.startswith(m.group(1) + "  ") or nxt.lstrip().startswith("- "):
                break
            step.append(nxt.strip())
        if f"ref: {VERIFY_REF}" not in step:
            out.append(i + 1)
    return out


CANCEL_IF = "if: failure() && steps.verify.outcome == 'failure'"
CANCEL_RUN = 'gh api -X POST "repos/${{ github.repository }}/actions/runs/${{ github.run_id }}/cancel"'
CANCEL_SAYS = 'echo "::error title=Stopped by its own check::'


def wiring_problems(text):
    """What app.yml's `changes` lacks to stop a run whose verify step failed: [] when it holds. A failed `changes` alone
    doesn't: every macOS job's `if:` has `!cancelled()`, so they would all start and run the full suite."""
    m = re.search(r"^  changes:\n((?:    .*\n|\s*\n)+)", text, re.M)
    job = m.group(1) if m else ""
    bad = []
    if not re.search(r"^    permissions:\n(?:      [\w-]+: \w+\n)*      actions: write$", job, re.M):
        bad.append("`changes` needs `actions: write` to cancel its run")
    verify = job.find("      - id: verify\n")
    step = job.find(f"        {CANCEL_IF}\n")
    if verify < 0 or step < verify:
        bad.append(f"a step after `verify` with `{CANCEL_IF}`")
    else:
        # The step's own lines: up to the next step, or the job's end.
        end = job.find("\n      - ", step)
        body = job[step:end if end >= 0 else len(job)]
        if CANCEL_RUN not in body or "GH_TOKEN: ${{ github.token }}" not in body:
            bad.append(f"that step must run `{CANCEL_RUN}` with GH_TOKEN")
        elif body.find(CANCEL_SAYS) < 0 or body.find(CANCEL_SAYS) > body.find(CANCEL_RUN):
            # Two lanes read four of these cancels as someone else stopping their run.
            bad.append(f"that step must say it stops itself (`{CANCEL_SAYS}…`) before it cancels")
    return bad


UNFOLD_JOBS = ("unfold", "retry-plan-unfold", "retry-verdict-unfold")


def unfold_wiring_problems(text):
    """What app.yml lacks for a verify run that names no Real unfold job to start no place: [] when it holds. Judged by
    ci-retry.py's reading of the jobs' `if:` and of the gate's script, as GitHub would run them."""
    spec = importlib.util.spec_from_file_location("ci_retry", os.path.join(os.path.dirname(os.path.abspath(__file__)), "ci-retry.py"))
    retry = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(retry)
    bad = []
    m = re.search(r"^  changes:\n((?:    .*\n|\s*\n)+)", text, re.M)
    job = m.group(1) if m else ""
    if not re.search(r"^      unfold: \$\{\{ steps\.verify\.outputs\.unfold \}\}$", job, re.M):
        bad.append("`changes` needs the output `unfold: ${{ steps.verify.outputs.unfold }}`")
    ok = {j: "success" for j in ("changes", "build", "unfold", "retry-plan-unfold", "retry-unfold")}
    # `unfold` is empty when no verify step ran, or when `changes` failed: the places start, failing closed.
    for unfold, reader, want in (("false", "true", False), ("", "true", True), ("true", "true", True), ("", "", True),
                                 ("true", "false", False)):
        for j in UNFOLD_JOBS:
            if retry.job_runs(text, j, ok, {"reader": reader, "unfold": unfold}, "workflow_dispatch") != want:
                bad.append(f"`{j}` {'runs' if not want else 'skips'} on a dispatch whose `unfold` is {unfold!r}, `reader` {reader!r}")
    if not retry.job_runs(text, "build", ok, {"reader": "true", "unfold": "false", "app": "true", "native": "true"}, "workflow_dispatch"):
        bad.append("`build` skips on a verify run that unfolds nothing; its shards need it")
    skipped = {**ok, "unfold": "skipped", "retry-verdict-unfold": "skipped"}
    code, said, _ = retry.app_gate(text, skipped, {"reader": "true", "unfold": "false"}, "workflow_dispatch", job="real-unfold")
    if code != 0 or "verify" not in said:
        bad.append(f"the gate Real unfold, on a verify run that names none of its jobs, says it wasn't asked for: exit {code}, {said.strip()!r}")
    code, said, _ = retry.app_gate(text, skipped, {"reader": "false"}, "push", job="real-unfold")
    if code != 0 or "doesn't touch the reader" not in said:
        bad.append(f"the gate on a push that doesn't touch the reader still says so: exit {code}, {said.strip()!r}")
    places = re.findall(r'^          - place: "([\d.]+)"$', "\n".join(retry._shards().jobs(text).get("unfold", [])), re.M)
    if tuple(places) != PLACES:
        bad.append(f"PLACES {PLACES} isn't app.yml's `unfold` places {tuple(places)}")
    return bad


def selftest():
    # The checks below run `main`, which writes a stopped dispatch's summary: never into CI's own job summary.
    summary = os.environ.pop("GITHUB_STEP_SUMMARY", None)
    try:
        return _selftest()
    finally:
        if summary is not None:
            os.environ["GITHUB_STEP_SUMMARY"] = summary


def _selftest():
    shards = {"ipad-rotate-midturn": 1, "ipad-place-counting": 1, "duo-scroll": 1, "ipad-taps-edges": 1}
    ok = True

    def check(names, want_only, want_skip=None, note=""):
        nonlocal ok
        only, skip, _ = select(names, shards)
        good = only == want_only and (want_skip is None or skip == want_skip)
        print(f"{'ok' if good else 'FAIL'}: {note}: only={only} skip={skip}")
        ok &= good

    # Main's run 46354781409 (30d4fa79), as red-main read it on 2026-11-30.
    real = "\n".join([
        "iPad place shard (ipad-place-counting) / Tests",
        "Retry (ipad-rotate-midturn) / Tests",
        "iPad (place)",
        "Full suite passed on tree 415b8041125530ee20df9e7b4469af08194886c6",
    ])
    check(real, ["ipad-place-counting", "ipad-rotate-midturn"], ["duo-scroll", "ipad-taps-edges"], "run 46354781409's failed jobs")
    check("Duo shard (duo-scroll) / Tests", ["duo-scroll"], None, "one Duo shard")
    check("Release build for devices\nBuild and unit-test the app", ["release"], list(sorted(shards)), "the Release build")
    check("Unit tests (iPhone Duo), once more", ["unit"], None, "the unit tests' retry")
    check("Build for testing", [], list(sorted(shards)), "a job every run runs: no shard")
    check("", None, [], "no input: the full suite")
    check("iPad (place)\nFull suite passed on tree abc", None, [], "only judges: the full suite")
    check("iPad place shard (ipad-gone) / Tests", None, [], "a shard it doesn't know: the full suite")
    check("Real unfold", None, [], "a job it can't map: the full suite")
    check("iPad place shard (ipad-rotate-midturn) / Tests\nSomething new", None, [], "one unknown among known: the full suite")

    def expect(good, note):
        nonlocal ok
        print(f"{'ok' if good else 'FAIL'}: {note}")
        ok &= bool(good)

    # A person's dispatch (a probe, by hand) that names a job this can't map fails at once, naming the closest job it
    # can, rather than running the full suite: #847's probes (runs 46653747024 and 46653752728) passed "Duo shard
    # (duo-contents)", without " / Tests", and about 12 iPad and Duo jobs held Macs some 10 min until they were cancelled.
    # red-main's own verify runs (ref auto-revert/verify-<sha>) keep the full suite: its list can name jobs this doesn't
    # map, Real unfold's places among them, and the full suite is how it fails closed.
    shards = {**shards, "duo-contents": 1}
    said = stopped("Duo shard (duo-contnts) / Tests\n", "verify_jobs names a job this can't map: x.", {"duo-contents": 1, "ipad-place-late": 1})
    expect("`Duo shard (duo-contnts) / Tests`" in said and "`duo-contents`, `ipad-place-late`" in said
           and "not by anyone else" in said,
           f"a stopped dispatch's summary names what verify_jobs said and the shards it knows: {said!r}")
    try:
        expect(closest("Duo shard (duo-contents)", shards) == "Duo shard (duo-contents) / Tests",
               f"#847's name: the closest is it with ' / Tests': {closest('Duo shard (duo-contents)', shards)!r}")
        expect(closest("iPad place shard (ipad-place-countng) / Tests", shards) == "iPad place shard (ipad-place-counting) / Tests",
               "a shard's name misspelt: the closest shard, in the job's own words")
        expect(closest("Release build", shards) == "Release build for devices", "a job's name cut short: the whole name")
        expect(closest("zzz", shards) is None, "nothing close: no name offered")
        bad = problem("Duo shard (duo-contents)", shards)
        expect(bad and "Duo shard (duo-contents) / Tests" in bad and "Duo shard (duo-contents)" in bad,
               f"a person's dispatch with #847's name fails, naming the job and the closest: {bad!r}")
        expect(problem("iPad (place)", shards), "a person's dispatch naming only a gate fails: it would run the full suite")
        expect(problem("Duo shard (duo-contents) / Tests\nUnit tests (iPhone Duo)", shards) is None,
               "a person's dispatch the script can map passes")
        out = io.StringIO()
        for ref, want in (("probe/reload-anchor-red", 1), ("auto-revert/verify-30d4fa792870", 0)):
            env = {"VERIFY_JOBS": "Duo shard (duo-contents)", "TIMEOUTS": json.dumps(shards), "GITHUB_REF_NAME": ref,
                   "GITHUB_OUTPUT": ""}
            with contextlib.redirect_stdout(out), _env(env):
                code = main(["ci-verify-jobs.py"])
            expect(code == want, f"{ref}: exits {code}, wants {want}")
        said = out.getvalue()
        expect("::error title=verify_jobs::" in said and "Duo shard (duo-contents) / Tests" in said,
               f"the person's dispatch says why, as an error: {said!r}")
        expect("subset=false" in said, "red-main's dispatch still runs the full suite")
        # The workflow stops the run there: a failed `changes` alone starts every macOS job anyway (their `if:` has
        # `!cancelled()`), so the step after it cancels the run before they are created.
        text = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".github", "workflows", "app.yml")).read()
        expect(wiring_problems(text) == [], f"app.yml cancels such a dispatch in `changes`: {wiring_problems(text)}")
        silent = re.sub(r"^.*" + re.escape(CANCEL_SAYS) + r".*\n", "", text, flags=re.M)
        expect(silent != text and any("say it stops itself" in b for b in wiring_problems(silent)),
               f"a cancel that doesn't first say it stops itself is caught: {wiring_problems(silent)}")
    except NameError as err:
        expect(False, f"a person's unmappable verify_jobs fails: {err}")

    # A person's dispatch that names only test jobs doesn't start Real unfold: #847's redispatched probes (runs
    # 46654529417 and 46654536135) mapped to the one Duo shard and still started Real unfold's five places each, 12 Macs
    # for 2 probes. red-main's verify runs keep Real unfold, and so does a list that names one of its jobs.
    def run(names, ref, timeouts=None):
        out = io.StringIO()
        env = {"VERIFY_JOBS": names, "TIMEOUTS": json.dumps(shards) if timeouts is None else timeouts,
               "GITHUB_REF_NAME": ref, "GITHUB_OUTPUT": ""}
        with contextlib.redirect_stdout(out), _env(env):
            code = main(["ci-verify-jobs.py"])
        said = out.getvalue()
        unfold = re.search(r"^unfold=(\w*)$", said, re.M)
        only = re.search(r"^only=(.*)$", said, re.M)
        subset = re.search(r"^subset=(\w*)$", said, re.M)
        return code, unfold and unfold[1], only and (only[1] if subset[1] == "true" else "the full suite")

    probe, red_main = "probe/duo-contents-red", "auto-revert/verify-30d4fa792870"
    duo = "Duo shard (duo-contents) / Tests"
    for names, ref, want, note in (
        (duo, probe, (0, "false", "duo-contents"), "#847's probe, one Duo shard: no Real unfold"),
        (f"{duo}\nUnit tests (iPhone Duo)\nDuo (contents)", probe, (0, "false", "duo-contents unit"),
         "shards, the unit tests and a gate: no Real unfold"),
        (duo, red_main, (0, "true", "duo-contents"), "red-main's verify run of one shard: Real unfold runs"),
        ("Real unfold", red_main, (0, "true", "the full suite"), "red-main's list naming Real unfold: the full suite, as before"),
        (f"{duo}\nUnfold at 0.12 / Place", probe, (0, "true", "duo-contents"), "a person's list naming a place: it unfolds"),
        ("Retry (0.31) / Place", probe, (0, "true", ""), "a place's retry: it unfolds, and no shard runs"),
        (f"{duo}\nJudge the places after their retries", probe, (0, "true", "duo-contents"), "the places' judge: it unfolds"),
        ("Real unfold", probe, (0, "true", ""), "the required check Real unfold: it unfolds"),
        ("Which places were cancelled", probe, (0, "true", ""), "the places' retry plan: it unfolds"),
        ("Unfold at 0.12", probe, (1, None, None), "a place's name cut short still fails, as any unmappable name"),
    ):
        got = run(names, ref)
        expect(got == want, f"{note}: (exit, unfold, only) {got}, wants {want}")
    # The notice says who chose the jobs: run 47014470855, a person's verify run of fix/zoom-only-from-a-cover asking for
    # the unit tests alone, said "(red-main's failed jobs)" (2026-12-03).
    def notice(names, ref):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), _env({"VERIFY_JOBS": names, "TIMEOUTS": json.dumps(shards),
                                                    "GITHUB_REF_NAME": ref, "GITHUB_OUTPUT": ""}):
            main(["ci-verify-jobs.py"])
        return "\n".join(line for line in out.getvalue().splitlines() if line.startswith("::notice::"))
    said = notice("Unit tests (iPhone Duo)", "fix/zoom-only-from-a-cover")
    expect("Verify run: only unit (asked for in verify_jobs)" in said and "red-main" not in said,
           f"a person's verify run of the unit tests says they were asked for: {said!r}")
    said = notice("Unit tests (iPhone Duo)", red_main)
    expect("Verify run: only unit (red-main's failed jobs)" in said, f"red-main's verify run says so: {said!r}")
    expect(run(duo, probe, timeouts="") == (0, "true", "the full suite"),
           f"a shard list it can't read: the full suite, places and all: {run(duo, probe, timeouts='')}")
    expect('"Unfold at 0.12 / Place"' in (problem("Unfold at 0.12", shards) or ""),
           f"a place's name cut short: the closest is the place's job: {problem('Unfold at 0.12', shards)!r}")
    # app.yml: the unfold jobs read `changes`' `reader`, which a verify run that names no Real unfold job turns false.
    text = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".github", "workflows", "app.yml")).read()
    try:
        bad = unfold_wiring_problems(text)
    except NameError as err:
        bad = [str(err)]
    expect(bad == [], f"app.yml starts no place when the verify run names none: {bad}")

    # A verify run is dispatched on main with the red commit in the input `sha` (ourostack/.github#540: a branch at an
    # older commit whose workflow files differ from main's is refused with 403), so every job App runs checks that
    # commit out: App's own, its shards' and Real unfold's places.
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".github", "workflows")
    for name in ("app.yml", "ui-tests.yml", "real-unfold-place.yml"):
        with open(os.path.join(root, name)) as fh:
            text = fh.read()
        left = unpinned(text)
        expect(not left, f"{name}: every checkout takes the verify run's commit ({len(left)} don't: {left[:3]})")
        expect("\n      sha:" in text if name == "app.yml" else True, f"{name}: a manual run takes the commit to test as `sha`")
    expect(unpinned("    steps:\n      - uses: actions/checkout@v4\n      - run: x\n") == [2], "a bare checkout is caught")
    expect(unpinned("      - uses: actions/checkout@v4\n        with:\n          fetch-depth: 0\n") == [1], "one with other inputs too")
    expect(unpinned(f"      - uses: actions/checkout@v4\n        with:\n          ref: {VERIFY_REF}\n") == [], "a pinned one passes")

    # A person's verify run of a branch also runs every shard whose list has a UI test class the branch changes, on
    # every device main runs it on. #921 changed ContentsCloseUITests, which main runs in duo-contents and
    # ipad-reviewer-contents; its verify run (46955929679) named only duo-contents, and main went red on the iPad shard
    # the first time it ran there (run 46964257648, ipad-reviewer-contents, testAFastSwipeDownFromTheHeaderClosesContents).
    contents = "GatefoldUITests/ContentsCloseUITests.swift"
    listed = "\n".join([
        "main|iPad Pro 13-inch|ContentsCloseUITests/testAFastSwipeDownFromTheHeaderClosesContents\tipad-reviewer-contents",
        "main|iPad Pro 13-inch|ContentsCloseUITests/testEveryPanelClosesTheSameWay\tipad-reviewer-contents",
        "main|iPhone Duo|ContentsCloseUITests/testAFastSwipeDownFromTheHeaderClosesContents\tduo-contents",
        "pr|iPhone Duo|ContentsCloseUITests/testEveryPanelClosesTheSameWay\tduo-sheets",
        "main|iPhone Duo|ContentsCloseUITestsMore/testX\tduo-scroll",
        "main|iPad Pro 13-inch|PageResponderUITests/testTypingKeepsItsKeys\tipad-taps-rest",
    ]) + "\n"
    sources = {
        contents: "final class ContentsCloseUITests: XCTestCase {\n  func testA() { _ = ReaderReads.opened(app) }\n}\n",
        "GatefoldUITests/NewOneUITests.swift": "@MainActor\nfinal class NewOneUITests: XCTestCase {}\n",
        "GatefoldUITests/PageResponderUITests.swift": "final class PageResponderUITests: XCTestCase {\n"
                                                      "  func testB() { app.buttons[\"x\"].tapGently() }\n}\n",
        "GatefoldUITests/ReaderReads.swift": "enum ReaderReads {\n  static func opened(_ app: XCUIApplication) {}\n}\n",
        "GatefoldUITests/Gestures.swift": "extension XCUIElement {\n  func tapGently() { settle() }\n}\n",
        "GatefoldUITests/Settle.swift": "extension XCUIElement {\n  func settle() {}\n}\n",
        "GatefoldUITests/Unused.swift": "private struct NobodyUsesThis {}\nfunc orThisEither() {}\n",
        "GatefoldUITests/Empty.swift": "// nothing defined here\n",
        "GatefoldUITests/Watcher.swift": "final class Watcher: NSObject, XCTestObservation {\n"
                                         "  func testCaseWillStart(_ t: XCTestCase) {}\n}\n",
    }
    read = sources.get
    files = sorted(sources)
    try:
        got = edited_shards([contents], read, listed, files)
        expect(got == (["duo-contents", "ipad-reviewer-contents"], []),
               f"#921: a test class two shards list selects both, from main's lists only: {got}")
        got = edited_shards([contents, "Gatefold/Reader/ReaderSheets.swift", "GatefoldUITests/Gone.swift",
                             "GatefoldUITests/Sub/Deeper.swift", "README.md"], read, listed, files)
        expect(got == (["duo-contents", "ipad-reviewer-contents"], []),
               f"app code, a deleted test file, a nested file and Markdown add nothing: {got}")
        shards_got, bad = edited_shards(["GatefoldUITests/NewOneUITests.swift"], read, listed, files)
        expect(shards_got == [] and len(bad) == 1 and "NewOneUITests" in bad[0],
               f"a changed class in no shard's list fails closed: {shards_got} {bad}")
        # A changed helper (a file with no test class) runs in every shard whose classes use a type or function it
        # defines, through other helpers too; one whose names no test class uses fails closed, saying what to do.
        got = edited_shards(["GatefoldUITests/ReaderReads.swift"], read, listed, files)
        expect(got == (["duo-contents", "ipad-reviewer-contents"], []),
               f"a helper's type, used by ContentsCloseUITests: both its shards: {got}")
        got = edited_shards(["GatefoldUITests/Settle.swift"], read, listed, files)
        expect(got == (["ipad-taps-rest"], []),
               f"a helper's method, used by another helper's, used by PageResponderUITests: its shard: {got}")
        shards_got, bad = edited_shards(["GatefoldUITests/Watcher.swift"], read, listed, files)
        expect(shards_got == [] and len(bad) == 1 and "runs around every test" in bad[0]
               and "dispatch again with verify_jobs empty to run the full suite" in bad[0],
               f"a test observer (IdleGuard's kind) no test names: it acts on every test, so the full suite: {bad}")
        for helper in ("GatefoldUITests/Unused.swift", "GatefoldUITests/Empty.swift"):
            shards_got, bad = edited_shards([helper], read, listed, files)
            expect(shards_got == [] and len(bad) == 1 and helper in bad[0]
                   and "dispatch again with verify_jobs empty to run the full suite" in bad[0],
                   f"{helper}: no test class uses what it defines: fails closed, saying what to do: {bad}")
    except (NameError, TypeError) as err:
        expect(False, f"a changed UI test selects every shard that lists it: {err}")

    # Through main(): the changed files (CHANGED) and the lists (LISTED), as app.yml's verify step passes them.
    import tempfile
    with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as fh:
        fh.write(listed)
        listed_path = fh.name
    wide = {**shards, "ipad-reviewer-contents": 1, "duo-sheets": 1, "ipad-taps-rest": 1}

    def edited(names, ref, changed, only_tests=""):
        out = io.StringIO()
        env = {"VERIFY_JOBS": names, "TIMEOUTS": json.dumps(wide), "GITHUB_REF_NAME": ref, "GITHUB_OUTPUT": "",
               "CHANGED": changed, "LISTED": listed_path, "ONLY_TESTS": only_tests}
        real = globals().get("read_source"), globals().get("ui_files")
        globals()["read_source"], globals()["ui_files"] = (lambda path: sources.get(path)), (lambda: files)
        try:
            with contextlib.redirect_stdout(out), _env(env):
                code = main(["ci-verify-jobs.py"])
        finally:
            globals()["read_source"], globals()["ui_files"] = real
        said = out.getvalue()
        only = re.search(r"^only=(.*)$", said, re.M)
        return code, only and only[1], said

    code, only, said = edited(duo, "test/the-header-swipe-starts-clear-of-the-top-edge", contents)
    expect((code, only) == (0, "duo-contents ipad-reviewer-contents") and "ipad-reviewer-contents" in said.split("::notice::")[-1],
           f"#921's verify run: duo-contents named, ipad-reviewer-contents added and said: {(code, only)}")
    code, only, said = edited(duo, red_main, contents)
    expect((code, only) == (0, "duo-contents"), f"red-main's verify run runs only main's failed jobs: {(code, only)}")
    code, only, said = edited(duo, probe, "GatefoldUITests/NewOneUITests.swift")
    expect(code == 1 and "::error title=verify_jobs::" in said and "NewOneUITests" in said,
           f"a changed class in no shard: the dispatch fails, naming it: {(code, said)}")
    code, only, said = edited(duo, probe, "GatefoldUITests/Settle.swift")
    expect((code, only) == (0, "duo-contents ipad-taps-rest") and "Settle.swift" in said and "PageResponderUITests" in said,
           f"a changed helper: the shards of the classes that use it, named in the notice: {(code, only)}")
    code, only, said = edited(duo, probe, "GatefoldUITests/Unused.swift")
    expect(code == 1 and "::error title=verify_jobs::" in said and "verify_jobs empty" in said,
           f"a helper no test class uses: the dispatch fails, saying what to do: {(code, said)}")
    code, only, said = edited(duo, probe, "")
    expect((code, only) == (0, "duo-contents"), f"no UI test changed: only what was named: {(code, only)}")
    # A probe's dispatch (only_tests): the named shards run only the named tests, and a changed class in no shard's
    # list, the probe's own, neither fails the dispatch nor adds a shard.
    code, only, said = edited(duo, probe, "GatefoldUITests/NewOneUITests.swift GatefoldUITests/Settle.swift", "NewOneUITests")
    expect((code, only) == (0, "duo-contents") and "only NewOneUITests (only_tests)" in said,
           f"only_tests: the named shard alone, saying it runs only the probe's tests: {(code, only, said)}")
    for names, ref, why in (("", probe, "no verify_jobs: every shard would run them"),
                            ("Build for testing", probe, "verify_jobs names no shard"),
                            ("Real unfold", red_main, "a list that maps to the full suite")):
        code, only, said = edited(names, ref, "", "NewOneUITests")
        expect(code == 1 and "::error title=only_tests::" in said and only is None,
               f"only_tests with {why}: the dispatch fails and nothing runs: {(code, only, said)}")
    os.unlink(listed_path)
    text = open(os.path.join(root, "app.yml")).read()
    step = text[text.find("      - id: verify\n"):]
    step = step[:step.find("\n      - ", 10)]
    expect("CHANGED:" in step and "LISTED:" in step, "app.yml's verify step passes the changed files and the lists")
    # A failed `ci-shards.py check` left the lists empty, and the dispatch said a changed class was "in no shard's list"
    # (run 47359886984: the check's real complaint, a new test with no slowest pass, went to /dev/null). The step says
    # the check's own errors and stops.
    expect("2>/dev/null" not in step and 'grep "^::error" "$LISTED"' in step,
           "app.yml's verify step shows a failed shard check's own errors, not a missing class")
    # only_tests reaches this script and the shard check here, and the shards only in a dispatch: a push or a pull
    # request never reads it, so main and normal verifies keep their lists and the full check.
    expect("ONLY_TESTS: ${{ inputs.only_tests }}" in step and '--only-tests "$ONLY_TESTS"' in step,
           "app.yml's verify step passes only_tests to this script and to the shard check")
    expect("inputs.verify_jobs != '' || inputs.only_tests != ''" in step,
           "app.yml's verify step runs when only_tests is given without verify_jobs, so the dispatch fails there")
    shard_text = open(os.path.join(root, "ui-tests.yml")).read()
    expect("ONLY: ${{ github.event_name == 'workflow_dispatch' && github.event.inputs.only_tests || '' }}" in shard_text,
           "ui-tests.yml reads only_tests in a dispatch alone")
    return ok


@contextlib.contextmanager
def _env(values):
    saved = {k: os.environ.get(k) for k in values}
    os.environ.update(values)
    try:
        yield
    finally:
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v


def stopped(names, bad, shards):
    """The run's summary when a person's dispatch stops on verify_jobs (app.yml then cancels the run, so its macOS jobs
    never start): what verify_jobs said, why it can't run, and every shard it knows. Two lanes read four such cancels as
    someone else cancelling their run. Returns the text, also written to GITHUB_STEP_SUMMARY when there is one."""
    listed = "\n".join(f"- `{n.strip()}`" for n in names.splitlines() if n.strip()) or "- (empty)"
    known = ", ".join(f"`{s}`" for s in sorted(shards)) or "(none: the shard list couldn't be read)"
    text = (f"## This run stopped itself: verify_jobs can't be mapped\n\n{bad}\n\nNothing ran, and the run is cancelled "
            "by its own check (`Stop this run`), not by anyone else.\n\nverify_jobs was:\n\n"
            f"{listed}\n\nA shard is named as its job shows it, `<...> shard (<shard>) / Tests`. The {len(shards)} "
            f"shards this run knows: {known}.\n")
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as f:
            f.write(text)
    return text


def main(argv):
    if argv[1:] == ["--selftest"]:
        return 0 if selftest() else 1
    try:
        shards = json.loads(os.environ.get("TIMEOUTS") or "{}")
    except ValueError:
        shards = {}
    names = os.environ.get("VERIFY_JOBS", "")
    # A probe's dispatch (app.yml's input `only_tests`) runs only the UI tests it names, in place of each shard's lists
    # (ui-tests.yml), so it must name the shards: without them every shard would run those tests, or the full suite
    # would. It runs a probe's one test without the rest of its shard's lists.
    only_tests = os.environ.get("ONLY_TESTS", "").split()
    if only_tests and not shards:
        print("::error title=only_tests::The shard list couldn't be read, so only_tests can't be held to the shards "
              "verify_jobs names. Nothing runs (scripts/ci-verify-jobs.py).")
        return 1
    if only_tests and not names.strip():
        print("::error title=only_tests::only_tests runs its tests in the shards verify_jobs names, and verify_jobs is "
              "empty, so every shard would run them. Name the shards in verify_jobs. Nothing runs "
              "(scripts/ci-verify-jobs.py).")
        return 1
    if not shards and names.strip():
        print("::notice::The shard list couldn't be read: the full suite runs.")
        write(None, [])
        return 0
    # A person's dispatch (a probe, by hand) fails here rather than run the full suite on a name it can't map; red-main's
    # verify runs (on auto-revert/verify-<sha>) keep the full suite, since their lists can name jobs this doesn't map.
    if not os.environ.get("GITHUB_REF_NAME", "").startswith(RED_MAIN_REF):
        bad = problem(names, shards)
        if bad:
            print(f"::error title=verify_jobs::{bad} Nothing runs: this run stops itself, as cancelled, rather than run "
                  f"the full suite; nobody else cancelled it (scripts/ci-verify-jobs.py). The {len(shards)} shards it "
                  "knows are in the run's summary. Dispatch again with the names as the run's jobs show them.")
            stopped(names, bad, shards)
            return 1
    # Real unfold runs in red-main's verify runs, as it always has, and in a person's when the list names one of its jobs.
    red_main = os.environ.get("GITHUB_REF_NAME", "").startswith(RED_MAIN_REF)
    only, skip, notice = select(names, shards, places=not red_main)
    if only_tests and not any(o in shards for o in only or []):
        print("::error title=only_tests::only_tests needs verify_jobs to name at least one shard to run its tests in, and "
              "it names none it can map. Nothing runs (scripts/ci-verify-jobs.py).")
        return 1
    # A person's verify run of a branch also runs every shard that lists a UI test class the branch changes (CHANGED,
    # against main; LISTED, `ci-shards.py check --list`): #921's run named duo-contents only, and main went red on
    # ipad-reviewer-contents, which runs the same class. It fails closed on a changed class no shard lists.
    changed = [c for c in os.environ.get("CHANGED", "").split() if UI_TEST.match(c)]
    # A probe's dispatch (only_tests) runs no shard's lists, so it adds no shard for them: it proves nothing for a tree.
    if only_tests:
        notice += (f" Its shards run only {' '.join(only_tests)} (only_tests), not their lists, and no shard is added "
                   "for the UI tests this branch changes.")
    elif not red_main and only is not None and changed:
        try:
            with open(os.environ.get("LISTED") or "") as f:
                listed = f.read()
        except OSError:
            listed = ""
        via = []
        added, bad = edited_shards(changed, read_source, listed, ui_files(), via)
        if not listed:
            bad = bad or ["the shards' lists couldn't be read (LISTED)"]
        if bad:
            print(f"::error title=verify_jobs::This branch changes UI tests a verify run of these jobs wouldn't run: "
                  f"{'; '.join(bad)}. Nothing runs (scripts/ci-verify-jobs.py).")
            return 1
        unknown = [a for a in added if a not in shards]
        if unknown:
            print(f"::error title=verify_jobs::This branch changes UI tests in shards App doesn't run ({' '.join(unknown)}). "
                  "Nothing runs (scripts/ci-verify-jobs.py).")
            return 1
        more = [a for a in added if a not in only]
        if more:
            only = sorted(set(only) | set(more))
            skip = [s for s in skip if s not in more]
            notice = (f"Verify run: only {' '.join(only)}: the jobs named, and every shard that runs a UI test class this "
                      f"branch changes ({' '.join(more)} added{'; ' + '; '.join(via) if via else ''}); "
                      f"{len(skip)} shards don't run.")
    unfold = red_main or any(unfolds(n) for n in names.splitlines())
    if only is not None and not unfold:
        notice += " Real unfold doesn't run: the list names none of its jobs."
    if notice:
        print(f"::notice::{notice}")
    write(only, skip, unfold)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

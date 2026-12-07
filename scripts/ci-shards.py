"""Checks the UI test shards' lists in app.yml against the tests in GatefoldUITests (gatefold#39).

    python3 -I scripts/ci-shards.py check [--list] [--expect] [--only-tests "CLASS[/test] ..."]
    python3 -I scripts/ci-shards.py write [--fold]
    python3 -I scripts/ci-shards.py timeouts [--edited DEVICE "CLASS ..."]...
    python3 -I scripts/ci-shards.py lists
    python3 -I scripts/ci-shards.py canary          # a CI pull request's staged canary: its matrix, and the shards it covers
    python3 -I scripts/ci-shards.py --selftest

Each shard job in app.yml (one that calls ui-tests.yml) lists `tests`, `skip` and `pr_tests` per matrix entry, under
GatefoldUITests: a class, or a class and a test. For each tier (`pr`: a pull request that runs the PR lists; `main`:
main and full-list pull requests) this fails when
  - an entry names no test in the sources (a renamed test would otherwise drop out of CI quietly),
  - a skipped test is not in its shard's `tests`, or runs in no other shard on that device on main,
  - a `tests` entry has every test it names skipped (it runs nothing, and the test step fails "matched no test"),
  - a shard has no `tests` list (an empty list would run the whole suite), or a PR list with no `pr_when`,
  - one test runs in two shards on the same device in the same tier,
  - a shard's `timeout` line, while it has one, differs from the limit derived for it (below), or a shard job
    doesn't pass ui-tests.yml the limit `changes` derived for it (DERIVED below), or `changes` doesn't derive them on
    every event,
  - a test that a shard runs has no slowest pass in scripts/ci-shards/, or a slowest pass there is for a device no
    shard runs it on,
  - a UI test source has an `async` setUp, tearDown or test method (ASYNC_WHY below; gatefold#395),
  - a test in GatefoldUITests (subfolders too) runs on main in no shard and isn't in scripts/ci-shards.unrun, the
    tests CI doesn't run, each `Class[/test]<TAB>why`; or a line there names no test, has no why, or names a test a
    shard runs. A class a list stops naming, when the lists move, fails here by name.
--only-tests (a probe's dispatch, app.yml's input `only_tests`, which runs only those tests in the shards verify_jobs
names) fails on a name that is no test, and lets those tests run on main in no shard: a probe's test needs no place.
--list prints every "tier|device|test" with its shard. --expect fails unless that set equals the one scripts/ci-shards/
records, so a test leaves CI only by a visible edit there: after adding or removing a test, `write` rewrites those
files from the shards, and the diff shows what changed.
scripts/ci-shards/ holds one file per test, <Class>/<test>, so two pull requests that each add a test add two files and
never conflict (gatefold#639, #660, #664 and #667 each conflicted on the one-file lists this replaced, and each
conflict restarted hours of tests). A file has a line `tier|device` for each tier and device a shard runs the test in
(`write` writes these), then `device<TAB>seconds` for its slowest pass on that device, then any notes. Its README.md
says where the seconds come from.
A line may name the shard too, `tier|device|shard`: the test then joins that shard's lists, `tests` on main and
`pr_tests` on pr (shards, merge), so a pull request adds a test to a shard with its own file and never edits app.yml,
whose lists two such pull requests conflicted on. Each shard's lists are app.yml's merged with these, wherever they are
read: this check, `timeouts`, `lists` (printed as one line of JSON, {shard: {tests, skip, pr_tests}}, which `changes`
passes on to each shard job), the retry plan and the lane pick. The store and app.yml disagree only when they put one
test in two shards on one device and tier, and check fails on that by name; a test only the store places is no
mismatch. app.yml's inline lists are deprecated: a pull request made before this still adds to them and still counts,
and a later `write --fold` moves them into the store. Until then `write` writes `tier|device` for a test app.yml's
lists run and `tier|device|shard` for one only the store places, keeps each line in the form it had, and, where
app.yml's lists moved a test the store named a shard for, follows app.yml.
`write --fold` retired them on 2026-11-29; until then, and again if a late pull request adds lines to them, the
one-file lists the store replaced are an overlay: scripts/ci-shards.expect
(`tier|device|Class/test`) and scripts/ci-shards.times (`device|Class/test<TAB>seconds`), with each shard's `timeout:`
line in app.yml. A pull request made before the store adds its test's lines there, as it always did, and merges
cleanly on top of the store; the store reads them in (read_data below). Each overlay line must agree with the store,
and each `timeout:` line with the limit derived for its shard, or check fails and names the line; `write` keeps both
in step. `write --fold` moves the overlay's lines into the store and deletes the overlay and the `timeout:` lines, at
a moment when no open pull request adds a test.
`timeouts` prints each shard's job limit, {shard: minutes} as one line of JSON, for `changes` to pass on: `<setup> +
2 x <slowest> + 5 + 12` rounded up, where <setup> is the `boot` ui-tests.yml gives the time-left action (gatefold#198),
<slowest> the minutes its tests' slowest passes add up to in scripts/ci-shards/, for whichever of its two lists (main
or PR) runs longer, and 5 the test step's minutes no test gets (LAUNCH below; gatefold#260). It is derived, not kept in
app.yml, so two pull requests that change a shard's tests each add a file and never conflict on a number. A shard
measured on main (scripts/ci-shard-caps/<shard>, read_caps) gives its tests no more than 1.5 x its slowest green test
step there, plus 2 x the slowest pass of each test that step didn't run: the formula's twice-every-slowest-pass gave
ipad-taps-rest 254 min for a step whose slowest green run took 107 (`capped`).
With `--edited`, DEVICE's smoke shard is sized for what it runs on a pull request that edits those UI test classes:
the same formula over its PR list and every test of each class (gatefold#260).
Reads only; no dependencies beyond python3. It runs in the job `CI scripts, offline`, which `GatefoldCore tests` (a
required check) stands for (gatefold#241).
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORKFLOW = os.path.join(ROOT, ".github", "workflows", "app.yml")
SHARD = os.path.join(ROOT, ".github", "workflows", "ui-tests.yml")
RESERVE = 12  # the time-left action's default, kept for the logs after the tests
# Minutes of the budget that no test gets (gatefold#260): xcodebuild takes up to 3 min to start the first test and end
# the run (159 s at the 99th percentile of 4008 green test steps, 2026-11-08 to 11-12). It once held ci-within.py's
# 2 min stop (its GRACE) too; since gatefold#353 the time-left action takes that from the reserve, so these 5 leave 2 spare.
LAUNCH = 5
STORE_NAME = "scripts/ci-shards"
STORE = os.path.join(ROOT, STORE_NAME)
# The one-file lists the store replaced; `write` moves a leftover's slowest passes into the store (a branch from before).
LEGACY = ("scripts/ci-shards.times", "scripts/ci-shards.expect")
SOURCES = os.path.join(ROOT, "GatefoldUITests")
# Each shard's measured test step (`read_caps`): its tests' budget is never more than that measurement with headroom,
# plus an allowance for each test the measured step didn't run and for each one that has grown since (`capped`).
CAPS_NAME = "scripts/ci-shard-caps"
CAPS = os.path.join(ROOT, CAPS_NAME)
# Half again on the slowest green test step measured: each measured shard's slowest green step ran 1.1 to 1.9 times
# its median (scripts/ci-shard-caps/README.md), so this gives 1.7 to 2.9 times the median.
HEADROOM = 1.5
# Fewer green steps measured than this and the shard keeps the formula alone: a few runs say little about the slowest.
CAP_RUNS = 10
TIERS = ("pr", "main")
UNRUN_NAME = "scripts/ci-shards.unrun"
UNRUN = os.path.join(ROOT, UNRUN_NAME)
WRITE = "python3 -I scripts/ci-shards.py write"
SHARD_NAME = re.compile(r"[A-Za-z0-9_.-]+")
LIST_KEYS = ("tests", "skip", "pr_tests")


# Since Xcode 26, an issue recorded with continueAfterFailure off, in an async test or a class with an async setUp or
# tearDown, ends the test runner (exit 75, EX_TEMPFAIL) so xcodebuild relaunches it for the next test: XCTest stops a
# test with an Objective-C exception, which Swift concurrency can't unwind (https://developer.apple.com/forums/thread/809989).
# xcodebuild then fails the shard with "The test runner exited with code 75", even when that issue was an expected one
# (Quit.swift's allowed "Failed to terminate") and every test passed (gatefold#395, run 45205295629). So no UI test
# source has one, whatever its continueAfterFailure says today.
ASYNC = re.compile(r"\bfunc\s+(setUp|tearDown|setUpWithError|tearDownWithError|test\w*)\s*\([^)]*\)\s*async\b")
ASYNC_WHY = ("is async: an issue with continueAfterFailure off then ends the test runner with exit 75 and fails the "
             "shard (gatefold#395). Make it sync (`setUpWithError() throws` for a setUp that throws)")


def async_in(text, name):
    """Where `name`'s text declares an async setUp, tearDown or test method, as problems."""
    return [f"GatefoldUITests/{name}:{n}: `{m.group(0)}` {ASYNC_WHY}"
            for n, line in enumerate(text.splitlines(), 1) for m in [ASYNC.search(line)] if m]


def swift_sources(sources_dir):
    """Every .swift file of the target, subfolders too (project.yml's `sources: [GatefoldUITests]` takes them all), as
    paths relative to it."""
    found = []
    for folder, dirs, files in os.walk(sources_dir):
        dirs.sort()
        found += [os.path.relpath(os.path.join(folder, n), sources_dir) for n in sorted(files) if n.endswith(".swift")]
    return found


def async_problems(sources_dir):
    problems = []
    for name in swift_sources(sources_dir):
        with open(os.path.join(sources_dir, name), encoding="utf-8") as f:
            problems += async_in(f.read(), name)
    return problems


def read_tests(sources_dir):
    """{class: [test, ...]} from the UI test sources: test methods of each XCTestCase subclass."""
    tests = {}
    for name in swift_sources(sources_dir):
        with open(os.path.join(sources_dir, name), encoding="utf-8") as f:
            tests_in(f.read(), tests)
    return tests


def read_unrun_text(text):
    """({"Class" or "Class/test": why}, problems) from the unrun file: `Class[/test]<TAB>why`."""
    unrun, problems = {}, []
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        name, _, why = line.partition("\t")
        name = name.strip()
        if not why.strip():
            problems.append(f"line {n}: {name} needs a reason: `{name}<TAB><why CI doesn't run it>`")
        if name in unrun:
            problems.append(f"line {n}: {name} is listed twice")
        unrun[name] = why.strip()
    return unrun, problems


def unrun_problems(tests, runs, unrun, probe=()):
    """Every test of every UI test class runs on main in a shard on some device (plan() holds it to one shard per
    device), or is in the unrun file: a class no list names, or one a list stopped naming, fails here by name. A test
    `probe` names (a class, or Class/test: a probe's dispatch, app.yml's `only_tests`) needs neither."""
    on_main = {t for tier, _, t in runs if tier == "main"}
    out = []
    for cls in sorted(tests):
        for t in tests[cls]:
            name = f"{cls}/{t}"
            if name not in on_main and cls not in unrun and name not in unrun and not covers(" ".join(probe), name):
                out.append(f"GatefoldUITests has {name}, but no shard runs it on main: add the line "
                           f"`main|<device>|<shard>` to {STORE_NAME}/{name} (and its slowest pass there), or, if CI "
                           f"must not run it, a line `{name}<TAB><why>` (or its class) in {UNRUN_NAME}")
    for name in sorted(unrun):
        cls, _, method = name.partition("/")
        if cls not in tests or (method and method not in tests[cls]):
            out.append(f"{UNRUN_NAME}: {name} names no test in GatefoldUITests: remove its line")
            continue
        running = sorted(t for t in ([name] if method else [f"{cls}/{m}" for m in tests[cls]]) if t in on_main)
        if running:
            out.append(f"{UNRUN_NAME}: {name} says CI doesn't run it, but a shard runs {', '.join(running)} on main: "
                       "remove its line (or name only the tests no shard runs)")
    return out


def tests_in(text, tests):
    cls = None
    for line in text.splitlines():
        # A top-level type: an XCTestCase subclass starts a class; any other type or extension ends it.
        m = re.match(r"(?:(?:final|private|fileprivate|public|internal|open)\s+)*"
                     r"(class|struct|enum|extension|actor|protocol)\s+(\w+)\s*(:\s*XCTestCase\b)?", line)
        if m:
            cls = m.group(2) if m.group(1) == "class" and m.group(3) else None
            if cls:
                tests.setdefault(cls, [])
            continue
        m = re.match(r"\s*func\s+(test\w*)\s*\(", line)
        if m and cls:
            tests[cls].append(m.group(1))
    return tests


def jobs(text):
    """{job id: [lines]} for the top-level jobs."""
    out, job, inside = {}, None, False
    for line in text.splitlines():
        if line.startswith("jobs:"):
            inside = True
            continue
        if not inside:
            continue
        m = re.match(r"  ([A-Za-z0-9_-]+):\s*$", line)
        if m:
            job = m.group(1)
            out[job] = []
        elif job and (line.startswith("   ") or not line.strip()):
            out[job].append(line)
        elif line.strip() and not line.startswith(" "):
            break
    return out


def scalar(value):
    value = re.sub(r"\s+#.*$", "", value.strip())
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        value = value[1:-1]
    return value


def shards(text, placed=None, problems=None):
    """[(job, device, entry)] for every matrix entry of a job that calls ui-tests.yml, its lists (`tests`, `skip`,
    `pr_tests`) merged with the tests the store places in its shard (`placed`, read_placed's; the store's when None):
    see merge. Every reader of the lists (plan, the timeouts, `lists` for the shard jobs, the retry plan, the lane
    pick) reads them here. `problems`, when given, gets each placement its shard can't take."""
    if placed is None:
        placed = read_placed()
    # A placement of a test GatefoldUITests no longer has stays in the lists on purpose: plan names it (existing),
    # so `check` fails on it, rather than the test dropping out of the lists without a word.
    by_shard = {}
    for (tier, device, test), name in sorted(placed.items()):
        by_shard.setdefault(name, []).append((tier, device, test))
    found = []
    for job, lines in jobs(text).items():
        body = "\n".join(lines)
        if "uses: ./.github/workflows/ui-tests.yml" in body:
            device = re.search(r"^\s+device:\s*(.+)$", body, re.M)
            device = scalar(device.group(1)) if device else "?"
            for entry in matrix_entries(lines):
                got = merge(entry, device, by_shard.get(entry.get("shard"), []))
                found.append((job, device, got[0]))
                if problems is not None:
                    problems += [f"{job} shard {entry.get('shard', '?')}: {p}" for p in got[1]]
    return found


def covers(names, test):
    """Does a list of names (classes, or Class/test) name `test`?"""
    words = names.split()
    return test in words or test.split("/", 1)[0] in words


def merge(entry, device, places):
    """(entry with each test the store places in its shard added to its lists, problems). `places`: [(tier, device,
    Class/test)] placed in this shard. A test on `main` joins `tests`; on `pr`, `pr_tests` (in place of `none`). A test
    the lists already run there changes nothing, so the store naming each test's shard (as `write` records it) gives
    the lists app.yml has. One on another device is placement_problems'. Named, and left out: a test the shard skips,
    and one placed on `pr` alone in a shard whose PR list is its main list (no `pr_tests`)."""
    out, problems = dict(entry), []
    for tier in TIERS[::-1]:  # main first: on a shard with no `pr_tests`, a test placed on main runs on pr too
        for t, d, test in places:
            if t != tier or d != device:
                continue
            on_main = covers(out.get("tests", ""), test) and not covers(out.get("skip", ""), test)
            pr = out.get("pr_tests", "").strip()
            if tier == "main":
                if on_main:
                    continue
                if covers(out.get("skip", ""), test):
                    problems.append(f"{STORE_NAME}/{test} places it in this shard on main, but the shard skips it in "
                                    "app.yml: drop it from `skip`, or place it in the shard that runs it")
                    continue
                out["tests"] = f"{out.get('tests', '').strip()} {test}".strip()
            elif not pr:
                if not on_main:
                    problems.append(f"{STORE_NAME}/{test} places it in this shard on pr alone, but the shard runs its "
                                    f"main list on a pull request (no `pr_tests`): place it on main too (`main|{device}"
                                    f"|{entry.get('shard', '?')}`)")
            elif pr == "none":
                out["pr_tests"] = test
            elif not covers(pr, test):
                out["pr_tests"] = f"{pr} {test}"
    return out, problems


def placement_problems(text, placed):
    """A test the store places in a shard app.yml doesn't have, or in one on another device."""
    devices = {e.get("shard"): d for _, d, e in shards(text, {})}
    out = []
    for (tier, device, test), name in sorted(placed.items()):
        if name not in devices:
            out.append(f"{STORE_NAME}/{test} places it in {name} on {tier}, but app.yml has no shard {name}: name one "
                       f"that runs on the {device}")
        elif devices[name] != device:
            out.append(f"{STORE_NAME}/{test} places it in {name} on the {device}, but {name} runs on the "
                       f"{devices[name]}: name a {device} shard")
    return out


def merged_lists(text, placed=None):
    """{shard: {tests, skip, pr_tests}}: each shard's lists as it runs them, app.yml's merged with the store's (shards).
    `changes` prints them (step `lists`), and each shard job passes its shard's to ui-tests.yml (MERGED)."""
    return {e.get("shard", "?"): {k: e.get(k, "") for k in LIST_KEYS} for _, _, e in shards(text, placed)}


def canary(text, placed=None):
    """({"include": [{shard, device, sim, lane}]}, [shard]): a CI pull request's staged full suite (app.yml's job
    `canary`, `changes`' `staged`). Its canary is every `pr_when: smoke` shard, run with its pull-request list, before
    the full suite. The shards listed second ran their whole full list in it (no skip, and every test of `tests`, by
    name, is in `pr_tests`), so the full suite reports them instead of running them again. A class in `tests`, a skip
    or a test the pull-request list lacks keeps a shard in the full suite: its full list tests what the canary didn't."""
    sims = {}
    for job, lines in jobs(text).items():
        m = re.search(r"^\s+sim:\s*(.+)$", "\n".join(lines), re.M)
        if m:
            sims[job] = scalar(m.group(1))
    include, canaried = [], []
    for job, device, e in shards(text, placed):
        if e.get("pr_when") != "smoke":
            continue
        include.append({"shard": e["shard"], "device": device, "sim": sims.get(job, "?"), "lane": int(e["lane"])})
        full, pr = e.get("tests", "").split(), set(e.get("pr_tests", "").split())
        if full and not e.get("skip", "").split() and set(full) <= pr:
            canaried.append(e["shard"])
    return {"include": include}, canaried


def print_canary():
    """`canary`: the canary's matrix and the shards it covers, as `changes` writes them to its outputs."""
    with open(WORKFLOW, encoding="utf-8") as f:
        matrix, canaried = canary(f.read())
    print("canary=" + json.dumps(matrix, separators=(",", ":")))
    print("canaried=" + " ".join(canaried))
    return 0


def print_lists():
    """`lists`: print merged_lists as one line of JSON, and on stderr each test the store adds to a shard."""
    with open(WORKFLOW, encoding="utf-8") as f:
        text = f.read()
    got = merged_lists(text)
    inline = merged_lists(text, {})
    for name in sorted(got):
        for k in LIST_KEYS:
            if got[name][k] != inline[name][k]:
                print(f"{name} {k}: {inline[name][k] or '(none)'} -> {got[name][k]} (from {STORE_NAME}/)", file=sys.stderr)
    print(json.dumps(got, separators=(",", ":"), sort_keys=True))
    return 0


def matrix_entries(lines):
    entries, entry, key, key_indent = [], None, None, 0
    for line in lines:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(line) - len(line.lstrip())
        m = re.match(r"\s*- shard:\s*(.+)$", line)
        if m:
            entry = {"shard": scalar(m.group(1))}
            entries.append(entry)
            key, key_indent = None, indent + 2
            continue
        if entry is None:
            continue
        if indent < key_indent:
            entry, key = None, None
            continue
        if key is not None and indent > key_indent:
            entry[key] = (entry[key] + " " + stripped).strip()
            continue
        m = re.match(r"\s*([A-Za-z_]+):\s*(.*)$", line)
        if m and indent == key_indent:
            value = m.group(2)
            if value.strip() in (">-", ">", "|", "|-"):
                key = m.group(1)
                entry[key] = ""
            else:
                key = None
                entry[m.group(1)] = scalar(value)
                note = re.search(r"\s#\s*(.*)$", value)
                if note:
                    entry["#" + m.group(1)] = note.group(1).strip()
    return entries


def expand(entries, tests, problems, where):
    names = set()
    for e in entries.split():
        cls, _, method = e.partition("/")
        if cls not in tests or (method and method not in tests[cls]) or (not method and not tests[cls]):
            problems.append(f"{where}: {e} names no test in GatefoldUITests")
            continue
        names |= {f"{cls}/{method}"} if method else {f"{cls}/{t}" for t in tests[cls]}
    return names


def plan(text, tests, lists=None, placed=None):
    """(problems, {(tier, device, test): [shard, ...]}) for the shards' lists, app.yml's merged with the store's
    placements (`placed`, read_placed's; the store's when None; see shards). Given a list, `lists` also gets each
    shard's (job, device, entry, {tier: tests})."""
    problems, runs, seen, skips = [], {}, set(), []
    known = existing(read_placed() if placed is None else placed, tests, problems)
    for job, device, s in shards(text, known, problems):
        name = s.get("shard", "?")
        where = f"{job} shard {name}"
        if name in seen:
            problems.append(f"{where}: two shards have this name (their artifacts would collide)")
        seen.add(name)
        listed = expand(s.get("tests", ""), tests, problems, where + " tests")
        skipped = expand(s.get("skip", ""), tests, problems, where + " skip")
        for t in sorted(skipped - listed):
            problems.append(f"{where}: skips {t}, which it does not list")
        full = listed - skipped
        # The test step fails an entry that ran no test ("matched no test"), so one whose every test is skipped is red.
        for e in s.get("tests", "").split():
            names = expand(e, tests, [], "")
            if names and names <= skipped:
                problems.append(f"{where} tests: {e} runs nothing: the shard skips every test it names; drop it from "
                                "both lists")
        skips += [(where, device, t) for t in sorted(skipped & listed)]
        pr = s.get("pr_tests", "")
        if not s.get("tests", "").strip():
            problems.append(f"{where}: no tests listed (an empty list runs the whole suite)")
        if not pr:
            on_pr = full
        elif pr.strip() == "none":
            on_pr = set()
        else:
            on_pr = expand(pr, tests, problems, where + " pr_tests")
            if not s.get("pr_when", "").strip():
                problems.append(f"{where}: has pr_tests but no pr_when, so it never runs on a pull request")
        if lists is not None:
            lists.append((job, device, s, {"pr": on_pr, "main": full}))
        for tier, chosen in (("pr", on_pr), ("main", full)):
            for t in chosen:
                runs.setdefault((tier, device, t), []).append(name)
    # A catch-all's skip hands a test to another shard; it must run there, or it runs nowhere.
    for where, device, t in skips:
        if ("main", device, t) not in runs:
            problems.append(f"{where}: skips {t}, which no other shard runs on the {device} on main")
    for (tier, device, t), names in sorted(runs.items()):
        if len(names) > 1:
            # The store and app.yml's lists disagree when each puts the test in its own shard.
            also = (f" ({STORE_NAME}/{t} places it in {known[(tier, device, t)]}, and app.yml's lists put it in "
                    f"{', '.join(n for n in names if n != known[(tier, device, t)])}: keep one)"
                    if (tier, device, t) in known else "")
            problems.append(f"{tier}: {t} runs on the {device} in {len(names)} shards: {', '.join(names)}{also}")
    return problems, runs


def existing(placed, tests, problems=None):
    """`placed` less any test GatefoldUITests doesn't have, which `problems` (when given) gets once by name."""
    out, named = {}, set()
    for (tier, device, test), name in sorted(placed.items()):
        cls, _, method = test.partition("/")
        if cls in tests and method in tests[cls]:
            out[(tier, device, test)] = name
        elif problems is not None and test not in named:
            named.add(test)
            problems.append(f"{STORE_NAME}/{test} places {test} in {name}, but it names no test in GatefoldUITests: "
                            "delete its file, or rename it with its test")
    return out


def boot_of(shard_text):
    """The `boot` minutes ui-tests.yml gives the time-left action, or None."""
    m = re.search(r"^\s+boot:\s*\"?(\d+)\"?", shard_text, re.M)
    return int(m.group(1)) if m else None


def test_file(test, store=STORE):
    """The store's file for Class/test."""
    return os.path.join(store, *test.split("/", 1))


def store_files(store=STORE):
    """[(Class/test, path)] for each test's file: a file in a class's folder, dotfiles (.DS_Store) and the README aside."""
    out = []
    if os.path.isdir(store):
        for cls in sorted(os.listdir(store)):
            folder = os.path.join(store, cls)
            if cls.startswith(".") or not os.path.isdir(folder):
                continue
            for name in sorted(os.listdir(folder)):
                if not name.startswith(".") and os.path.isfile(os.path.join(folder, name)):
                    out.append((f"{cls}/{name}", os.path.join(folder, name)))
    return out


def case_problems(tests, where):
    """Tests whose names differ only by case: their files would be one file on a Mac's disk."""
    seen = {}
    for t in sorted(tests):
        seen.setdefault(t.lower(), []).append(t)
    return [f"{' and '.join(v)} differ only by case, so {where} one file on a Mac: rename one"
            for v in seen.values() if len(v) > 1]


EMPTY = "says nothing about its test"


def read_store(store=STORE):
    """({"device|Class/test": seconds}, {"tier|device|Class/test"}, problems) from every test's file in the store."""
    times, runs, problems = {}, set(), []
    if not os.path.isdir(store):
        return times, runs, [f"{STORE_NAME}/ is missing: run `{WRITE}`"]
    files = store_files(store)
    for test, path in files:
        with open(path, encoding="utf-8") as f:
            t, r, p, _ = read_test_text(test, f.read())
        if not t and not r and not p:
            p = [f"{STORE_NAME}/{test} {EMPTY}: delete it (`write` does)"]
        times.update(t)
        runs |= r
        problems += p
    problems += case_problems([t for t, _ in files], f"their {STORE_NAME}/ files are")
    return times, runs, problems


def read_test_text(test, text):
    """({"device|test": seconds}, {"tier|device|test"}, problems, {(tier, device, test): shard}) from one test's file:
    `tier|device|shard` (or, from before the shard was recorded, `tier|device`) for each place CI runs it,
    `device<TAB>seconds` (then notes) for its slowest pass there; blank lines and # lines ignored."""
    times, runs, problems, placed = {}, set(), [], {}
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        where = f"{STORE_NAME}/{test} line {n}"
        if "\t" in line:
            cols = line.split("\t")
            device = cols[0].strip()
            if not device or "|" in device or not re.fullmatch(r"\d+", cols[1].strip()):
                problems.append(f"{where} should read `device<TAB>seconds`: {line.strip()}")
                continue
            if f"{device}|{test}" in times:
                problems.append(f"{where}: {device}'s slowest pass is listed twice")
            times[f"{device}|{test}"] = int(cols[1])
            continue
        parts = line.strip().split("|")
        if len(parts) not in (2, 3) or parts[0] not in TIERS or not all(parts) \
                or (len(parts) == 3 and not SHARD_NAME.fullmatch(parts[2])):
            problems.append(f"{where} should read `tier|device` (or `tier|device|shard`), a tier being "
                            f"{' or '.join(TIERS)}, or `device<TAB>seconds`: {line.strip()}")
            continue
        tier, device = parts[0], parts[1]
        if f"{tier}|{device}|{test}" in runs:
            problems.append(f"{where}: {tier}|{device} is listed twice")
        runs.add(f"{tier}|{device}|{test}")
        if len(parts) == 3:
            placed[(tier, device, test)] = parts[2]
    return times, runs, problems, placed


def read_placed(store=STORE):
    """{(tier, device, Class/test): shard} for each `tier|device|shard` line in the store: where each test's file places
    it. A two-field line, `tier|device`, places nothing: app.yml's lists say where that test runs."""
    placed = {}
    for test, path in store_files(store):
        with open(path, encoding="utf-8") as f:
            placed.update(read_test_text(test, f.read())[3])
    return placed


def read_overlay(root=ROOT):
    """({"device|Class/test": (seconds, the line after its tab)}, {"tier|device|Class/test"}, problems) from the overlay
    (LEGACY: the times list, then the expect list), or None once neither file is left."""
    paths = [os.path.join(root, name) for name in LEGACY]
    if not any(os.path.exists(p) for p in paths):
        return None
    times, runs, problems = {}, set(), []
    if os.path.exists(paths[0]):
        with open(paths[0], encoding="utf-8") as f:
            for n, line in enumerate(f.read().splitlines(), 1):
                if not line.strip() or line.lstrip().startswith("#"):
                    continue
                key, _, rest = line.partition("\t")
                key, m = key.strip(), re.match(r"\s*(\d+)", rest)
                if key.count("|") != 1 or not m:
                    problems.append(f"{LEGACY[0]} line {n} should read `device|Class/test<TAB>seconds`: {line.strip()}")
                    continue
                if key in times:
                    problems.append(f"{LEGACY[0]} line {n}: {key} is listed twice")
                times[key] = (int(m.group(1)), rest)
    if os.path.exists(paths[1]):
        with open(paths[1], encoding="utf-8") as f:
            for n, line in enumerate(f.read().splitlines(), 1):
                if not line.strip() or line.lstrip().startswith("#"):
                    continue
                parts = line.strip().split("|")
                if len(parts) != 3 or parts[0] not in TIERS or not all(parts):
                    problems.append(f"{LEGACY[1]} line {n} should read `tier|device|Class/test`: {line.strip()}")
                    continue
                runs.add(line.strip())
    return times, runs, problems


def overlay_names(over):
    """The tests the overlay names, in either list."""
    o_times, o_runs, _ = over
    return {k.split("|", 1)[1] for k in o_times} | {r.split("|", 2)[2] for r in o_runs}


def read_data(store=STORE, root=ROOT):
    """read_store's (times, runs, problems) with the overlay read in, while it exists (read_overlay). A test only the
    overlay has (a pull request made before the store added it) comes from there. For a test both have, each slowest
    pass and the set of places must agree, or it's a problem that names both: the overlay's wins until it's fixed. A
    test only the store has, while the overlay names it nowhere, was removed or renamed by such a pull request: it's
    left out, and `write` removes its file once no shard runs it."""
    times, runs, problems = read_store(store)
    over = read_overlay(root)
    if over is None:
        return times, runs, problems
    o_times, o_runs, bad = over
    problems += bad
    # A test whose file places it in a shard came in through the store, not before it: the overlay doesn't drop it.
    named = overlay_names(over) | {t for _, _, t in read_placed(store)}
    times = {k: v for k, v in times.items() if k.split("|", 1)[1] in named}
    runs = {r for r in runs if r.split("|", 2)[2] in named}
    for k, (seconds, _) in sorted(o_times.items()):
        if k in times and times[k] != seconds:
            problems.append(f"{k}: {LEGACY[0]} says {seconds} s and {STORE_NAME}/{k.split('|', 1)[1]} says {times[k]} s. "
                            f"While {LEGACY[0]} exists they must agree: run `{WRITE}`, which keeps the larger in both")
        times[k] = seconds
    mine, theirs = {}, {}
    for r in runs:
        mine.setdefault(r.split("|", 2)[2], set()).add(r.rsplit("|", 1)[0])
    for r in o_runs:
        theirs.setdefault(r.split("|", 2)[2], set()).add(r.rsplit("|", 1)[0])
    for t in sorted(set(mine) & set(theirs)):
        if mine[t] != theirs[t]:
            problems.append(f"{t}: {LEGACY[1]} runs it in {', '.join(sorted(theirs[t]))} and {STORE_NAME}/{t} in "
                            f"{', '.join(sorted(mine[t]))}. While {LEGACY[1]} exists they must agree: run `{WRITE}`")
    runs = {r for r in runs if r.split("|", 2)[2] not in theirs} | o_runs
    return times, runs, problems


def tenths_up(seconds):
    """Seconds as minutes, rounded up to a tenth."""
    return -(-seconds // 6) / 10


def minutes_for(seconds, boot):
    """(job limit, its formula) for tests whose slowest passes add up to `seconds`."""
    slowest = tenths_up(seconds)
    return boot + -(-int(round(2 * slowest * 10)) // 10) + LAUNCH + RESERVE, f"{boot} + 2 x {slowest:.1f} + {LAUNCH} + {RESERVE}"


# A test the times file doesn't have on this device (a new class, or one main runs only on the other device): the
# other device's time, else this.
UNKNOWN_SECONDS = 600


def seconds_of(device, test, times):
    """A test's slowest pass on `device`; else its slowest on the other device; else UNKNOWN_SECONDS. A test the store
    doesn't know yet (a new class, or one main runs only on the other device) never shortens its shard's limit."""
    if f"{device}|{test}" in times:
        return times[f"{device}|{test}"]
    return max((v for k, v in times.items() if k.split("|", 1)[1] == test), default=UNKNOWN_SECONDS)


def limits_of(lists, boot, times, tests=None, edited=None, caps=None):
    """{shard: (job limit, its formula, tier, seconds)}: `boot + 2 x <slowest> + LAUNCH + 12`, with <slowest> the sum of
    its tests' slowest passes in the store for the tier that runs longer, main on a tie (gatefold#198, gatefold#260).
    No more than that: a hang should fail as soon as a green run can't still be running. `edited` ({device: [class]},
    a pull request that runs the PR lists and edits those UI test classes) sizes that device's smoke shard for its PR
    list plus every test of each class, which it runs too. `caps` (`read_caps`) lowers a measured shard's limit to its
    cap (`capped`)."""
    out = {}
    for _job, device, s, tiers in lists:
        sums = {tier: sum(seconds_of(device, t, times) for t in chosen) for tier, chosen in tiers.items()}
        tier = max(sums, key=lambda k: (sums[k], k == "main"))
        need, want = minutes_for(sums[tier], boot)
        name = s.get("shard", "?")
        need, want = capped(need, want, (caps or {}).get(name), device, tiers[tier], times, boot)
        out[name] = (need, want, tier, sums[tier])
    for device, classes in (edited or {}).items():
        if not classes:
            continue
        chosen = smoke_tests(lists, tests, device, classes)
        seconds = sum(seconds_of(device, t, times) for t in chosen)
        need, want = minutes_for(seconds, boot)
        for _job, d, s, _tiers in lists:
            if d == device and s.get("pr_when") == "smoke":
                name = s.get("shard", "?")
                limit, why = capped(need, want, (caps or {}).get(name), device, chosen, times, boot)
                out[name] = (limit, f"{why}, with {' '.join(classes)}", "pr", seconds)
    return out


def capped(need, want, cap, device, chosen, times, boot):
    """(job limit, its formula): the formula's, or one with a lower tests' budget from the shard's cap. The formula
    gives its test step `2 x <slowest> + LAUNCH` (the time-left action's budget: the limit less `boot` and RESERVE); the
    cap gives it HEADROOM times the slowest green test step measured on main, plus 2 x the slowest pass of each test
    it runs now that that step didn't, so a shard that gains a test gains that test's allowance, and 2 x what each
    measured test's slowest pass has grown by since (the store's time beside it in the cap file). The step, not the
    job: setup keeps its whole `boot`, however quick the measured jobs' setups were. No cap below CAP_RUNS measured
    steps."""
    if not cap or cap["runs"] < CAP_RUNS:
        return need, want
    new = sorted(set(chosen) - set(cap["tests"]))
    grew = sorted(t for t in set(chosen) & set(cap["tests"]) if seconds_of(device, t, times) > cap["tests"][t])
    extra = sum(2 * seconds_of(device, t, times) for t in new) / 60
    more = sum(2 * (seconds_of(device, t, times) - cap["tests"][t]) for t in grew) / 60
    budget = -int(-(cap["max"] * HEADROOM + extra + more) // 1)
    if boot + budget + RESERVE >= need:
        return need, want
    added = f" + 2 x {extra / 2:.1f} for {len(new)} test{'s' * (len(new) != 1)} not measured" if new else ""
    added += f" + 2 x {more / 2:.1f} for {len(grew)} test{'s' * (len(grew) != 1)} grown since" if grew else ""
    return boot + budget + RESERVE, f"{boot} + {cap['max']} x {HEADROOM}{added} + {RESERVE}, capped below {need} ({want})"


def read_caps_text(text):
    """A cap file's text as {max, runs, tests: {Class/test: seconds}}, or a problem. Its first line that isn't a comment
    reads `max <minutes> runs <n> ...` (the rest says where it was measured), and each line after it names a test the
    measured step ran, a tab, and that test's slowest pass in seconds when the cap was written."""
    lines = [l.strip() for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")]
    m = re.match(r"^max ([0-9]+(?:\.[0-9]+)?) runs ([0-9]+)\b", lines[0]) if lines else None
    if not m:
        return None, "has no `max <minutes> runs <n>` line"
    tests = {}
    for line in lines[1:]:
        t = re.match(r"^(\w+/test\w*)\t([0-9]+)$", line)
        if not t:
            return None, f"reads `{line}`, not `Class/test<TAB><seconds>`"
        if t.group(1) in tests:
            return None, f"lists {t.group(1)} twice"
        tests[t.group(1)] = int(t.group(2))
    return {"max": float(m.group(1)), "runs": int(m.group(2)), "tests": tests}, None


def read_caps(caps=CAPS):
    """({shard: cap}, problems) from CAPS_NAME/<shard>; no folder, no caps."""
    out, problems = {}, []
    if not os.path.isdir(caps):
        return out, problems
    for name in sorted(os.listdir(caps)):
        if name.startswith(".") or name == "README.md":
            continue
        with open(os.path.join(caps, name), encoding="utf-8") as f:
            cap, why = read_caps_text(f.read())
        if why:
            problems.append(f"{CAPS_NAME}/{name} {why}")
        else:
            out[name] = cap
    return out, problems


def cap_problems(lists, caps):
    """A cap for a shard no list has: renamed or retired, its file should go too."""
    names = {s.get("shard", "?") for _, _, s, _ in lists}
    return [f"{CAPS_NAME}/{name} caps a shard app.yml doesn't have: move it with its shard, or delete it"
            for name in sorted(caps) if name not in names]


def smoke_tests(lists, tests, device, classes):
    """What `device`'s smoke shard runs on a pull request that edits `classes`: its PR list and each class's tests."""
    chosen = set()
    for _, d, s, tiers in lists:
        if d == device and s.get("pr_when") == "smoke":
            chosen |= tiers["pr"]
    for c in classes:
        chosen |= {f"{c}/{t}" for t in tests.get(c, [])}
    return chosen


def limit_problems(lists, boot, times, lines=None, caps=None):
    """A shard whose `timeout:` line differs from its derived limit, and a test the store has no slowest pass for or
    one no shard runs. Each shard's limit is derived from the store (limits_of; `changes` passes it on): two pull
    requests that each changed a shard's tests conflicted on its `timeout:` line (gatefold#660 and #667 after #639).
    The lines stay, part of the overlay, until `write --fold`, so a pull request made before the store that changes one
    still merges; while they do, each must read the derived limit and its formula. `lines`: {shard: its line's text
    after `timeout: `}, from shard_timeouts. `caps`: read_caps, as the jobs' limits use them."""
    if boot is None:
        return ["ui-tests.yml gives the time-left action no `boot`, so no shard's limit can be derived"]
    out, used = [], set()
    limits = limits_of(lists, boot, times, caps=caps)
    for job, device, s, tiers in lists:
        name = s.get("shard", "?")
        if "timeout" in s and name in limits:
            want = f"{limits[name][0]} # {limits[name][1]}"
            have = (lines or {}).get(name, s["timeout"])
            if have != want:
                out.append(f"{job} shard {name}: reads `timeout: {have}`, but its tests' slowest passes give "
                           f"`timeout: {want}`: write that, or `{WRITE} --fold` drops every such line (the job's "
                           f"limit is the derived one either way)")
        for chosen in tiers.values():
            used |= {f"{device}|{t}" for t in chosen}
    for k in sorted(used - set(times)):
        device, test = k.split("|", 1)
        out.append(f"{k} has no slowest pass, so its shard's limit counts it at {UNKNOWN_SECONDS} s or its other "
                   f"device's time: add the line `{device}<TAB><seconds>` to {STORE_NAME}/{test}, its slowest passing "
                   "time in CI (an estimate until CI has run it)")
    for k in sorted(set(times) - used):
        device, test = k.split("|", 1)
        out.append(f"{k} has a slowest pass in {STORE_NAME}/{test}, but no shard runs it on {device}: remove that line")
    return out


def shard_timeouts(text):
    """{shard: the text after `timeout: ` on its line} for each matrix entry of app.yml that has one."""
    out, shard = {}, None
    for line in text.splitlines():
        m = re.match(r"^\s+- shard:\s*(\S+)", line)
        if m:
            shard = m.group(1)
            continue
        m = re.match(r"^\s+timeout:\s*(\d+.*?)\s*$", line)
        if m and shard:
            out[shard] = m.group(1)
    return out


# What `changes` runs on every event, and what each shard job of app.yml passes ui-tests.yml as `timeout`: the limit it
# derived for that shard, a smoke shard's counting the UI test classes the pull request edits (`--edited`).
TIMEOUTS = "python3 -I scripts/ci-shards.py timeouts"
# The annotation `changes` records them in, which the stuck-run watchdog reads for each run (scripts/ci-stuck.py).
LIMITS_TITLE = "Shard limits"
DERIVED = "fromJSON(needs.changes.outputs.timeouts)[matrix.shard]"
# What `changes` runs on every event, and what each first-try shard job passes ui-tests.yml as each list: its shard's
# merged lists (merged_lists), else the matrix's own, which are the same unless the store adds to them. A retry job
# passes its plan's, which scripts/ci-retry.py reads through shards(), merged the same way.
LISTS = "python3 -I scripts/ci-shards.py lists"
MERGED = "fromJSON(needs.changes.outputs.lists || '{{}}')[matrix.shard].{key} || matrix.{key}"


def caller_problems(text):
    """`changes` derives the limits on every event and outputs them; each shard job passes its shard's."""
    found = jobs(text)
    changes = "\n".join(found.get("changes", [])) + "\n"
    out = []
    if not re.search(r"^      timeouts: \$\{\{ steps\.timeouts\.outputs\.timeouts \}\}\s*$", changes, re.M):
        out.append("changes must output the shards' limits: `timeouts: ${{ steps.timeouts.outputs.timeouts }}`")
    step = re.search(r"^      - id: timeouts\n((?:        .*\n)+)", changes, re.M)
    if not step or TIMEOUTS not in step.group(1):
        out.append(f"changes must derive the shards' limits in a step `timeouts` that runs `{TIMEOUTS}`")
    elif re.search(r"^        if:", step.group(1), re.M):
        out.append("changes' step `timeouts` must run on every event (no `if:`): every shard job needs its limit")
    elif f"::notice title={LIMITS_TITLE}::" not in step.group(1):
        out.append(f"changes' step `timeouts` must record the limits as the annotation `{LIMITS_TITLE}`: the stuck-run "
                   "watchdog reads each run's limits there (scripts/ci-stuck.py)")
    if not re.search(r"^      lists: \$\{\{ steps\.lists\.outputs\.lists \}\}\s*$", changes, re.M):
        out.append("changes must output the shards' merged lists: `lists: ${{ steps.lists.outputs.lists }}`")
    step = re.search(r"^      - id: lists\n((?:        .*\n)+)", changes, re.M)
    if not step or LISTS not in step.group(1):
        out.append(f"changes must merge the shards' lists with the store's in a step `lists` that runs `{LISTS}`")
    elif re.search(r"^        if:", step.group(1), re.M):
        out.append("changes' step `lists` must run on every event (no `if:`): every shard job runs its merged lists")
    for job, lines in found.items():
        body = "\n".join(lines)
        if "uses: ./.github/workflows/ui-tests.yml" not in body:
            continue
        if not re.search(r"^      matrix: \$\{\{ fromJSON\(needs\.retry-plan-", body, re.M):
            for key in LIST_KEYS:
                want = "${{ " + MERGED.format(key=key) + " }}"
                given = re.search(rf"^      {key}: (.*?)\s*$", body, re.M)
                if not given or given.group(1) != want:
                    out.append(f"{job} must pass `{key}: {want}` to ui-tests.yml, its shard's lists merged with the "
                               f"tests scripts/ci-shards/ places in it: it reads `{given.group(1) if given else '(none)'}`")
        given = re.search(r"^      timeout: (.*?)\s*$", body, re.M)
        given = given.group(1) if given else ""
        if given != "${{ " + DERIVED + " }}":
            out.append(f"{job} must pass `timeout: ${{{{ {DERIVED} }}}}` to ui-tests.yml, the limit `changes` derived "
                       f"and recorded for its shard: it reads `{given or '(none)'}`")
    return out


def timeouts(workflow=WORKFLOW, shard=SHARD, sources=SOURCES, store=STORE, edited=None):
    """{shard: (job limit, formula, tier, seconds)} for every shard of app.yml, from the store; `edited` as limits_of."""
    with open(workflow, encoding="utf-8") as f:
        text = f.read()
    with open(shard, encoding="utf-8") as f:
        boot = boot_of(f.read())
    if boot is None:
        raise SystemExit("ui-tests.yml gives the time-left action no `boot`, so no shard's limit can be derived")
    lists, tests = [], read_tests(sources)
    plan(text, tests, lists, read_placed(store))
    caps = read_caps(os.path.join(os.path.dirname(os.path.dirname(store)), CAPS_NAME))[0]
    return limits_of(lists, boot, read_data(store, os.path.dirname(os.path.dirname(store)))[0], tests, edited, caps)


def print_timeouts(args):
    """`timeouts [--edited DEVICE "CLASS ..."]...`: print {shard: minutes} as one line of JSON, and each shard's
    formula on stderr. `--edited` names the UI test classes a pull request edits that run in DEVICE's smoke shard."""
    edited = {}
    while args:
        if args[0] != "--edited" or len(args) < 3:
            raise SystemExit(f"timeouts: expected --edited DEVICE CLASSES, got {args}")
        edited[args[1]] = args[2].split()
        args = args[3:]
    got = timeouts(edited=edited)
    for name, (need, want, tier, seconds) in sorted(got.items()):
        print(f"{name}: {need} # {want} ({tier} list, {seconds} s)", file=sys.stderr)
    print(json.dumps({name: v[0] for name, v in sorted(got.items())}, separators=(",", ":")))
    return 0


def smoke_limit(text, tests, times, boot, device, classes):
    """The job limit for `device`'s smoke shard when it also runs `classes` (a pull request that edits them)."""
    lists = []
    plan(text, tests, lists)
    return minutes_for(sum(seconds_of(device, t, times) for t in smoke_tests(lists, tests, device, classes)), boot)


def check(args):
    with open(WORKFLOW, encoding="utf-8") as f:
        text = f.read()
    lists = []
    tests = read_tests(SOURCES)
    placed = read_placed()
    problems, runs = plan(text, tests, lists, placed)
    problems += placement_problems(text, placed)
    problems += async_problems(SOURCES)
    times, recorded, bad = read_data()
    problems += bad + case_problems({t for _, _, t in runs}, f"their {STORE_NAME}/ files would be")
    with open(UNRUN, encoding="utf-8") as f:
        unrun, bad = read_unrun_text(f.read())
    # A probe's dispatch (app.yml's input `only_tests`) runs only the tests it names: each must exist, and needs no
    # shard on main. Main and every other run pass no names and keep the whole rule.
    probe = only_tests_of(args)
    expand(" ".join(probe), tests, problems, "only_tests")
    problems += [f"{UNRUN_NAME} {p}" for p in bad] + unrun_problems(tests, runs, unrun, probe)
    caps, bad = read_caps()
    problems += bad + cap_problems(lists, caps)
    with open(SHARD, encoding="utf-8") as f:
        problems += limit_problems(lists, boot_of(f.read()), times, shard_timeouts(text), caps)
    problems += caller_problems(text)
    listed = []
    if "--list" in args:
        for (tier, device, t), names in sorted(runs.items()):
            print(f"{tier}|{device}|{t}\t{','.join(names)}")
    if "--expect" in args:
        listed += expect_problems(recorded, {f"{tier}|{device}|{t}" for tier, device, t in runs})
    for tier in TIERS:
        devices = sorted({d for (ti, d, _) in runs if ti == tier})
        print(f"{tier}: " + "; ".join(
            f"{d} {sum(1 for (ti, dd, _) in runs if ti == tier and dd == d)} tests" for d in devices))
    for p in problems:
        print(f"::error title=UI test shards (.github/workflows/app.yml)::{p}")
    for p in listed:
        print(f"::error title=UI test list ({STORE_NAME}/)::{p}")
    if not problems and not listed:
        print("Every listed test exists, each runs in exactly one shard per device and tier, and every UI test runs "
              f"on main or is in {UNRUN_NAME} with why.")
    return 1 if problems or listed else 0


def only_tests_of(args):
    """The names after `--only-tests` (one space-separated argument), or none."""
    if "--only-tests" not in args:
        return []
    i = args.index("--only-tests")
    return args[i + 1].split() if i + 1 < len(args) else []


def expect_problems(want, have):
    """What differs between the recorded set and the shards', each with the fix."""
    out = []
    also = f" and {LEGACY[1]}" if read_overlay() is not None else ""
    for line in sorted(have - want):
        out.append(f"UI test {line} runs in CI but isn't in {STORE_NAME}/{line.split('|', 2)[2]}{also}. If you added it, "
                   f"run `{WRITE}` and commit the files.")
    for line in sorted(want - have):
        out.append(f"UI test {line} is in {STORE_NAME}/{line.split('|', 2)[2]}, but no shard runs it: was it renamed, "
                   f"removed or dropped from a shard's list in app.yml? If that's intended, run `{WRITE}` and commit "
                   "the change.")
    return out


def write(store=STORE, workflow=WORKFLOW, sources=SOURCES, root=ROOT, fold=False):
    """Rewrite each test's `tier|device` lines in the store from the shards, keeping its other lines (its slowest
    passes and notes). The overlay's slowest passes move into the store (the larger, where both have one); a file left
    with no lines goes, and so does the file of a test the overlay names nowhere and no shard runs (a pull request made
    before the store removed or renamed it). Then the overlay is rewritten to agree (`write_overlay`), or, with
    `fold`, deleted, with each shard's `timeout:` line in app.yml."""
    with open(workflow, encoding="utf-8") as f:
        text = f.read()
    tests = read_tests(sources)
    # A placement of a test the sources no longer have is dropped (its file keeps its slowest passes, which check
    # then names); one in a shard app.yml doesn't have stops write, rather than lose the line. Where app.yml's lists
    # run a test on a device and tier, they say where (a pull request that moved it there, made before the store named
    # shards): its placement on that device and tier follows them. The store places only what those lists don't run,
    # so a placement on the other tier (the lists run the test on main only, the store on pull requests too) stays.
    placed, moved_to, inline = existing(read_placed(store), tests), {}, plan(text, tests, placed={})[1]
    for (tier, device, t), names in inline.items():
        moved_to.setdefault((tier, device, t), set()).update(names)
    for (tier, device, t), name in sorted(placed.items()):
        if (tier, device, t) in moved_to and name not in moved_to[(tier, device, t)]:
            print(f"{t} on the {device} ({tier}): app.yml's lists run it in "
                  f"{', '.join(sorted(moved_to[(tier, device, t)]))}, {STORE_NAME}/{t} said {name}; it follows app.yml")
            del placed[(tier, device, t)]
    problems, runs = plan(text, tests, placed=placed)
    problems += placement_problems(text, placed)
    if problems:
        # A broken entry drops its tests from the set, so writing now would quietly drop them from the store too.
        for p in problems:
            print(f"::error title=UI test shards (.github/workflows/app.yml)::{p}")
        print(f"Fix the shards first; {STORE_NAME}/ is unchanged.")
        return 1
    places = {}
    for (tier, device, t), names in runs.items():
        places.setdefault(t, set()).add(f"{tier}|{device}|{names[0]}")
    bad = [p for p in read_store(store)[2] if EMPTY not in p and "missing" not in p]
    if bad:
        # Lines check rejects would be dropped from their files, losing what they held.
        for p in bad:
            print(f"::error title=UI test list ({STORE_NAME}/)::{p}")
        print(f"Fix those lines first; {STORE_NAME}/ is unchanged.")
        return 1
    over = read_overlay(root)
    if over is not None and over[2]:
        for p in over[2]:
            print(f"::error title=UI test list ({LEGACY[0]} and {LEGACY[1]})::{p}")
        print(f"Fix those lines first; {STORE_NAME}/ is unchanged.")
        return 1
    named = overlay_names(over) if over is not None else None
    kept, legacy, named_shard, stale = {}, {}, {}, 0
    for test, path in store_files(store):
        if named is not None and test not in named and test not in places:
            os.remove(path)
            stale += 1
            if not os.listdir(os.path.dirname(path)):
                os.rmdir(os.path.dirname(path))
            continue
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
        kept[test] = [l for l in lines if "\t" in l or l.lstrip().startswith("#")]
        legacy[test] = {l.strip() for l in lines if l.strip().count("|") == 1 and "\t" not in l}
        named_shard[test] = {l.strip().rsplit("|", 1)[0] for l in lines if l.strip().count("|") == 2 and "\t" not in l}
    moved = 0
    old = os.path.join(root, LEGACY[0])
    if os.path.exists(old):
        with open(old, encoding="utf-8") as f:
            for line in f.read().splitlines():
                key, _, rest = line.partition("\t")
                key = key.strip()
                if line.lstrip().startswith("#") or not rest or "|" not in key or not re.match(r"\s*\d+", rest):
                    continue
                device, test = key.split("|", 1)
                new, seconds = f"{device}\t{rest}", int(re.match(r"\s*(\d+)", rest).group(1))
                have = kept.setdefault(test, [])
                at = next((i for i, l in enumerate(have) if "\t" in l and l.split("\t", 1)[0].strip() == device), None)
                if at is None:
                    have.append(new)
                    moved += 1
                    continue
                mine = int(re.match(r"\s*(\d+)", have[at].split("\t", 1)[1]).group(1))
                if seconds != mine:
                    # Two measurements of one slowest pass: the larger, so no shard's limit shrinks under a slow pass.
                    print(f"{test} on {device}: {LEGACY[0]} says {seconds} s, {STORE_NAME}/ says {mine} s; kept {max(seconds, mine)}")
                    if seconds > mine:
                        have[at] = new
                        moved += 1
    gone = 0
    for test in sorted(set(places) | set(kept)):
        path = test_file(test, store)
        lines = sorted(place_line(p, test, legacy, named_shard, inline) for p in places.get(test, ())) + kept.get(test, [])
        if not any(not l.lstrip().startswith("#") for l in lines):  # nothing but notes: check rejects it
            os.remove(path)
            gone += 1
            if not os.listdir(os.path.dirname(path)):
                os.rmdir(os.path.dirname(path))
            continue
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write("".join(l + "\n" for l in lines))
    print(f"wrote {len(places)} tests' files in {os.path.relpath(store, root)}/" + (f", removed {gone}" if gone else "")
          + (f", removed {stale} the overlay dropped" if stale else ""))
    if moved:
        print(f"moved {moved} slowest passes from {LEGACY[0]}")
    if over is None:
        return 0
    if not fold:
        write_overlay(store, root, {f"{tier}|{device}|{t}" for tier, device, t in runs})
        return 0
    for name in LEGACY:
        if os.path.exists(os.path.join(root, name)):
            os.remove(os.path.join(root, name))
            print(f"deleted {name}: the store holds its lines now")
    with open(workflow, encoding="utf-8") as f:
        text = f.read()
    folded, n = re.subn(r"^[ \t]+timeout:[ \t]*\d+[^\n]*\n", "", text, flags=re.M)
    if n:
        with open(workflow, "w", encoding="utf-8") as f:
            f.write(folded)
        print(f"dropped {n} shards' `timeout:` lines from {os.path.relpath(workflow, root)}: each limit is derived")
    return 0


def place_line(place, test, legacy, named_shard, inline):
    """The line `write` writes for `place` ("tier|device|shard"): `tier|device|shard` where the store places the test
    (it named a shard there, or app.yml's lists don't run it there), else `tier|device`, as before the store named
    shards. A line stays in the form it had, so write rewrites no file whose test hasn't moved and a pull request that
    edits such a file still merges; the later fold, which moves app.yml's lists into the store, names every shard."""
    tier, device, _ = place.split("|", 2)
    key = f"{tier}|{device}"
    if key in legacy.get(test, ()):
        return key
    if key in named_shard.get(test, ()) or (tier, device, test) not in inline:
        return place
    return key


def write_overlay(store, root, runs):
    """Rewrite the overlay to agree with the store: the expect list as the sorted `runs` under its header, the times
    list line by line, each kept as it is where the store has the same seconds, changed where they differ, dropped
    where the store has none, and new ones added at the end, so a pull request made before the store still merges.
    A list the overlay no longer has stays gone."""
    times = {}
    for test, path in store_files(store):
        with open(path, encoding="utf-8") as f:
            for line in f.read().splitlines():
                if "\t" in line and not line.lstrip().startswith("#"):
                    device, _, rest = line.partition("\t")
                    times[f"{device.strip()}|{test}"] = rest
    seconds = lambda rest: int(re.match(r"\s*(\d+)", rest).group(1))
    path = os.path.join(root, LEGACY[0])
    old = open(path, encoding="utf-8").read().splitlines() if os.path.exists(path) else None
    out, done = [], set()
    for line in old or []:
        key, _, rest = line.partition("\t")
        key = key.strip()
        if not line.strip() or line.lstrip().startswith("#") or key not in times or key in done:
            if not line.strip() or line.lstrip().startswith("#"):
                out.append(line)
            continue
        done.add(key)
        out.append(line if re.match(r"\s*\d+", rest) and seconds(rest) == seconds(times[key]) else f"{key}\t{times[key]}")
    out += [f"{k}\t{times[k]}" for k in sorted(set(times) - done)]
    if old is not None and out != old:
        with open(path, "w", encoding="utf-8") as f:
            f.write("".join(l + "\n" for l in out))
    path = os.path.join(root, LEGACY[1])
    if not os.path.exists(path):
        return
    old = open(path, encoding="utf-8").read().splitlines()
    header = []
    for line in old:
        if line.strip() and not line.lstrip().startswith("#"):
            break
        header.append(line)
    new = header + sorted(runs)
    if new != old:
        with open(path, "w", encoding="utf-8") as f:
            f.write("".join(l + "\n" for l in new))


def selftest():
    # Its plan() calls pass placed={}: the synthetic workflows below must not meet the real store's placements.
    tests = tests_in("""
final class AUITests: XCTestCase {
    func testOne() {}
    func testTwo() throws {}
    private func helper() {}
}
final class BUITests: XCTestCase {
    func testThree() { checkTurns() }
}
enum Density {
    static func testLooksLikeATest() {}
}
extension XCUIApplication {
    func testNotATestEither() {}
}
""", {})
    assert tests == {"AUITests": ["testOne", "testTwo"], "BUITests": ["testThree"]}, tests
    # gatefold#395: an async setUp, tearDown or test is named with its line; sync ones and async helpers are not.
    flagged = async_in("""final class CUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }
    override func tearDown() async throws {}
    override func setUpWithError() throws {}
    override func tearDown() {}
    func testOne() async throws {}
    func testTwo() throws {}
    private func helper() async {}
}""", "C.swift")
    assert [p.split(":")[1] for p in flagged] == ["2", "3", "6"], flagged
    assert all("exit 75" in p and "gatefold#395" in p for p in flagged), flagged

    def wf(entries, app=""):
        return f"""name: App
jobs:
  changes:
    runs-on: ubuntu-latest
  one:
    name: One (${{{{ matrix.shard }}}})
    strategy:
      matrix:
        include:
{entries}
    uses: ./.github/workflows/ui-tests.yml
    with:
      device: "iPad Pro 13-inch"
      shard: ${{{{ matrix.shard }}}}
{app}
  gate:
    runs-on: ubuntu-latest
"""

    ok = wf("""          # A comment between entries
          - shard: s1
            tests: >-
              AUITests/testOne
            timeout: 30 # with a comment
            skip: ""
            pr_tests: ""
            cold: false
          - shard: s2
            tests: >-
              AUITests
            skip: >-
              AUITests/testOne
            pr_tests: >-
              none
            timeout: 30
            cold: false
          - shard: s3
            tests: >-
              BUITests
            skip: ""
            pr_tests: ""
            timeout: 30
            cold: false""")
    failed = placement_selftest(wf, tests, ok)
    found = shards(ok)
    assert [(j, d, s["shard"]) for j, d, s in found] == [
        ("one", "iPad Pro 13-inch", "s1"), ("one", "iPad Pro 13-inch", "s2"), ("one", "iPad Pro 13-inch", "s3")], found
    assert found[0][2]["tests"] == "AUITests/testOne" and found[0][2]["timeout"] == "30", found[0]
    problems, runs = plan(ok, tests, placed={})
    assert problems == [], problems
    assert runs[("main", "iPad Pro 13-inch", "AUITests/testTwo")] == ["s2"]
    assert ("pr", "iPad Pro 13-inch", "AUITests/testTwo") not in runs  # pr_tests: none
    assert runs[("pr", "iPad Pro 13-inch", "BUITests/testThree")] == ["s3"]
    # The catch-all skips AUITests/testOne; with s1 gone it runs nowhere.
    orphan = plan(ok.replace("""          - shard: s1
            tests: >-
              AUITests/testOne
""", """          - shard: s1
            tests: >-
              BUITests/testThree
"""), tests, placed={})[0]
    assert any("skips AUITests/testOne, which no other shard runs" in p for p in orphan), orphan

    def problems_of(entries):
        return plan(wf(entries), tests, placed={})[0]

    base = "            timeout: 30\n            cold: {cold}"
    dup = problems_of("""          - shard: s1
            tests: >-
              AUITests
""" + base.format(cold="false") + """
          - shard: s2
            tests: >-
              AUITests/testTwo
""" + base.format(cold="false"))
    assert any("AUITests/testTwo runs on the iPad Pro 13-inch in 2 shards: s1, s2" in p for p in dup), dup
    missing = problems_of("""          - shard: s1
            tests: >-
              AUITests/testGone CUITests
""" + base.format(cold="false"))
    assert sum("names no test" in p for p in missing) == 2, missing
    outside = problems_of("""          - shard: s1
            tests: >-
              AUITests/testOne
            skip: >-
              AUITests/testTwo
""" + base.format(cold="false"))
    assert any("skips AUITests/testTwo, which it does not list" in p for p in outside), outside
    # An entry whose every test the shard skips runs nothing, and the test step fails "matched no test" (run
    # 44699693594: ipad-place-rest listed QuickLeaveUITests and skipped both its tests, which ipad-place-late runs).
    empty = problems_of("""          - shard: s1
            tests: >-
              AUITests BUITests
            skip: >-
              BUITests/testThree
""" + base.format(cold="false") + """
          - shard: s2
            tests: >-
              BUITests/testThree
""" + base.format(cold="false"))
    assert any("s1 tests: BUITests runs nothing" in p for p in empty), empty
    assert not any("AUITests runs nothing" in p for p in empty), empty
    one = problems_of("""          - shard: s1
            tests: >-
              AUITests/testOne AUITests/testTwo
            skip: >-
              AUITests/testTwo
""" + base.format(cold="false") + """
          - shard: s2
            tests: >-
              AUITests/testTwo
""" + base.format(cold="false"))
    assert any("s1 tests: AUITests/testTwo runs nothing" in p for p in one), one
    assert not any("testOne runs nothing" in p for p in one), one
    # An entry that names no test is reported once, as such, and not as running nothing.
    gone = problems_of("""          - shard: s1
            tests: >-
              AUITests/testGone
""" + base.format(cold="false"))
    assert sum("AUITests/testGone" in p for p in gone) == 1 and "names no test" in " ".join(gone), gone
    # A cold (rotation) shard follows the tiers like any other: main only with pr_tests: none.
    cold = plan(wf("""          - shard: s1
            tests: >-
              AUITests
            pr_tests: >-
              none
""" + base.format(cold="true") + """
          - shard: s2
            tests: ""
""" + base.format(cold="false")), tests, placed={})
    assert ("pr", "iPad Pro 13-inch", "AUITests/testOne") not in cold[1], cold[1]
    assert cold[1][("main", "iPad Pro 13-inch", "AUITests/testOne")] == ["s1"], cold[1]
    assert any("s2" in p and "no tests listed" in p for p in cold[0]), cold[0]
    same_name = problems_of("""          - shard: s1
            tests: AUITests
""" + base.format(cold="false") + """
          - shard: s1
            tests: BUITests
""" + base.format(cold="false"))
    assert any("two shards have this name" in p for p in same_name), same_name
    # A new test, and one that went: each message names the test and the command that fixes the file (#195 read a
    # missing line as a unit-test failure).
    new, gone = expect_problems({"main|d|A/t1", "main|d|A/gone"}, {"main|d|A/t1", "main|d|A/added"})
    assert "main|d|A/added runs in CI but isn't in scripts/ci-shards/A/added" in new and WRITE in new, new
    assert "main|d|A/gone is in scripts/ci-shards/A/gone, but no shard runs it" in gone and WRITE in gone, gone
    assert expect_problems({"x"}, {"x"}) == []
    # The limit: the boot's minutes, twice the slowest passes rounded up, the run's start and stop, and the reserve
    # (gatefold#198), the slowest summed from the times file over the tier that runs longer (gatefold#260).
    assert boot_of('      - uses: ./.github/actions/time-left\n        with:\n          boot: "30" # x\n') == 30
    assert boot_of("no boot here") is None
    ipad = "iPad Pro 13-inch|"
    times = {ipad + "AUITests/testOne": 120, ipad + "AUITests/testTwo": 228, ipad + "BUITests/testThree": 300}

    def derive(entry="            tests: AUITests\n", known=times, timeout=""):
        """(each shard's derived limit, limit_problems) for s1 with `entry`, beside s2 running BUITests."""
        lists = []
        text = wf(f"""          - shard: s1
{entry}{timeout}            cold: false
          - shard: s2
            tests: BUITests
            cold: false""")
        problems = plan(text, tests, lists, placed={})[0]
        assert problems == [], problems
        return limits_of(lists, 30, known), limit_problems(lists, 30, known, shard_timeouts(text))

    def need(slowest):
        return 30 + -(-int(round(2 * slowest * 10)) // 10) + LAUNCH + 12

    # 120 + 228 s is 5.8 min, twice that 11.6, rounded up to 12; s2's 300 s is 5.0.
    got, problems = derive()
    assert need(5.8) == 54 + LAUNCH and problems == [], problems
    assert got == {"s1": (need(5.8), f"30 + 2 x 5.8 + {LAUNCH} + 12", "main", 348),
                   "s2": (need(5.0), f"30 + 2 x 5.0 + {LAUNCH} + 12", "main", 300)}, got
    # A `timeout:` line, kept as part of the overlay until `write --fold`, must read the derived limit and its formula,
    # so a pull request made before the store that changes one still merges and still says what its shard needs.
    _, problems = derive(timeout=f"            timeout: {need(5.8)} # 30 + 2 x 5.8 + {LAUNCH} + 12\n")
    assert problems == [], problems
    for wrong in (f"{need(5.8) + 1} # 30 + 2 x 5.8 + {LAUNCH} + 12", f"{need(5.8)} # 30 + 2 x 5.7 + {LAUNCH} + 12",
                  f"{need(5.8)}"):
        _, problems = derive(timeout=f"            timeout: {wrong}\n")
        assert len(problems) == 1 and f"s1: reads `timeout: {wrong}`" in problems[0] and \
            f"`timeout: {need(5.8)} # 30 + 2 x 5.8 + {LAUNCH} + 12`" in problems[0] and "--fold" in problems[0], problems
    # A PR list that runs longer than the full list sizes the limit (gatefold#260: ipad-undo-edge's 4.8 min of main
    # tests, but 339 s of PR tests): here testTwo's 228 s, 3.8 min, against testOne's 2.0.
    heavy = ("            tests: AUITests/testOne\n            pr_tests: AUITests/testTwo\n            pr_when: g\n")
    assert derive(heavy)[0]["s1"] == (need(3.8), f"30 + 2 x 3.8 + {LAUNCH} + 12", "pr", 228)
    # A tie between the lists names the main list.
    tie = "            tests: AUITests/testOne\n            pr_tests: AUITests/testOne\n            pr_when: g\n"
    assert derive(tie)[0]["s1"][2:] == ("main", 120)
    # Rounding up to a tenth: 120 + 229 s is 5.817 min, so 5.9.
    assert derive(known=dict(times, **{ipad + "AUITests/testTwo": 229}))[0]["s1"][0] == need(5.9)
    # A test the store doesn't know on this device counts its other device's time, else UNKNOWN_SECONDS, so a new
    # test never shortens its shard's limit; check still names the line to add, and a line no shard uses.
    lacking = {k: v for k, v in times.items() if not k.endswith("testTwo")}
    got, unknown = derive(known=lacking)
    assert got["s1"][3] == 120 + UNKNOWN_SECONDS, got
    assert derive(known=dict(lacking, **{"iPhone Duo|AUITests/testTwo": 90}))[0]["s1"][3] == 210
    assert any("AUITests/testTwo has no slowest pass" in p for p in unknown), unknown
    stale = derive(known=dict(times, **{ipad + "AUITests/testGone": 60}))[1]
    assert any("AUITests/testGone has a slowest pass in scripts/ci-shards/AUITests/testGone, but no shard runs it"
               in p for p in stale), stale
    got = read_test_text("A/t", "main|iPad\npr|iPad\niPad\t60\t# note\n# c\n\nbad line\n")
    assert got[:2] == ({"iPad|A/t": 60}, {"main|iPad|A/t", "pr|iPad|A/t"}), got
    assert len(got[2]) == 1 and got[2][0].startswith("scripts/ci-shards/A/t line 6 should read `tier|device`"), got
    # A skipped test is out of its shard's sum: the sums are over plan()'s lists, its `tests` less its `skip`.
    lists = []
    plan(wf("""          - shard: s1
            tests: AUITests
            skip: AUITests/testTwo
          - shard: s2
            tests: AUITests/testTwo BUITests"""), tests, lists, placed={})
    assert lists[0][3]["main"] == {"AUITests/testOne"}, lists
    # The callers: each shard job passes the limit `changes` derived (a smoke shard may put its own first), and
    # `changes` derives them on every event.
    merged = "".join(f"      {k}: ${{{{ fromJSON(needs.changes.outputs.lists || '{{}}')[matrix.shard].{k} || matrix.{k} }}}}\n"
                     for k in ("tests", "skip", "pr_tests"))
    callers = wf("", app=merged + "      timeout: ${{ fromJSON(needs.changes.outputs.timeouts)[matrix.shard] }}\n").replace(
        "  changes:\n    runs-on: ubuntu-latest\n", "  changes:\n    runs-on: ubuntu-latest\n    outputs:\n"
        "      timeouts: ${{ steps.timeouts.outputs.timeouts }}\n      lists: ${{ steps.lists.outputs.lists }}\n"
        "    steps:\n      - id: timeouts\n"
        "        run: |\n          t=$(python3 -I scripts/ci-shards.py timeouts)\n"
        "          echo \"timeouts=$t\" >> \"$GITHUB_OUTPUT\"\n"
        "          echo \"::notice title=Shard limits::$t\"\n"
        "      - id: lists\n        run: |\n          l=$(python3 -I scripts/ci-shards.py lists)\n"
        "          echo \"lists=$l\" >> \"$GITHUB_OUTPUT\"\n")
    assert caller_problems(callers) == [], caller_problems(callers)
    # The smoke shard's limit with the classes a pull request edits is in the derived limits too (`--edited`), so
    # no caller picks its own: the watchdog reads the one limit each shard had, from the run's annotation.
    smoked = callers.replace("timeout: ${{ fromJSON", "timeout: ${{ x && fromJSON(y) || fromJSON")
    assert any("one must pass" in p for p in caller_problems(smoked)), caller_problems(smoked)
    unrecorded = callers.replace("          echo \"::notice title=Shard limits::$t\"\n", "")
    assert any(LIMITS_TITLE in p for p in caller_problems(unrecorded)), caller_problems(unrecorded)
    for name, bad, want in (
            ("a literal", callers.replace("${{ fromJSON(needs.changes.outputs.timeouts)[matrix.shard] }}", "60"),
             "one must pass"),
            ("the matrix's", callers.replace("fromJSON(needs.changes.outputs.timeouts)[matrix.shard]", "matrix.timeout"),
             "one must pass"),
            ("no output", callers.replace("      timeouts: ${{ steps.timeouts.outputs.timeouts }}\n", ""), "output"),
            ("no step", callers.replace("- id: timeouts", "- id: other"), "step `timeouts`"),
            ("only sometimes", callers.replace("      - id: timeouts\n", "      - id: timeouts\n        if: x\n"),
             "every event")):
        got = caller_problems(bad)
        assert any(want in p for p in got), (name, got)
    assert any("listed twice" in p for p in read_test_text("A/t", "d\t1\nd\t2\n")[2])
    assert any("listed twice" in p for p in read_test_text("A/t", "main|d\nmain|d\n")[2])
    assert any("should read" in p for p in read_test_text("A/t", "nightly|d\nd\tsoon\n")[2])
    store_selftest(wf, tests)
    # A pull request that edits UI test classes runs them in its device's smoke shard, so that shard's limit counts
    # their slowest passes too (gatefold#260); every other shard keeps its own.
    lists = []
    plan(wf("""          - shard: s1
            tests: AUITests/testOne
            pr_tests: BUITests/testThree
            pr_when: smoke
          - shard: s2
            tests: AUITests/testTwo BUITests/testThree"""), tests, lists, placed={})
    plain = limits_of(lists, 30, times)
    edited = limits_of(lists, 30, times, tests, {"iPad Pro 13-inch": ["AUITests"]})
    assert plain["s1"][0] == need(5.0) and edited["s1"][0] == need(10.8), (plain, edited)  # 300 + 120 + 228
    assert edited["s1"][1].endswith("with AUITests") and edited["s2"] == plain["s2"], edited
    assert limits_of(lists, 30, times, tests, {"iPhone Duo": ["AUITests"]}) == plain, "another device's edits"
    assert limits_of(lists, 30, times, tests, {"iPad Pro 13-inch": []}) == plain, "no edited class"
    # The smoke shard with edited classes: its PR list plus every test of each class, a time from the other device
    # when this one has none, else UNKNOWN_SECONDS.
    smokewf = wf(f"""          - shard: s1
            tests: AUITests/testOne
            pr_tests: BUITests/testThree
            pr_when: smoke
            timeout: 1
            cold: false""")
    duo = dict(times, **{"iPhone Duo|AUITests/testTwo": 60})
    assert smoke_limit(smokewf, tests, times, 30, "iPad Pro 13-inch", [])[0] == need(5.0)
    assert smoke_limit(smokewf, tests, times, 30, "iPad Pro 13-inch", ["AUITests"])[0] == need(10.8)  # 300+120+228
    unseen = dict(tests, CUITests=["testNew"])
    assert smoke_limit(smokewf, unseen, duo, 30, "iPad Pro 13-inch", ["CUITests"])[0] == need(15.0)  # 300 + 600
    assert limit_problems([], None, {}) != []
    # Every UI test runs on main in a shard, or is in the unrun file with why (a class left out of every list, or dropped
    # from one when the lists move, would otherwise leave CI without a word).
    main_runs = {("main", "iPad Pro 13-inch", "AUITests/testOne"): ["s1"], ("pr", "iPad Pro 13-inch", "BUITests/testThree"): ["s3"],
                 ("main", "iPhone Duo", "AUITests/testTwo"): ["d1"]}
    gap = unrun_problems(tests, main_runs, {})
    assert len(gap) == 1 and "BUITests/testThree" in gap[0] and "no shard runs it on main" in gap[0], gap
    assert "scripts/ci-shards.unrun" in gap[0], gap
    assert unrun_problems(tests, main_runs, {"BUITests": "a demo"}) == []
    assert unrun_problems(tests, main_runs, {"BUITests/testThree": "a measurement"}) == []
    stale = unrun_problems(tests, main_runs, {"BUITests": "a demo", "AUITests/testOne": "old"})
    assert len(stale) == 1 and "AUITests/testOne" in stale[0] and "remove its line" in stale[0], stale
    gone = unrun_problems(tests, main_runs, {"BUITests": "a demo", "ZUITests": "gone"})
    assert len(gone) == 1 and "ZUITests" in gone[0] and "names no test" in gone[0], gone
    # A class whose tests all run in shards stays quiet; one left out of the lists, whole, is named once per test.
    assert len(unrun_problems(dict(tests, CUITests=["testA", "testB"]), main_runs, {"BUITests": "x"})) == 2
    # A probe's dispatch (only_tests) lets the tests it names, by class or by test, run on main in no shard; no others.
    assert unrun_problems(tests, main_runs, {}, ["BUITests"]) == []
    assert unrun_problems(tests, main_runs, {}, ["BUITests/testThree"]) == []
    assert unrun_problems(tests, main_runs, {}, ["AUITests"]) == gap
    assert only_tests_of(["--list", "--only-tests", "BUITests AUITests/testOne"]) == ["BUITests", "AUITests/testOne"]
    assert only_tests_of(["--expect"]) == [] and only_tests_of(["--only-tests"]) == []
    assert read_unrun_text("# c\n\nAUITests\ta demo\nBUITests/testThree\tmeasures\n") == (
        {"AUITests": "a demo", "BUITests/testThree": "measures"}, [])
    assert any("why" in p for p in read_unrun_text("AUITests\n")[1]), read_unrun_text("AUITests\n")
    assert any("twice" in p for p in read_unrun_text("A\tx\nA\ty\n")[1])
    # The sources are the whole target, subfolders too (project.yml's `sources: [GatefoldUITests]` takes them all).
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        os.makedirs(os.path.join(d, "Sub"))
        with open(os.path.join(d, "Sub", "Deep.swift"), "w", encoding="utf-8") as f:
            f.write("final class DeepUITests: XCTestCase {\n    func testDeep() {}\n}\n")
        assert read_tests(d) == {"DeepUITests": ["testDeep"]}, read_tests(d)
    if failed:
        print(f"ci-shards selftest: {failed} failed")
        return 1
    print("ci-shards selftest: ok")
    return 0


def placement_selftest(wf, tests, ok):
    """A test's file in the store may name its shard, `tier|device|shard`: the test joins that shard's lists, so a pull
    request adds a test to a shard with its own file and never edits app.yml. Each case runs on its own and a failure is
    counted, not raised. Returns the number that failed."""
    import contextlib
    import io
    import tempfile
    ipad, new = "iPad Pro 13-inch", "NUITests/testNew"
    more = dict(tests, NUITests=["testNew"])
    # p1 has a PR list and a group; ok's s1 runs its main list on a pull request; s2 runs nothing there.
    grouped = wf("""          - shard: p1
            tests: AUITests
            pr_tests: AUITests/testOne
            pr_when: smoke
          - shard: p2
            tests: BUITests""")
    failed = 0

    def case(what, run):
        nonlocal failed
        try:
            run()
        except Exception as err:  # noqa: BLE001 - every case is counted, whatever it raises
            failed += 1
            line = err.__traceback__.tb_next.tb_lineno if err.__traceback__.tb_next else "?"
            print(f"FAIL: {what} (line {line}): {type(err).__name__}: {err}")

    def entry(text, name, placed):
        return next(e for _, _, e in shards(text, placed) if e["shard"] == name)

    def store_only_main():
        placed = {("main", ipad, new): "s2"}
        problems, runs = plan(ok, more, placed=placed)
        assert problems == [], problems
        assert runs[("main", ipad, new)] == ["s2"], runs
        assert ("pr", ipad, new) not in runs, "s2 runs nothing on a pull request (pr_tests: none)"
        assert entry(ok, "s2", placed)["tests"].split() == ["AUITests", new], entry(ok, "s2", placed)
        assert entry(ok, "s2", placed)["pr_tests"] == "none", entry(ok, "s2", placed)
    case("a test the store alone places joins its shard's main list", store_only_main)

    def store_only_pr():
        placed = {("main", ipad, new): "p1", ("pr", ipad, new): "p1"}
        problems, runs = plan(grouped, more, placed=placed)
        assert problems == [], problems
        assert runs[("main", ipad, new)] == ["p1"] and runs[("pr", ipad, new)] == ["p1"], runs
        got = entry(grouped, "p1", placed)
        assert got["tests"] == f"AUITests {new}" and got["pr_tests"] == f"AUITests/testOne {new}", got
        # On main alone, it stays off the PR list.
        problems, runs = plan(grouped, more, placed={("main", ipad, new): "p1"})
        assert problems == [] and ("pr", ipad, new) not in runs, (problems, runs)
        # A shard whose PR list is its main list (s1, no pr_tests) runs it on both tiers from the one main line.
        problems, runs = plan(ok, more, placed={("main", ipad, new): "s1", ("pr", ipad, new): "s1"})
        assert problems == [] and runs[("pr", ipad, new)] == ["s1"], (problems, runs)
    case("a test the store places on pr joins its shard's PR list", store_only_pr)

    def disagree():
        problems = plan(ok, tests, placed={("main", ipad, "AUITests/testTwo"): "s1"})[0]
        hit = [p for p in problems if "AUITests/testTwo runs on the iPad Pro 13-inch in 2 shards" in p]
        assert len(hit) == 1 and f"{STORE_NAME}/AUITests/testTwo" in hit[0] and "s1" in hit[0], problems
    case("app.yml's lists and the store placing a test in two shards fails check", disagree)

    def agree():
        # The store naming the shard app.yml already runs a test in changes nothing: no problem, the same lists.
        placed = {("main", ipad, "AUITests/testOne"): "s1", ("pr", ipad, "AUITests/testOne"): "s1",
                  ("main", ipad, "AUITests/testTwo"): "s2", ("main", ipad, "BUITests/testThree"): "s3",
                  ("pr", ipad, "BUITests/testThree"): "s3"}
        assert plan(ok, tests, placed=placed) == plan(ok, tests, placed={})
        assert [e for _, _, e in shards(ok, placed)] == [e for _, _, e in shards(ok, {})]
        # A test only the store has is no mismatch: what the store records is what runs.
        problems, runs = plan(ok, more, placed={("main", ipad, new): "s2"})
        assert problems == [], problems
        recorded = {f"{t}|{d}|{x}" for t, d, x in runs}
        assert f"main|{ipad}|{new}" in recorded and expect_problems(recorded, recorded) == []
    case("the store agreeing with app.yml, or alone, is no mismatch", agree)

    def legacy():
        got = read_test_text("A/t", "main|iPad\npr|iPad|s1\niPad\t60\n")
        assert got[:3] == ({"iPad|A/t": 60}, {"main|iPad|A/t", "pr|iPad|A/t"}, []), got
        assert got[3] == {("pr", "iPad", "A/t"): "s1"}, got
        with tempfile.TemporaryDirectory() as store:
            os.makedirs(os.path.join(store, "AUITests"))
            with open(os.path.join(store, "AUITests", "testTwo"), "w") as f:
                f.write(f"main|{ipad}\n{ipad}\t228\n")
            assert read_placed(store) == {}, read_placed(store)
            assert plan(ok, tests, placed=read_placed(store)) == plan(ok, tests, placed={})
        assert any("should read" in p for p in read_test_text("A/t", "main|iPad|\n")[2])
        assert any("listed twice" in p for p in read_test_text("A/t", "main|iPad|s1\nmain|iPad|s2\n")[2])
    case("a two-field line (tier|device) still reads, and places nothing", legacy)

    def lists_json():
        got = merged_lists(ok, {("main", ipad, new): "s2"})
        assert got["s2"] == {"tests": f"AUITests {new}", "skip": "AUITests/testOne", "pr_tests": "none"}, got
        assert got["s1"] == {"tests": "AUITests/testOne", "skip": "", "pr_tests": ""}, got
        assert json.loads(json.dumps(got)) == got and set(got) == {"s1", "s2", "s3"}, got
    case("`lists` prints each shard's merged lists", lists_json)

    def wrong_place():
        bad = placement_problems(ok, {("main", ipad, new): "nowhere", ("main", "iPhone Duo", new): "s2"})
        assert any("nowhere" in p and f"{STORE_NAME}/{new}" in p for p in bad), bad
        assert any("iPhone Duo" in p and "s2" in p for p in bad), bad
        # A placement no shard takes runs nowhere: --expect names it too.
        problems, runs = plan(ok, more, placed={("main", ipad, new): "nowhere"})
        recorded = {f"{t}|{d}|{x}" for t, d, x in runs} | {f"main|{ipad}|{new}"}
        assert any(new in p and "no shard runs it" in p for p in expect_problems(recorded, {f"{t}|{d}|{x}" for t, d, x in runs}))
        assert placement_problems(ok, {("main", ipad, new): "s2"}) == []
    case("a placement in a shard app.yml doesn't have, or on another device, fails check", wrong_place)

    def cannot_place():
        skipped = plan(ok, tests, placed={("main", ipad, "AUITests/testOne"): "s2"})[0]
        assert any("s2" in p and "skip" in p and f"{STORE_NAME}/AUITests/testOne" in p for p in skipped), skipped
        alone = plan(ok, more, placed={("pr", ipad, new): "s1"})[0]
        assert any("s1" in p and f"{STORE_NAME}/{new}" in p and "main" in p for p in alone), alone
        gone = plan(ok, tests, placed={("main", ipad, "AUITests/testGone"): "s2"})[0]
        assert any(f"{STORE_NAME}/AUITests/testGone" in p and "names no test" in p for p in gone), gone
    case("a placement its shard can't take is named", cannot_place)

    def writes_shard():
        with tempfile.TemporaryDirectory() as root:
            sources, store = os.path.join(root, "GatefoldUITests"), os.path.join(root, "scripts", "ci-shards")
            os.makedirs(sources)
            os.makedirs(os.path.join(store, "NUITests"))
            with open(os.path.join(sources, "A.swift"), "w") as f:
                f.write("final class AUITests: XCTestCase {\n    func testOne() {}\n    func testTwo() {}\n}\n"
                        "final class BUITests: XCTestCase {\n    func testThree() {}\n}\n"
                        "final class NUITests: XCTestCase {\n    func testNew() {}\n}\n")
            with open(os.path.join(root, "app.yml"), "w") as f:
                f.write(ok)
            with open(os.path.join(store, "NUITests", "testNew"), "w") as f:
                f.write(f"main|{ipad}|s2\n{ipad}\t60\t# an estimate\n")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                assert write(store, os.path.join(root, "app.yml"), sources, root) == 0, out.getvalue()
            with open(os.path.join(store, "NUITests", "testNew")) as f:
                assert f.read() == f"main|{ipad}|s2\n{ipad}\t60\t# an estimate\n", "a store-only test's file, unchanged"
            # A test app.yml's lists run gets `tier|device`, as before: the lists say where it runs.
            with open(os.path.join(store, "AUITests", "testOne")) as f:
                assert f.read() == f"main|{ipad}\npr|{ipad}\n", "a test app.yml's lists run"
            with open(os.path.join(store, "AUITests", "testTwo")) as f:
                assert f.read() == f"main|{ipad}\n", "a catch-all's test"
            # A file from before the store named shards keeps its `tier|device` lines while its test stays put.
            with open(os.path.join(store, "BUITests", "testThree"), "w") as f:
                f.write(f"main|{ipad}\npr|{ipad}\n{ipad}\t300\n")
            before = {t: open(p).read() for t, p in store_files(store)}
            with contextlib.redirect_stdout(io.StringIO()):
                assert write(store, os.path.join(root, "app.yml"), sources, root) == 0
            assert {t: open(p).read() for t, p in store_files(store)} == before, "write twice writes the same"
            with open(os.path.join(store, "BUITests", "testThree")) as f:
                assert f.read() == f"main|{ipad}\npr|{ipad}\n{ipad}\t300\n", "a two-field file, as it was"
            # The store names testOne's shard too; then app.yml moves it: check fails (two shards), and write follows
            # app.yml, keeping the shard named.
            with open(os.path.join(store, "AUITests", "testOne"), "w") as f:
                f.write(f"main|{ipad}|s1\npr|{ipad}|s1\n")
            with open(os.path.join(root, "app.yml"), "w") as f:
                f.write(ok.replace("tests: >-\n              AUITests/testOne\n", "tests: >-\n              BUITests/testThree\n")
                        .replace("tests: >-\n              BUITests\n", "tests: >-\n              AUITests/testOne\n"))
            with open(os.path.join(root, "app.yml")) as f:
                moved = f.read()
            assert any("AUITests/testOne runs on the" in p for p in plan(moved, more, placed=read_placed(store))[0])
            with contextlib.redirect_stdout(io.StringIO()):
                assert write(store, os.path.join(root, "app.yml"), sources, root) == 0
            with open(os.path.join(store, "AUITests", "testOne")) as f:
                assert f.read() == f"main|{ipad}|s3\npr|{ipad}|s3\n", "the store follows the move"
            assert plan(moved, more, placed=read_placed(store))[0] == []
            # A placement in a shard app.yml doesn't have stops write, rather than lose the line.
            with open(os.path.join(store, "NUITests", "testNew"), "w") as f:
                f.write(f"main|{ipad}|nowhere\n{ipad}\t60\n")
            with contextlib.redirect_stdout(io.StringIO()):
                assert write(store, os.path.join(root, "app.yml"), sources, root) == 1
            with open(os.path.join(store, "NUITests", "testNew")) as f:
                assert "nowhere" in f.read()
    case("write keeps the store's shard field in step, and a store-only test's file as it is", writes_shard)

    # write follows app.yml only on the tier its lists run a test on: a placement on the other tier is the store's own.
    def keeps_other_tier(app, path, lines):
        with tempfile.TemporaryDirectory() as root:
            sources, store = os.path.join(root, "GatefoldUITests"), os.path.join(root, "scripts", "ci-shards")
            os.makedirs(sources)
            with open(os.path.join(sources, "A.swift"), "w") as f:
                f.write("final class AUITests: XCTestCase {\n    func testOne() {}\n    func testTwo() {}\n}\n"
                        "final class BUITests: XCTestCase {\n    func testThree() {}\n}\n")
            with open(os.path.join(root, "app.yml"), "w") as f:
                f.write(app)
            os.makedirs(os.path.dirname(os.path.join(store, path)))
            with open(os.path.join(store, path), "w") as f:
                f.write(lines)
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                assert write(store, os.path.join(root, "app.yml"), sources, root) == 0, out.getvalue()
            with open(os.path.join(store, path)) as f:
                kept = f.read()
            assert all(l in kept.splitlines() for l in lines.splitlines() if "|" in l.split("\t")[0] and l.count("|") == 2), \
                f"write dropped the store's placement on the other tier: {kept!r}; {out.getvalue()}"
            assert "follows app.yml" not in out.getvalue(), out.getvalue()
    # app.yml runs AUITests/testTwo on main only (s2, pr_tests none); the store also runs it on pull requests, in s3,
    # whose pull-request list is its own.
    pr_list = ok.replace("""              BUITests
            skip: ""
            pr_tests: ""
""", """              BUITests
            skip: ""
            pr_tests: >-
              BUITests/testThree
            pr_when: g
""")
    assert "pr_when: g" in pr_list
    case("write keeps a pull-request placement where app.yml runs the test on main only",
         lambda: keeps_other_tier(pr_list, "AUITests/testTwo", f"main|{ipad}\npr|{ipad}|s3\n"))
    # app.yml runs AUITests/testTwo on pull requests only (s3's pr_tests); the store runs it on main, in s1,
    # whose pull-request list is none.
    pr_only = ok.replace("""              BUITests
            skip: ""
            pr_tests: ""
""", """              BUITests
            skip: ""
            pr_tests: >-
              AUITests/testTwo
            pr_when: g
""").replace("""          - shard: s2
            tests: >-
              AUITests
            skip: >-
              AUITests/testOne
            pr_tests: >-
              none
            timeout: 30
            cold: false
""", "").replace("""            timeout: 30 # with a comment
            skip: ""
            pr_tests: ""
""", """            timeout: 30 # with a comment
            skip: ""
            pr_tests: >-
              none
""")
    assert "shard: s2" not in pr_only and "pr_when: g" in pr_only and pr_only.count("none") == 1
    case("write keeps a main placement where app.yml runs the test on pull requests only",
         lambda: keeps_other_tier(pr_only, "AUITests/testTwo", f"pr|{ipad}\nmain|{ipad}|s1\n"))

    def callers():
        lists = "".join(f"      {k}: ${{{{ {MERGED.format(key=k)} }}}}\n" for k in ("tests", "skip", "pr_tests"))
        good = wf("", app=lists + "      timeout: ${{ fromJSON(needs.changes.outputs.timeouts)[matrix.shard] }}\n").replace(
            "  changes:\n    runs-on: ubuntu-latest\n", "  changes:\n    runs-on: ubuntu-latest\n    outputs:\n"
            "      timeouts: ${{ steps.timeouts.outputs.timeouts }}\n      lists: ${{ steps.lists.outputs.lists }}\n"
            "    steps:\n      - id: timeouts\n        run: |\n          t=$(python3 -I scripts/ci-shards.py timeouts)\n"
            "          echo \"timeouts=$t\" >> \"$GITHUB_OUTPUT\"\n          echo \"::notice title=Shard limits::$t\"\n"
            "      - id: lists\n        run: |\n          l=$(python3 -I scripts/ci-shards.py lists)\n"
            "          echo \"lists=$l\" >> \"$GITHUB_OUTPUT\"\n")
        assert MERGED.format(key="tests") == "fromJSON(needs.changes.outputs.lists || '{}')[matrix.shard].tests || matrix.tests"
        assert caller_problems(good) == [], caller_problems(good)
        for what, edit, want in (
                ("the inline list", ("tests: ${{ " + MERGED.format(key="tests") + " }}", "tests: ${{ matrix.tests }}"),
                 "one must pass `tests:"),
                ("no skip", ("      skip: ${{ " + MERGED.format(key="skip") + " }}\n", ""), "one must pass `skip:"),
                ("no output", ("      lists: ${{ steps.lists.outputs.lists }}\n", ""), "output"),
                ("no step", ("- id: lists", "- id: other"), "step `lists`"),
                ("only sometimes", ("      - id: lists\n", "      - id: lists\n        if: x\n"), "every event")):
            got = caller_problems(good.replace(*edit))
            assert any(want in p for p in got), (what, got)
    case("each shard job passes the merged lists `changes` printed", callers)

    def sized():
        lists = []
        problems = plan(ok, more, lists, placed={("main", ipad, new): "s3", ("pr", ipad, new): "s3"})[0]
        assert problems == [], problems
        times = {f"{ipad}|AUITests/testOne": 60, f"{ipad}|AUITests/testTwo": 60, f"{ipad}|BUITests/testThree": 300,
                 f"{ipad}|{new}": 120}
        assert limits_of(lists, 30, times)["s3"][3] == 420, limits_of(lists, 30, times)
    case("a shard's limit counts the tests the store places in it", sized)

    def capped_limits():
        lists = []
        plan(ok, more, lists, placed={("main", ipad, new): "s3", ("pr", ipad, new): "s3"})
        times = {f"{ipad}|AUITests/testOne": 60, f"{ipad}|AUITests/testTwo": 60, f"{ipad}|BUITests/testThree": 300,
                 f"{ipad}|{new}": 120}
        formula = limits_of(lists, 30, times)["s3"][0]
        ran = {"BUITests/testThree": 300}
        # Its slowest green test step ran 4 min with the shard's old tests: 6 min of tests' budget, not the formula's
        # 2 x 7.0 + 5; setup keeps its 30 and the logs their 12.
        cap = {"max": 4.0, "runs": CAP_RUNS, "tests": ran}
        whole = limits_of(lists, 30, times, caps={"s3": dict(cap, tests=dict(ran, **{new: 120}))})["s3"]
        assert whole[0] == 30 + 6 + RESERVE < formula, (whole, formula)
        assert whole[1].startswith(f"30 + 4.0 x 1.5 + {RESERVE}, capped below {formula}"), whole
        # The shard gains a test its measured step never ran: the limit grows by that test's allowance, 2 x 120 s.
        old = limits_of(lists, 30, times, caps={"s3": cap})["s3"]
        assert old[0] == whole[0] + 2 * 120 // 60 and "2 x 2.0 for 1 test not measured" in old[1], (old, whole)
        # A measured test's slowest pass grows by 60 s in the store: the budget grows by 2 x 60 s.
        grown = limits_of(lists, 30, times, caps={"s3": dict(cap, tests=dict(ran, **{new: 60}))})["s3"]
        assert grown[0] == whole[0] + 2 and "2 x 1.0 for 1 test grown since" in grown[1], (grown, whole)
        # Too few measured jobs, or a cap above the formula: the formula.
        few = limits_of(lists, 30, times, caps={"s3": dict(cap, runs=CAP_RUNS - 1)})["s3"]
        high = limits_of(lists, 30, times, caps={"s3": dict(cap, max=1000.0)})["s3"]
        assert few[0] == high[0] == formula, (few, high, formula)
        # A cap file: its `max` line, its tests; a file without the line, a line that isn't a test, a retired shard.
        got, why = read_caps_text("# where\nmax 20.5 runs 52 from run 1\nAUITests/testOne\t90\n")
        assert why is None and got == {"max": 20.5, "runs": 52, "tests": {"AUITests/testOne": 90}}, (got, why)
        assert "no `max" in read_caps_text("AUITests/testOne\t90\n")[1]
        assert "not `Class/test" in read_caps_text("max 1 runs 9\nAUITests\t90\n")[1]
        assert "not `Class/test" in read_caps_text("max 1 runs 9\nAUITests/testOne\n")[1]
        assert "twice" in read_caps_text("max 1 runs 9\nAUITests/testOne\t1\nAUITests/testOne\t2\n")[1]
        assert cap_problems(lists, {"s3": cap}) == [] and "gone" in cap_problems(lists, {"gone": cap})[0]
    case("a measured shard's limit is its slowest job with headroom, plus each new test's allowance", capped_limits)

    return failed


def store_selftest(wf, tests):
    """`write` builds the store from the shards and keeps each file's slowest passes; the overlay's lines move in and
    the overlay is rewritten to agree; check's reader reads back what `write` wrote; read_data folds the overlay in;
    `write --fold` retires it."""
    import contextlib
    import io
    import tempfile
    workflow = wf("""          - shard: s1
            tests: AUITests BUITests
            timeout: 30
            cold: false""")
    with tempfile.TemporaryDirectory() as root:
        sources, store = os.path.join(root, "GatefoldUITests"), os.path.join(root, "scripts", "ci-shards")
        os.makedirs(sources)
        os.makedirs(os.path.join(root, "scripts"))
        with open(os.path.join(sources, "A.swift"), "w") as f:
            f.write("final class AUITests: XCTestCase {\n    func testOne() {}\n    func testTwo() {}\n}\n"
                    "final class BUITests: XCTestCase {\n    func testThree() {}\n}\n")
        with open(os.path.join(root, "app.yml"), "w") as f:
            f.write(workflow)
        with open(os.path.join(root, LEGACY[0]), "w") as f:
            f.write("# header\niPad Pro 13-inch|AUITests/testOne\t60\t# p95\niPad Pro 13-inch|AUITests/testGone\t9\n")
        assert read_overlay(root) == ({"iPad Pro 13-inch|AUITests/testOne": (60, "60\t# p95"),
                                       "iPad Pro 13-inch|AUITests/testGone": (9, "9")}, set(), []), read_overlay(root)
        os.makedirs(os.path.join(store, "BUITests"))
        with open(os.path.join(store, "BUITests", "testThree"), "w") as f:
            f.write("main|stale\niPad Pro 13-inch\t30\t# kept\n")
        with open(os.path.join(store, "README.md"), "w") as f:
            f.write("ignored\n")
        with contextlib.redirect_stdout(io.StringIO()):
            assert write(store, os.path.join(root, "app.yml"), sources, root) == 0
        times, runs, problems = read_store(store)
        assert problems == [], problems
        assert runs == {f"{tier}|iPad Pro 13-inch|{t}" for tier in TIERS
                        for t in ("AUITests/testOne", "AUITests/testTwo", "BUITests/testThree")}, runs
        assert times == {"iPad Pro 13-inch|AUITests/testOne": 60, "iPad Pro 13-inch|BUITests/testThree": 30,
                         "iPad Pro 13-inch|AUITests/testGone": 9}, times
        with open(os.path.join(store, "AUITests", "testOne")) as f:
            assert f.read() == "main|iPad Pro 13-inch\npr|iPad Pro 13-inch\niPad Pro 13-inch\t60\t# p95\n"
        # A test no shard runs keeps only its slowest pass, which check then names; with that line gone, write removes
        # the file and its class's folder.
        with open(os.path.join(store, "AUITests", "testGone")) as f:
            assert f.read() == "iPad Pro 13-inch\t9\n"
        os.rename(os.path.join(root, LEGACY[0]), os.path.join(root, "old"))
        with open(os.path.join(store, "AUITests", "testGone"), "w") as f:
            f.write("")
        workflow = workflow.replace("AUITests BUITests", "BUITests")
        with open(os.path.join(root, "app.yml"), "w") as f:
            f.write(workflow)
        with contextlib.redirect_stdout(io.StringIO()):
            assert write(store, os.path.join(root, "app.yml"), sources, root) == 0
        assert not os.path.exists(os.path.join(store, "AUITests", "testGone"))
        # testTwo had only its run lines; testOne keeps its slowest pass, for check to name.
        assert os.listdir(os.path.join(store, "AUITests")) == ["testOne"], os.listdir(os.path.join(store, "AUITests"))
        assert read_store(store)[1] == {f"{tier}|iPad Pro 13-inch|BUITests/testThree" for tier in TIERS}
        with open(os.path.join(store, "BUITests", "testEmpty"), "w") as f:
            f.write("# only a note\n")
        assert any("testEmpty says nothing" in p for p in read_store(store)[2]), read_store(store)[2]
        # write removes a notes-only file, as check asks; a dotfile is no test.
        open(os.path.join(store, "BUITests", ".DS_Store"), "w").close()
        with contextlib.redirect_stdout(io.StringIO()):
            assert write(store, os.path.join(root, "app.yml"), sources, root) == 0
        assert not os.path.exists(os.path.join(store, "BUITests", "testEmpty")) and read_store(store)[2] == []
        # A leftover times list with a larger slowest pass wins over the store's; a smaller one doesn't; a leading
        # space before the device is dropped.
        with open(os.path.join(root, LEGACY[0]), "w") as f:
            f.write(" iPad Pro 13-inch|BUITests/testThree\t45\t# raised\niPad Pro 13-inch|AUITests/testOne\t10\n")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            assert write(store, os.path.join(root, "app.yml"), sources, root) == 0
        assert "kept 45" in out.getvalue() and "kept 60" in out.getvalue(), out.getvalue()
        with open(os.path.join(store, "BUITests", "testThree")) as f:
            assert f.read().endswith("iPad Pro 13-inch\t45\t# raised\n")
        assert read_store(store)[0]["iPad Pro 13-inch|AUITests/testOne"] == 60
        # ... and the overlay is rewritten to agree: a line with the store's seconds kept as it is, one without changed.
        with open(os.path.join(root, LEGACY[0])) as f:
            assert f.read() == (" iPad Pro 13-inch|BUITests/testThree\t45\t# raised\n"
                                "iPad Pro 13-inch|AUITests/testOne\t60\t# p95\n"), "mirrored"
        assert read_data(store, root)[2] == [], read_data(store, root)[2]
        os.rename(os.path.join(root, LEGACY[0]), os.path.join(root, "old2"))
        # write refuses while a line is one check rejects, rather than drop it.
        with open(os.path.join(store, "BUITests", "testThree"), "a") as f:
            f.write("nightly|iPad Pro 13-inch\n")
        with contextlib.redirect_stdout(io.StringIO()):
            assert write(store, os.path.join(root, "app.yml"), sources, root) == 1
        with open(os.path.join(store, "BUITests", "testThree")) as f:
            assert "nightly|" in f.read()
    overlay_selftest(wf)


def overlay_selftest(wf):
    """While the overlay exists, a pull request made before the store adds its test's lines there and merges cleanly:
    read_data takes them in, a line that disagrees with the store is named, a test the overlay drops leaves CI, and
    `write --fold` moves what's left into the store and deletes the overlay and the `timeout:` lines."""
    import contextlib
    import io
    import tempfile
    ipad = "iPad Pro 13-inch"
    with tempfile.TemporaryDirectory() as root:
        sources, store = os.path.join(root, "GatefoldUITests"), os.path.join(root, "scripts", "ci-shards")
        app = os.path.join(root, "app.yml")
        os.makedirs(sources)
        os.makedirs(os.path.join(root, "scripts"))
        with open(os.path.join(sources, "A.swift"), "w") as f:
            f.write("final class AUITests: XCTestCase {\n    func testOne() {}\n    func testTwo() {}\n}\n")
        with open(app, "w") as f:
            f.write(wf("""          - shard: s1
            tests: AUITests
            timeout: 59 # 30 + 2 x 5.8 + 5 + 12
            cold: false"""))
        # The overlay as main had it when the store came in: every line, agreeing with the store.
        with open(os.path.join(root, LEGACY[1]), "w") as f:
            f.write("# header\n" + "".join(f"{tier}|{ipad}|AUITests/{t}\n" for tier in TIERS for t in ("testOne", "testTwo")))
        with open(os.path.join(root, LEGACY[0]), "w") as f:
            f.write(f"# header\n{ipad}|AUITests/testOne\t120\t# p95\n{ipad}|AUITests/testTwo\t228\n")
        with contextlib.redirect_stdout(io.StringIO()):
            assert write(store, app, sources, root) == 0
        before = {n: open(os.path.join(root, n)).read() for n in LEGACY}
        times, runs, problems = read_data(store, root)
        assert problems == [] and times == read_store(store)[0] and runs == read_store(store)[1], (times, runs, problems)
        # A pull request made before the store adds testNew to the overlay alone: it merges, and read_data has it.
        with open(os.path.join(sources, "A.swift"), "a") as f:
            f.write("final class NUITests: XCTestCase {\n    func testNew() {}\n}\n")
        with open(os.path.join(root, LEGACY[1]), "a") as f:
            f.write(f"main|{ipad}|NUITests/testNew\n")
        with open(os.path.join(root, LEGACY[0]), "a") as f:
            f.write(f"{ipad}|NUITests/testNew\t60\t# an estimate\n")
        times, runs, problems = read_data(store, root)
        assert problems == [] and times[f"{ipad}|NUITests/testNew"] == 60 and f"main|{ipad}|NUITests/testNew" in runs, \
            (times, runs, problems)
        assert f"{ipad}|NUITests/testNew" not in read_store(store)[0]
        # A slowest pass or a set of places that differs from the store's is named, with both; the overlay's counts.
        with open(os.path.join(root, LEGACY[0])) as f:
            text = f.read()
        with open(os.path.join(root, LEGACY[0]), "w") as f:
            f.write(text.replace("testTwo\t228", "testTwo\t300"))
        times, _, problems = read_data(store, root)
        assert len(problems) == 1 and "says 300 s" in problems[0] and "says 228 s" in problems[0], problems
        assert times[f"{ipad}|AUITests/testTwo"] == 300
        with open(os.path.join(root, LEGACY[0]), "w") as f:
            f.write(text)
        with open(os.path.join(root, LEGACY[1])) as f:
            expect = f.read()
        with open(os.path.join(root, LEGACY[1]), "w") as f:
            f.write(expect.replace(f"pr|{ipad}|AUITests/testOne\n", ""))
        problems = read_data(store, root)[2]
        assert len(problems) == 1 and "AUITests/testOne" in problems[0] and f"pr|{ipad}" in problems[0], problems
        # A test the overlay names nowhere (that pull request removed or renamed it) leaves CI: read_data leaves it
        # out, and once no shard runs it, `write` removes its file.
        with open(os.path.join(root, LEGACY[1]), "w") as f:
            f.write("".join(l for l in expect.splitlines(True) if "testTwo" not in l))
        with open(os.path.join(root, LEGACY[0]), "w") as f:
            f.write("".join(l for l in text.splitlines(True) if "testTwo" not in l))
        times, runs, problems = read_data(store, root)
        assert problems == [] and not any("testTwo" in k for k in list(times) + list(runs)), (times, runs, problems)
        with open(app) as f:
            workflow = f.read()
        with open(app, "w") as f:
            f.write(workflow.replace("tests: AUITests", "tests: AUITests/testOne NUITests"))
        with contextlib.redirect_stdout(io.StringIO()):
            assert write(store, app, sources, root) == 0
        assert not os.path.exists(os.path.join(store, "AUITests", "testTwo"))
        with open(os.path.join(store, "NUITests", "testNew")) as f:
            assert f.read() == f"main|{ipad}\npr|{ipad}\n{ipad}\t60\t# an estimate\n"
        # write rewrote the overlay to agree: testNew in both tiers, in order under the header; its times as they were.
        with open(os.path.join(root, LEGACY[1])) as f:
            assert f.read() == "# header\n" + "".join(sorted(f"{tier}|{ipad}|{t}\n" for tier in TIERS
                                                              for t in ("AUITests/testOne", "NUITests/testNew")))
        with open(os.path.join(root, LEGACY[0])) as f:
            assert f.read() == f"# header\n{ipad}|AUITests/testOne\t120\t# p95\n{ipad}|NUITests/testNew\t60\t# an estimate\n"
        assert read_data(store, root)[2] == [] and before[LEGACY[0]] != open(os.path.join(root, LEGACY[0])).read()
        # `write --fold`: the store keeps every line, the overlay goes, and so do the `timeout:` lines.
        kept = read_data(store, root)[:2]
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            assert write(store, app, sources, root, fold=True) == 0
        assert not any(os.path.exists(os.path.join(root, n)) for n in LEGACY) and read_overlay(root) is None
        assert read_store(store)[:2] == kept, (read_store(store)[:2], kept)
        with open(app) as f:
            assert "timeout:" not in f.read() and "dropped 1 shards'" in out.getvalue(), out.getvalue()
        # A line the overlay's reader rejects stops write, rather than be lost.
        with open(os.path.join(root, LEGACY[1]), "w") as f:
            f.write("nightly|x|AUITests/testOne\n")
        with contextlib.redirect_stdout(io.StringIO()):
            assert write(store, app, sources, root) == 1
    assert case_problems({"A/testOne", "A/testone"}, "x")
    assert not case_problems({"A/testOne", "B/testOne"}, "x")
    # A CI pull request's staged full suite (app.yml's job `canary`): the canary is each `pr_when: smoke` shard, and a
    # shard whose whole full list its pull-request list runs isn't run again in the full suite after a green canary.
    # A class in a list, a skip, or a test the PR list lacks keeps it in the full suite.
    synth = """jobs:
  a:
    name: A shard (${{ matrix.shard }})
    strategy:
      matrix:
        include:
          - shard: s1
            tests: >-
              X/t1
            skip: ""
            pr_tests: >-
              X/t1 Y/t2
            pr_when: smoke
            lane: 3
          - shard: s2
            tests: X
            pr_tests: X/t1
            pr_when: smoke
            lane: 4
          - shard: s3
            tests: X/t1
            skip: X/t2
            pr_tests: X/t1
            pr_when: smoke
            lane: 5
          - shard: s4
            tests: X/t1
            pr_tests: X/t1
            pr_when: taps
            lane: 6
          - shard: s5
            tests: X/t1 Z/t3
            pr_tests: X/t1
            pr_when: smoke
            lane: 7
    uses: ./.github/workflows/ui-tests.yml
    with:
      device: "D"
      sim: sim-d
"""
    matrix, canaried = canary(synth, {})
    assert [e["shard"] for e in matrix["include"]] == ["s1", "s2", "s3", "s5"], matrix
    assert matrix["include"][0] == {"shard": "s1", "device": "D", "sim": "sim-d", "lane": 3}, matrix
    assert canaried == ["s1"], canaried
    with open(WORKFLOW, encoding="utf-8") as f:
        matrix, canaried = canary(f.read())
    got = {e["shard"]: e for e in matrix["include"]}
    assert set(got) == {"ipad-reviewer-smoke", "duo-pagenumber"}, got
    assert (got["duo-pagenumber"]["device"], got["duo-pagenumber"]["sim"]) == ("iPhone Duo", "gatefold-duo"), got
    assert (got["ipad-reviewer-smoke"]["device"], got["ipad-reviewer-smoke"]["sim"]) == ("iPad Pro 13-inch", "gatefold-ipad"), got
    # ipad-reviewer-smoke's full list (the reviewer's last page, the window fit, no account) runs nowhere else.
    assert canaried == ["duo-pagenumber"], canaried


if __name__ == "__main__":
    args = sys.argv[1:]
    if args[:1] == ["--selftest"]:
        sys.exit(selftest())
    if args[:1] == ["check"]:
        sys.exit(check(args[1:]))
    if args[:1] == ["write"]:
        sys.exit(write(fold=args[1:] == ["--fold"]))
    if args[:1] == ["timeouts"]:
        sys.exit(print_timeouts(args[1:]))
    if args == ["lists"]:
        sys.exit(print_lists())
    if args == ["canary"]:
        sys.exit(print_canary())
    print(__doc__, file=sys.stderr)
    sys.exit(2)

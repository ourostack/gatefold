#!/usr/bin/env python3
"""Which jobs a verify run runs: the ones red-main says failed on main, and nothing else.

When main's App run goes red, red-main (ourostack/.github tools/red-main, auto-revert) dispatches App at the same commit
on `auto-revert/verify-<sha>` to tell a flake from a break. Gatefold's row in tools/red-main/auto-revert.json names App's
workflow by its file's stem, so the dispatch passes the failed jobs' names, one per line, in the input `verify_jobs`:

    "verifyInput": { "app": { "input": "verify_jobs", "unrun": "^Full suite passed on tree ", "same": "\\(([a-z0-9-]+)\\) / Tests$" } }

`unrun` is the proof job, which a verify run of some jobs never runs, so red-main never asks for it or judges by it;
`same` makes a shard's retry and its first try one job. Real unfold isn't named, so its verify run stays the full
workflow. Before this, every verify run was the full suite: on 2026-11-30 one failed shard's verify run (46358714309)
ran 59 macOS jobs, 934 runner-minutes, and held up to 35 of the enterprise's 50 macOS runners while main's own retry of
that shard waited 30 min for one.

    VERIFY_JOBS=<names> TIMEOUTS=<{"shard": limit, ...}> python3 -I scripts/ci-verify-jobs.py
    python3 -I scripts/ci-verify-jobs.py --selftest

It writes to $GITHUB_OUTPUT:
  - `subset`: true when this run runs only what follows; false for the full suite.
  - `only`: what this run runs beyond the jobs every run runs, space-separated (shards by name, `release`, `unit`).
  - `skip`: every other shard, space-separated with a space on each side. The shard jobs take it as `passed`
    (ui-tests.yml), so each of them reports "Not in this verify run" instead of running.
  - `release`, `unit`: true when this run runs the Release build or the unit tests.

A name it reads:
  - `<...> shard (<shard>) / Tests` or `Retry (<shard>) / Tests`: that shard, if it is one of TIMEOUTS' shards.
  - `Release build for devices`; `Unit tests (iPhone Duo)` or its `, once more`: that job.
  - The jobs every run runs anyway (What this change touches, Build for testing, CI scripts, offline, GatefoldCore tests)
    and the jobs that only judge others (the gates, the retry plans and verdicts, the proof): nothing more to run.
Anything else, a shard it doesn't know, or a list that names no job to run (only judges) runs the full suite, so a
name this script doesn't know can't turn a verify run green: it fails closed.
"""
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
ALWAYS = {"What this change touches", "Build for testing", "CI scripts, offline", "GatefoldCore tests"}
JUDGES = re.compile(
    r"^(?:(?:iPad|Duo) \(.+\)|Build and unit-test the app|Full suite passed on tree \S*"
    r"|Which [a-z-]+ shards to retry|Judge the [a-z-]+ shards after their retries)$")


def select(names, shards):
    """(only, skip, notice): `only` is the list this run runs, None for the full suite."""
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
        elif n in ALWAYS:
            runs = True
        elif not JUDGES.match(n):
            return None, [], f"The verify run was given a job it can't map ({n}): the full suite runs."
    if not runs:
        return None, [], "The verify run was given only jobs that judge others: the full suite runs."
    only = sorted(set(picked))
    skip = sorted(s for s in shards if s not in only)
    return only, skip, f"Verify run: only {' '.join(only) or 'the jobs every run runs'} (red-main's failed jobs); {len(skip)} shards don't run."


def write(only, skip):
    out = os.environ.get("GITHUB_OUTPUT")
    subset = only is not None
    lines = [f"subset={'true' if subset else 'false'}", f"only={' '.join(only or [])}", f"skip= {' '.join(skip)} " if skip else "skip=",
             f"release={'true' if not subset or 'release' in only else 'false'}",
             f"unit={'true' if not subset or 'unit' in only else 'false'}"]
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


def selftest():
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

    # A verify run is dispatched on main with the red commit in the input `sha` (ourostack/.github#540: a branch at an
    # older commit whose workflow files differ from main's is refused with 403), so every job App runs checks that
    # commit out: App's own, its shards' and Real unfold's places.
    def note(good, what):
        nonlocal ok
        print(f"{'ok' if good else 'FAIL'}: {what}")
        ok &= bool(good)

    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".github", "workflows")
    for name in ("app.yml", "ui-tests.yml", "real-unfold-place.yml"):
        with open(os.path.join(root, name)) as fh:
            text = fh.read()
        left = unpinned(text)
        note(not left, f"{name}: every checkout takes the verify run's commit ({len(left)} don't: {left[:3]})")
        note("\n      sha:" in text if name == "app.yml" else True, f"{name}: a manual run takes the commit to test as `sha`")
    note(unpinned("    steps:\n      - uses: actions/checkout@v4\n      - run: x\n") == [2], "a bare checkout is caught")
    note(unpinned("      - uses: actions/checkout@v4\n        with:\n          fetch-depth: 0\n") == [1], "one with other inputs too")
    note(unpinned(f"      - uses: actions/checkout@v4\n        with:\n          ref: {VERIFY_REF}\n") == [], "a pinned one passes")
    return ok


def main(argv):
    if argv[1:] == ["--selftest"]:
        return 0 if selftest() else 1
    try:
        shards = json.loads(os.environ.get("TIMEOUTS") or "{}")
    except ValueError:
        shards = {}
    names = os.environ.get("VERIFY_JOBS", "")
    if not shards and names.strip():
        print("::notice::The shard list couldn't be read: the full suite runs.")
        write(None, [])
        return 0
    only, skip, notice = select(names, shards)
    if notice:
        print(f"::notice::{notice}")
    write(only, skip)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

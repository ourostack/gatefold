#!/usr/bin/env python3
"""CI only: rerun an App run's failed jobs once when every failure was the runner, not the app (gatefold#135, #404).

    python3 -I scripts/ci-rerun-runner.py <run id>     # GH_TOKEN and GH_REPO set; called by rerun-runner.yml
    python3 -I scripts/ci-rerun-runner.py --selftest

Main's App runs at 3e20f75, 921576f and 15fe8ab lost 8 shards before any test began (the test runner could not
launch, or the simulator was gone), and more to hosts that lost contact with GitHub or jobs stopped from outside. Each
waited for a person to rerun it, and TestFlight publishes only from a green main. A fresh runner is what helps, so this
reruns the failed jobs, once (the run's first attempt only), when every failed or cancelled job either:

- says no app code ran (ui-tests.yml's "rerun it on a fresh runner" line, or ci-simulator.py's "No app code ran"),
- lost its runner ("The hosted runner lost communication with the server"),
- crashed in Apple's accessibility code, not the app (ci-crashes.sh's line; gatefold#695),
- had a SpringBoard that never went idle (ci-within.py's line; main's run 47641022752, ipad-taps-rest),
- lost XCUITest's accessibility connection ("Failed to get list of active applications: Accessibility error"; main's
  run 47667449232, duo-sheets),
- was cancelled (none of our workflows cancels a job of a run that goes on, so it was stopped from outside),
- failed only in its wait for `Build for testing`, when the build itself stopped on the runner (run 47726318492), or
- is a summary check that fails only because a shard did (ci-runner-faults.py's `summary`: its names and prefixes).

A run with a cancelled job ends "cancelled", not "failure" (main's App run 44021756211 at 4688f6d: five iPad shards
stopped from outside, and the rerun workflow skipped it twice), so both conclusions come here. A pull request's run
that a newer push has a run for is left alone, however it ended: its newer run is the one.

A run a person cancelled is left alone: GitHub notes "The run was canceled by @<login>." on a job that was running
then, and a rerun would take back the Macs they had just given back (dispatch run 46726004688, cancelled by hand at
19:24:58 on 2026-12-01 and rerun at 19:25:31). A cancel by a bot (`@<name>[bot]`, such as stuck-runs.yml's
watchdog stopping a job its lost runner left running) is still a stop from outside.

A main push run is also left alone when main's ref names a newer commit that has a push run of App: the run list can miss
newer runs for minutes, the ref can't (head_run).

A run whose `proof` job passed is left alone: its cancelled shards already ran again and passed in the same run
(app.yml's `retry` job, scripts/ci-retry.py), so only its conclusion, "cancelled", is stale.

A test that failed next to them leaves the run as it is, for a person. Adapted from ouro-ui-apple's
scripts/ci-rerun-broken-runner.py (#196, #202): annotations are read before logs, which GitHub stores late.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys

def _faults():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ci-runner-faults.py")
    spec = importlib.util.spec_from_file_location("ci_runner_faults", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# The marks of a runner fault: scripts/ci-runner-faults.py's MARKS, the one list.
FAULTS = _faults()
MARK = re.compile("|".join(p.pattern for _, p in FAULTS.MARKS))
# GitHub's note on a job running when a person cancelled the run; a bot's login ends in "[bot]".
BY_HAND = re.compile(r"The run was canceled by @(?![\w-]+\[bot\])([\w-]+)")


# The build every test job waits for (app.yml's `build`), and the step each waits in (.github/actions/await-build).
BUILD = "Build for testing"
WAIT_STEP = "Wait for this commit's build"


def decide(failed):
    """`failed`: [(job name, conclusion, evidence text[, the names of its failed steps])]. Returns (rerun?, reason).
    A job that failed only in its wait for the build is the build's, when the build stopped on the runner: run
    47726318492's build lost its runner, and the unit tests and two canary shards that waited on it until their wait's
    limit read as failures of their own, so nothing was rerun."""
    failed = [(f[0], f[1], f[2], f[3] if len(f) > 3 else None) for f in failed]
    hand = next((m for m in (BY_HAND.search(text) for _, _, text, _ in failed) if m), None)
    if hand:
        return False, f"@{hand.group(1)} cancelled it by hand"
    runner = [n for n, c, text, _ in failed if not FAULTS.summary(n) and (c == "cancelled" or MARK.search(text))]
    if BUILD in runner:
        runner += [n for n, c, _, steps in failed if n not in runner and not FAULTS.summary(n) and steps
                   and all(s.startswith(WAIT_STEP) for s in steps)]
    other = [n for n, c, _, _ in failed if not FAULTS.summary(n) and n not in runner]
    if not runner:
        return False, "no job failed on the runner"
    if other:
        return False, "other jobs failed too, so the run is left for a person: " + "; ".join(other)
    return True, "the runner stopped: " + "; ".join(runner)


def superseded(run, newest_id):
    """`run`: the App run ({id, conclusion, event, head_branch}); `newest_id`: the newest App run of its branch and
    event. True when there is nothing to rerun: a pull request's run, however it ended, once a newer push has a run
    (only its latest is ever rerun: a rerun of 46903976244 after 6c13adb8 replaced it cancelled #928's current run
    46995324466 on 2026-12-02, and tests an old commit either way), or a main push run, however it ended, once a newer main push run exists: that newer run covers this
    commit, so a rerun of this one would spend Macs on a verdict main already has coming. (Until 2026-12-01 such a rerun
    also waited in main's group and replaced the newer run; now a rerun waits in a group of its own run, app.yml.)"""
    newer = newest_id not in (None, run["id"])
    if run["event"] == "push" and run.get("head_branch") == "main":
        return newer
    return run["event"] == "pull_request" and newer


def head_run(run, head, at_head):
    """The push run of `run`'s workflow at its branch's head, when that head is another commit, or None. `head`: the sha
    the branch's ref names (None when it can't be read); `at_head`: the workflow's runs listed at that sha. The run list
    `superseded` reads can miss newer runs for minutes; the ref can't (2026-12-02 17:06:26Z: asked for main's newest App
    push run, the list answered 46915450757 itself, though 46930154067 had run since 17:02, and auto-revert re-ran
    46915450757 a second later). No push run there (a push App's paths-ignore skips) is None: no other verdict is coming."""
    if not head or head == run.get("head_sha"):
        return None
    return next((r for r in at_head if r.get("head_sha") == head and r.get("event") == "push" and r["id"] != run["id"]), None)


def gh(*args):
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def errors(log):
    """A job log's error lines only: the log also echoes each step's script, and ui-tests.yml's holds the mark's words."""
    return "\n".join(line for line in log.splitlines() if "##[error]" in line)


def cancelled_by(repo, jobs):
    """GitHub's note of who cancelled the run, from the first cancelled job that has one ("" when none does). Only the
    jobs running at the cancel carry it, so each is read until one does."""
    for job in jobs:
        try:
            got = gh("api", f"{repo}/check-runs/{job['id']}/annotations", "--jq", ".[].message")
        except subprocess.CalledProcessError:
            continue
        if "The run was canceled by @" in got:
            return got
    return ""


def evidence(repo, job_id):
    text = []
    try:
        text.append(gh("api", f"{repo}/check-runs/{job_id}/annotations", "--jq", ".[].message"))
    except subprocess.CalledProcessError:
        pass
    if not (text and MARK.search(text[-1])):
        # Read with the escape-sequence flag the runners' gh needs for a log (ci-runner-faults.py job_log).
        read = FAULTS.job_log(job_id)
        if read.returncode == 0:
            text.append(errors(read.stdout))
    return "\n".join(text)


def job_lines(out):
    """One job per line. `--paginate` with a `--jq` array printed one array per page, so a run of more than 100
    jobs (main's full App run) failed to parse ("Extra data", run 44673477325) and nothing was rerun."""
    return [json.loads(line) for line in out.splitlines() if line.strip()]


def main(run_id):
    repo = "repos/{owner}/{repo}"
    run = json.loads(gh("api", f"{repo}/actions/runs/{run_id}",
                        "--jq", "{id, conclusion, event, head_branch, head_sha, workflow_id}"))
    main_push = run["event"] == "push" and run["head_branch"] == "main"
    if main_push or run["event"] == "pull_request":
        newest = json.loads(gh("api", f"{repo}/actions/workflows/{run['workflow_id']}/runs", "-X", "GET",
                               "-f", f"branch={run['head_branch']}", "-f", f"event={run['event']}", "-f", "per_page=1",
                               "--jq", "[.workflow_runs[].id]"))
        if superseded(run, newest[0] if newest else None):
            print(f"Not rerunning: a newer push replaced it (run {newest[0]})")
            return
    if main_push:
        try:
            head = gh("api", f"{repo}/git/ref/heads/main", "--jq", ".object.sha").strip()
            at_head = json.loads(gh("api", f"{repo}/actions/workflows/{run['workflow_id']}/runs", "-X", "GET",
                                    "-f", f"head_sha={head}", "-f", "per_page=5",
                                    "--jq", "[.workflow_runs[]|{id, event, head_sha}]")) if head != run["head_sha"] else []
        except (subprocess.CalledProcessError, ValueError):
            head, at_head = None, []
        newer = head_run(run, head, at_head)
        if newer:
            print(f"Not rerunning: main is at {head[:9]} now, where run {newer['id']} decides")
            return
    jobs = job_lines(gh("api", "--paginate", f"{repo}/actions/runs/{run_id}/attempts/1/jobs",
                        "--jq", '.jobs[]|{id, name, conclusion, steps: [.steps[]|select(.conclusion == "failure")|.name]}|tojson'))
    if any(j["name"].startswith("Full suite passed on tree ") and j["conclusion"] == "success" for j in jobs):
        print("Not rerunning: the cancelled shards already passed on their retries in this run (scripts/ci-retry.py)")
        return
    failed = [(j["name"], j["conclusion"], evidence(repo, j["id"]) if j["conclusion"] == "failure" else "", j.get("steps"))
              for j in jobs if j["conclusion"] in ("failure", "cancelled", "timed_out")]
    who = cancelled_by(repo, [j for j in jobs if j["conclusion"] == "cancelled"])
    if who:
        failed.append(("(the run)", "cancelled", who))
    rerun, why = decide(failed)
    print(("Rerunning the failed jobs on fresh runners: " if rerun else "Not rerunning: ") + why)
    if rerun:
        gh("api", "-X", "POST", f"{repo}/actions/runs/{run_id}/rerun-failed-jobs")


def selftest():
    launch = ("##[error]No test started: the test runner could not be installed or launched. No app code ran; "
              "rerun it on a fresh runner (gatefold#135).")
    boot = "##[error]boot-sim.sh did not finish within 1200 s. No app code ran."
    lost = "The hosted runner lost communication with the server. Anything in your workflow that terminates..."
    test = "ReviewerChecksUITests.swift:355: error: -[GatefoldUITests.ReviewerChecksUITests testX] : XCTAssertTrue failed"
    disk = ("##[error]Gatefold-2026-11-16-084152.0003.ips: KERN_MEMORY_ERROR at 0x000000010085b6d0 in a mapped file: the "
            "runner could not read it back. The runner's disk failed; rerun it on a fresh runner (gatefold#135).")
    app = '##[error]The app crashed during the tests: Gatefold-2026-11-16-070650.ips "exception" : {"type":"EXC_BREAKPOINT"}'
    jumps = "iPad place shard (ipad-place-jumps) / Tests"
    portrait = "iPad place shard (ipad-place-portrait) / Tests"
    cases = [
        ([(jumps, "failure", launch), ("iPad (place)", "failure", "")], True),
        ([(jumps, "failure", boot), (portrait, "failure", lost), ("iPad (place)", "failure", "")], True),
        ([(jumps, "cancelled", ""), ("iPad (place)", "failure", "")], True),
        # Cancelled by hand (dispatch run 46726004688, 2026-12-01): GitHub notes who cancelled on a job that was running
        # then. Rerun at 19:25 as "stopped from outside", it took a Mac its owner had just given back.
        ([("What this change touches", "cancelled", "The run was canceled by @arimendelow."),
          ("Build for testing", "cancelled", ""), ("Unit tests (iPhone Duo)", "cancelled", ""),
          ("Build and unit-test the app", "failure", "")], False),
        # A bot's cancel (stuck-runs.yml's watchdog, its job's runner lost) is still a stop from outside.
        ([(jumps, "cancelled", "The run was canceled by @github-actions[bot]."), ("iPad (place)", "failure", "")], True),
        # SIGBUS reading a mapped file back (#429, #435): the runner's disk, rerun; any other crash is the app's.
        ([("iPad reviewer shard (ipad-reviewer-controls) / Tests", "failure", disk + "\n" + test)], True),
        ([(jumps, "failure", app)], False),
        # The iOS runtime's disk disappearing as the app crashed (gatefold#440): the runner's, rerun.
        ([("iPad taps shard (ipad-taps-rest) / Tests", "failure", "##[error]Gatefold-2026-11-16-132347.ips: the "
          "simulator's iOS runtime disk disappeared at 2026-11-16 13:23:53.304Z (com.apple.iPhoneOS.SimulatorRuntime-"
          "v24.1.434.0.a8xtfK). The simulator's runtime disk disappeared; rerun it on a fresh runner (gatefold#440).\n"
          "Test crashed with signal bus.")], True),
        # The simulator runtime's disk image gone mid-run (main at de443f4): the same runner fault as the SIGBUS above.
        ([(jumps, "failure", "Failed to prepare device 'gatefold-ipad' for impending launch. (Underlying Error: The iOS "
          "27.0 simulator runtime is not available. runtime path not found. Download the iOS 27.0 simulator runtime")], True),
        # Run 47726318492 (#1114): the build's runner stopped answering, GitHub cancelled the build 40 min in, and the
        # jobs that waited on it failed in their wait (its limit, or the build's limits, ci-await-build.py). The build
        # and its waiters are rerun once. "Full suite passed on tree <sha>" is a summary, as its prefix says.
        ([("Build for testing", "cancelled", ""),
          ("Unit tests (iPhone Duo)", "failure", "The action has timed out.",
           ["Wait for this commit's build (Build for testing runs while the simulator boots)"]),
          ("Canary shard (ipad-reviewer-smoke) / Tests", "failure", "The action has timed out.",
           ["Wait for this commit's build (Build for testing runs while the simulator boots)"]),
          ("Full suite passed on tree 7a570a0e28f17cbacc6f0aaca4604a05348336a3", "failure", ""),
          ("Build and unit-test the app", "failure", "")], True),
        # A wait that failed while the build failed on its own code is not the runner's: the build's red stands.
        ([("Build for testing", "failure", "error: cannot find 'x' in scope"),
          ("Unit tests (iPhone Duo)", "failure", "Build for testing ended failure, so there is nothing to test",
           ["Wait for this commit's build (Build for testing runs while the simulator boots)"])], False),
        # A job that failed in its wait and in another step too is its own failure.
        ([("Build for testing", "cancelled", ""),
          ("Unit tests (iPhone Duo)", "failure", test,
           ["Wait for this commit's build (Build for testing runs while the simulator boots)", "Run the unit tests"])], False),
        # A test that failed beside them is left for a person.
        ([(jumps, "failure", launch), (portrait, "failure", test), ("iPad (place)", "failure", "")], False),
        ([(portrait, "failure", test)], False),
        # A test runner that died mid-test (gatefold#424) is not marked: left for a person.
        ([("Duo shard (duo-turnback) / Tests", "failure", "Test crashed with signal term.")], False),
        ([("iPad (place)", "failure", "")], False),
        ([], False),
    ]
    bad = 0
    echoed = ('2026-11-16T07:00:00Z \x1b[36;1m  echo "::error title=The runner, not the app::No test started: $why. No app '
              'code ran; rerun it on a fresh runner (gatefold#135)."\x1b[0m\n2026-11-16T07:22:10Z ##[error]XCTAssertTrue failed')
    if MARK.search(errors(echoed)):
        bad += 1
        print("FAIL: the step's echoed script read as the mark")
    for failed, want in cases:
        got, why = decide(failed)
        if got != want:
            bad += 1
            print(f"FAIL: {[f[0] for f in failed]}: got {got} ({why}), want {want}")
    runs = [
        # Main's run 44021756211: shards cancelled from outside end the run "cancelled"; when it is still main's newest
        # push run, it is rerun.
        (({"id": 1, "conclusion": "cancelled", "event": "push", "head_branch": "main"}, 1), False),
        (({"id": 1, "conclusion": "failure", "event": "push", "head_branch": "main"}, 1), False),
        # A newer main push run covers this commit, so a rerun of this one is spent Macs (2026-11-27: the coordinator's
        # cancels of 13 stale App runs were each rerun once, and each replaced a newer run in main's group then).
        (({"id": 1, "conclusion": "cancelled", "event": "push", "head_branch": "main"}, 2), True),
        (({"id": 1, "conclusion": "failure", "event": "push", "head_branch": "main"}, 2), True),
        (({"id": 1, "conclusion": "cancelled", "event": "push", "head_branch": "main"}, None), False),
        # A pull request's run replaced by a newer push: that newer run is the one.
        (({"id": 1, "conclusion": "cancelled", "event": "pull_request"}, 2), True),
        (({"id": 2, "conclusion": "cancelled", "event": "pull_request"}, 2), False),
        # A pull request's run that failed, with a newer run: rerunning it tests an old commit, and before
        # 2026-12-02 it cancelled the newer run (46903976244's rerun cancelled #928's 46995324466). Only the latest is
        # ever rerun.
        (({"id": 1, "conclusion": "failure", "event": "pull_request"}, 2), True),
        (({"id": 2, "conclusion": "failure", "event": "pull_request"}, 2), False),
        (({"id": 1, "conclusion": "failure", "event": "pull_request"}, None), False),
    ]
    for (run, newest), want in runs:
        if superseded(run, newest) != want:
            bad += 1
            print(f"FAIL: superseded({run}, {newest}) is not {want}")
    cases += runs
    # The run list can miss newer runs for minutes; main's ref can't. 2026-12-02 17:06:26Z: asked for main's newest App push
    # run, the list answered 46915450757 itself, though 46930154067 had run since 17:02 and 46931249527 was made at 17:04.
    # When main's ref names another commit that has a push run of App, that run decides.
    ghost = {"id": 46915450757, "event": "push", "head_branch": "main", "head_sha": "9aeee88d5" + "0" * 31}
    newer = {"id": 46931249527, "event": "push", "head_branch": "main", "head_sha": "6ed5b8e31" + "0" * 31}
    dispatch = {"id": 46931645620, "event": "workflow_dispatch", "head_branch": "main", "head_sha": newer["head_sha"]}
    heads = [
        ((ghost, newer["head_sha"], [newer]), newer["id"]),
        ((ghost, newer["head_sha"], []), None),  # a push App's paths-ignore skipped: no other verdict is coming
        ((ghost, newer["head_sha"], [dispatch]), None),  # a verify run at main's head is no push run
        ((ghost, ghost["head_sha"], [ghost]), None),  # main still at its commit
        ((ghost, None, [newer]), None),  # the ref couldn't be read: the list alone decides
    ]
    for (r, head, at), want in heads:
        got = head_run(r, head, at)
        if (got or {}).get("id") != want:
            bad += 1
            print(f"FAIL: head_run(run {r['id']}, head {head and head[:9]}, {[x['id'] for x in at]}) is {got}, not {want}")
    cases += heads
    # Two pages, as `gh api --paginate --jq '...|tojson'` prints them (run 44673477325 had more than 100 jobs).
    pages = '{"id":1,"name":"a","conclusion":"success"}\n{"id":2,"name":"b","conclusion":"cancelled"}\n\n'
    if [j["id"] for j in job_lines(pages)] != [1, 2]:
        bad += 1
        print("FAIL: two pages of jobs did not read as two jobs")
    cases.append(pages)
    # Only the job running at the cancel carries the note (run 46726004688: "What this change touches" alone), so
    # every cancelled job is read until one does.
    global gh
    real, notes = gh, {1: "", 2: "The run was canceled by @arimendelow.\n"}
    gh = lambda *args: notes[int(args[1].split("/")[-2])]
    try:
        found = cancelled_by("repos/o/r", [{"id": 1}, {"id": 2}])
        none = cancelled_by("repos/o/r", [{"id": 1}])
    finally:
        gh = real
    if not BY_HAND.search(found) or none:
        bad += 1
        print(f"FAIL: cancelled_by read {found!r} and {none!r}")
    cases.append(notes)
    print(f"{len(cases) - bad} of {len(cases)} passed")
    return 1 if bad else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    elif len(sys.argv) == 2:
        main(sys.argv[1])
    else:
        sys.exit(__doc__)

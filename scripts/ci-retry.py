#!/usr/bin/env python3
"""CI only: retry a shard (or Real unfold place) that GitHub cancelled, or that a starved runner failed, in the same run
(gatefold#404, #363).

    python3 -I scripts/ci-retry.py plan      # GH_TOKEN, GH_REPO, RUN_ID set; writes matrix= and count= to $GITHUB_OUTPUT
                                             # GROUP=<job id> plans only that group's shards
    python3 -I scripts/ci-retry.py verdict   # writes <job id>=ok|bad for each UI shard job to $GITHUB_OUTPUT
    python3 -I scripts/ci-retry.py proof     # RESULTS = toJSON(needs) of App's proof job; fails unless each passed
    python3 -I scripts/ci-retry.py logs      # GH_TOKEN, GH_REPO, RUN_ID set; fails unless one of the run's job logs reads

GROUP=unfold judges Real unfold's places instead (App's job `unfold`, which calls real-unfold-place.yml once per place;
the one job is judged as a group).
    python3 -I scripts/ci-retry.py --selftest

How GitHub reruns a run, which this and scripts/ci-rerun-runner.py lean on: "Re-run failed jobs" (`gh run rerun
--failed`) runs again only the jobs that failed or were cancelled and the jobs downstream of them. Every other job,
including each one upstream of them, is copied from the attempt before, whether it passed or was skipped: its
`completed_at` stays the earlier attempt's, though GitHub gives it a new `started_at` (run 47009105860's attempt 2 copied
attempt 1's skipped job 143935994546, completed 01:08:56Z, while its rerun Mac jobs started at 01:38:11Z, 2026-12-03).
So a job upstream of a rerun job never runs in that rerun, and nothing in it can stop the rerun job before it starts.
"Re-run all jobs" runs every job again.

A hosted macOS runner whose simulator is booting is cancelled from outside about 1 shard in 12 ("The operation was
canceled", no test ran). A run with a cancelled job ends "cancelled" however the rest goes, and rerun-runner.yml can
only rerun it after the whole run has ended, so each cancel cost an hour. This runs only the cancelled shards again as
soon as its own group of shards has ended (`retry-plan-<group>`, `retry-<group>`; a group is one `uses:` job of
app.yml), still in the same run, on fresh runners (app.yml's `retry` job); `verdict` then
reports each shard job's group as ok when every shard passed, or was retried and passed on its retry.

A failed shard is retried too when a starved runner failed it: its job's annotations carry scripts/ci-failures.py's
warning (scripts/ci-runner-faults.py's STARVED_TITLE: every failure in its result bundle was #363's "Failed to
terminate" or an XCUITest query that timed out) and no error but those and the step's exit code (`starved` below).
Main's App run 46191591093 failed ipad-place-loading that way at load 354 to 406 with the app healthy throughout, and
nothing ran it again, so TestFlight waited hours. So is a failed shard whose simulator never booted, or whose test
runner never launched or never connected (`no_app_code`): its errors say "No app code ran" and are otherwise only
exit codes, a step out of time, or the result bundle's record of that runner fault. Main's run 46413958149 failed duo-reviewer-numbers that way (its cache-key step timed out, then
boot-sim.sh exited 97), nothing retried it, and main went red with no test run. So is a Real unfold place whose first
launch found the simulator shut down, before any unfold began (`shut_down`): main's run 46371783539 failed 0.12 that
way. One whose launch failed after app code ran (SpringBoard crashed after 5 of 6 unfolds) stays red. So is a place
whose app log stream died twice, or wouldn't restart (`log_lost`, scripts/unfold-stream.sh): main's run 46657121020
failed 0.83 "no unfold reached a spread" with the app at a spread, simctl's stream aborted. So is a place whose simulator fell over
under it after unfolds began (`host_crashed`): a launch found it shut down, SimLaunchHost had crashed, and its crash list
has no Gatefold or SpringBoard report; main's run 46847953337 failed 0.12 that way after 4 of 6 unfolds. So is one whose
app was found gone after an unfold with SimLaunchHost crashed (main's run 46964257648, 0.66), whether the step saw its
report or only the crash list after it did (main's run 47137841934, 0.47: the report landed 2 s after the look). So is a shard whose app log
stream gave nothing while its tests ran (`log_empty`, scripts/ci-app-log.sh --check): run 46871562341's ipad-place-rest
passed 9 tests with every log empty. So is a shard whose simulator lost its device (`sim_lost`, scripts/ci-app-log.sh
--check: simctl answered "Bad or unknown session" for it), whatever else failed beside it, since nothing the shard
reported can be trusted then: main's run 47094027092 failed ipad-place-scroll-stalled that way, two tests red on a
runner that crawled. So is a place whose DeviceHub lost a control the place had pressed before
(`hub_lost`): main's run 47040260751 failed 0.31 that way after 5 of 6 unfolds. So is a shard whose app Apple's
accessibility code crashed (`ax_crashed`, gatefold#695: scripts/ci-crashes.sh found AXBinaryMonitor's crash on its own
queue, with no app frame) when every other error is that crash's own trace, the lost app and XCTest's lost connection to
it, or an exit code: main's run 47398537204 failed ipad-reviewer-reopen that way 417 s into a test whose reopens had
all matched, and nothing retried it. An assertion beside it keeps it red. Any other failure, an assertion above
all, is not retried and keeps its gate red. A failed shard is retried once too when a "Launch bot.ouro.gatefold" made
no app process (`launch_hung`): ci-within.py stops it 90 s on with "The app never launched", where xcodebuild would
have waited for it until the step's limit, 37 and 47 min in App jobs 142073107496 and 141332681399 (the 7 days to
2026-12-01), or 6 min into a test step whose runner never started. Its other errors must be exit codes, the result
bundle's "Testing was canceled" or a line saying no app code ran. A launch that hangs again on its retry is bad: one
that repeats is the test's or the app's (probe run 46591457255's Duo dwt hung in each of its attempts). A failed
shard is retried once too when XCUITest lost its accessibility connection (`ax_lost`): "Failed to get list of active
applications: Accessibility error Unknown kAXError" is XCUITest's, not the app's, and main's App run 47667449232 failed
duo-sheets on it alone (job 146160977811). Its other errors must be exit codes or the result bundle's "Testing was
canceled": an assertion, a failed test case or a crash beside it keeps it red. A failed
shard is retried once too when its SpringBoard never went idle (`springboard_sick`): ci-within.py stops it at its third
of XCUITest's waits for SpringBoard to run out, with "SpringBoard never went idle", where main's App run 47641022752 lost
a minute on each of 119 waits in ipad-taps-rest until it was cancelled 3 h 7 min into its tests. Its other errors must be exit codes,
the result bundle's "Testing was canceled", or a starved runner's words (a query that timed out, #363's "Failed to
terminate"): an assertion beside it keeps it red. So is one whose test ran out of its time
allowance while SpringBoard missed any idle wait (`slow_springboard`, from ci-within.py's warning): each miss is a minute
lost on the runner. A test out of time with no miss stays red. A shard or
place whose runner was lost ("The hosted runner lost
communication with the server", with no other error but exit codes) is retried like a cancelled one, once: main's
Real unfold run 46419964540 failed 0.12 that way and nothing retried it. So is one whose runner couldn't reach GitHub
(`unreachable`: every error is an artifact action's "Unable to make request: ENOTFOUND" or another network code, and
no step of ours failed): main's run 46831022123 failed duo-pagenumber that way, both downloads of the build, no test run. A runner starved of memory can drop, so `plan`
prints how many jobs in the run lost their runner, retries and builds included. A cancelled or lost shard is not
retried either when its log already shows a test case that failed (`failed_test`):
main's run 46354781409 at 30d4fa79 failed RotationMidTransitionUITests.swift:462 in ipad-rotate-midturn, GitHub then
cancelled the job from outside, and it was retried as if no test had run, so its retry passing would have hidden the
assertion. A log GitHub won't give is retried, as before. A shard runs at most twice in a run: a retry is never
retried. rerun-runner.yml reruns a run's failed jobs once, on its first attempt, only when every failure was the
runner's (no app code ran, a lost runner, a cancel), so a starved shard whose retry failed too has had its 2 runs, and any shard has 3 at most. Nothing is retried in a run
someone cancelled (the jobs say `!cancelled()`), and a retry that is cancelled too is left to rerun-runner.yml.

The retry's inputs come from the workflow's own matrix (scripts/ci-shards.py reads App's), so a shard or place has one
definition.
"""
import contextlib
import importlib.util
import io
import json
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, "..", ".github", "workflows", "app.yml")
FIRST = re.compile(r"^(?P<prefix>.+) shard \((?P<shard>[^)]+)\) / (?P<inner>.+)$")
RETRY = re.compile(r"^Retry \((?P<shard>[^)]+)\) / (?P<inner>.+)$")
# App's job `unfold` (Real unfold) calls real-unfold-place.yml once per place: "Unfold at 0.12 / Place", retried as
# "Retry (0.12) / Place". Its one group is judged as a whole.
FIRST_PLACE = re.compile(r"^(?P<prefix>Unfold) at (?P<shard>[^/]+?) / (?P<inner>Place)$")
PASSED = {"success", "skipped"}
# App's job `canary` (a CI pull request's staged full suite) runs smoke shards under their own names before the groups:
# it is no group's, and a group's verdict reads only its own jobs. It isn't retried; the groups don't start without it.
CANARY = "Canary"


def _faults():
    spec = importlib.util.spec_from_file_location("ci_runner_faults", os.path.join(HERE, "ci-runner-faults.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


FAULTS = _faults()


def starved(annotations):
    """`annotations`: [{annotation_level, title, message}] of one failed job. True when ci-failures.py marked it as a
    starved runner's and every error it shows is a starved runner's or a step's exit code: a crash, a memory kill, an
    assertion or a job out of time keeps it failed."""
    marked = any(a.get("annotation_level") == "warning" and a.get("title") == FAULTS.STARVED_TITLE for a in annotations)
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return marked and all(FAULTS.EXIT_CODE.search(m) or FAULTS.fault(m, FAULTS.STARVED) for m in errors)


# Our own steps' words when a shard ran no app code (ci-simulator.py's "Simulator did not boot", ui-tests.yml's "No test
# started"), and GitHub's for a step that ran out of time, which is excused only beside them.
NO_APP_CODE = re.compile(r"No app code ran")
STEP_TIMED_OUT = re.compile(r"^The (action|step) '.+' has timed out after \d+ minutes?\.?$")


def no_app_code(annotations):
    """`annotations`: [{annotation_level, title, message}] of one failed job. True when one of its errors says no app
    code ran and every other is a step's exit code, a step that ran out of time, or the result bundle's own record of
    why the runner never got going (scripts/ci-failures.py prints it; NEVER_STARTED's words, excused only beside the
    mark, which ui-tests.yml writes only when no test started): the simulator never booted, or the test runner never
    launched or never connected, so no test ran. A test case that failed, an assertion, a crash or a job out of time
    keeps it failed."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return (any(NO_APP_CODE.search(m) for m in errors)
            and all(NO_APP_CODE.search(m) or FAULTS.EXIT_CODE.search(m) or STEP_TIMED_OUT.search(m)
                    or FAULTS.fault(m, FAULTS.NEVER_STARTED) for m in errors)
            and not any(FAULTS.TEST_FAILED.search(m) for m in errors))


# ci-within.py's line for a launch that made no app process (its LAUNCH_TITLE), and the result bundle's word for the
# test run it then stopped (scripts/ci-failures.py prints it under the test's name).
LAUNCH_HUNG_TITLE = "The app never launched"
NO_PROCESS = re.compile(r"made no app process in \d+ s|started no test runner or app process in \d+ s")
CANCELED = re.compile(r"^Testing was canceled$")


def launch_hung(annotations):
    """`annotations` of one failed job. True when ci-within.py stopped a "Launch bot.ouro.gatefold" that made no app
    process, or a test step that started no test runner, and every other error is a step's exit code, the result
    bundle's "Testing was canceled" or a line saying no app code ran: an assertion, a failed test case, a crash or a job
    out of time beside it keeps it failed. Its retry is a new job (app.yml's `retry-*`), so a fresh runner and a new
    simulator: never the one whose launch hung."""
    errors = [a for a in annotations if a.get("annotation_level") == "failure"]
    # ci-within.py's line leads with its title (an untitled `::error::`, the only kind ui-tests.yml's grep lets through);
    # a titled one is read too.
    hung = lambda a: ((a.get("title") == LAUNCH_HUNG_TITLE or a.get("message", "").startswith(LAUNCH_HUNG_TITLE + ": "))
                      and NO_PROCESS.search(a.get("message", "")))
    # Beside a step that never started its runner, ui-tests.yml's own "No test started ... No app code ran" may stand.
    beside = lambda m: FAULTS.EXIT_CODE.search(m) or CANCELED.search(m) or NO_APP_CODE.search(m)
    return any(hung(a) for a in errors) and all(hung(a) or beside(a.get("message", "")) for a in errors)


# ci-within.py's line for a shard whose SpringBoard never went idle (its SPRINGBOARD_TITLE).
SPRINGBOARD_TITLE = "SpringBoard never went idle"
SPRINGBOARD_LINE = re.compile(r"^SpringBoard never went idle: \d+ of XCUITest's \d+ waits for SpringBoard on this runner ran out")


def springboard_sick(annotations):
    """`annotations` of one failed job. True when ci-within.py stopped it because SpringBoard never went idle, and every
    other error is a step's exit code, the result bundle's "Testing was canceled", or a starved runner's words for a test
    (a slow SpringBoard slows XCUITest's queries too): an assertion, a failed test case, a crash or a job out of time
    beside it keeps it failed. Retried as a new job, on a fresh runner."""
    errors = [a for a in annotations if a.get("annotation_level") == "failure"]
    sick = lambda a: SPRINGBOARD_LINE.search(a.get("message", ""))
    beside = lambda m: FAULTS.EXIT_CODE.search(m) or CANCELED.search(m) or FAULTS.fault(m, FAULTS.STARVED)
    return any(sick(a) for a in errors) and all(sick(a) or beside(a.get("message", "")) for a in errors)


# XCTest's words for a test past its execution time allowance (ui-tests.yml turns the limits on), and ci-within.py's
# warning for a shard whose SpringBoard missed idle waits without reaching its stop (its MISSED_TITLE).
OUT_OF_TIME = re.compile(r"[Ee]xceeded (?:the |its )?execution time allowance")
MISSED_TITLE = "SpringBoard missed idle waits"
MISSED_LINE = re.compile(r"^SpringBoard missed ([1-9]\d*) of its \d+ idle waits in this shard")


def slow_springboard(annotations):
    """`annotations` of one failed job. True when a test ran out of its time allowance in a shard whose SpringBoard
    missed any idle wait (ci-within.py's warning), and every other error is a test out of time, a step's exit code or
    the result bundle's "Testing was canceled": each miss is a minute XCUITest spent waiting on SpringBoard, so the test
    ran out of time on the runner, not in the app. Retried once, as a new job on a fresh runner; a test out of time
    again there is red. With no miss, a test out of time is the test's or the app's, and stays red."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    missed = any(a.get("title") == MISSED_TITLE and MISSED_LINE.search(a.get("message", "")) for a in annotations
                 if a.get("annotation_level") == "warning")
    return (missed and any(OUT_OF_TIME.search(m) for m in errors)
            and all(OUT_OF_TIME.search(m) or FAULTS.EXIT_CODE.search(m) or CANCELED.search(m) for m in errors))


# XCUITest's words when it loses its accessibility connection to the simulator (ci-runner-faults.py's MARKS).
AX_LOST = re.compile(r"^Failed to get list of active applications: Accessibility error\b")


def ax_lost(annotations):
    """`annotations` of one failed shard. True when XCUITest lost its accessibility connection ("Failed to get list of
    active applications: Accessibility error ...") and every other error is a step's exit code or the result bundle's
    "Testing was canceled": an assertion, a failed test case or a crash beside it keeps it failed. Retried as a new job,
    on a fresh runner."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return (any(AX_LOST.search(m) for m in errors)
            and all(AX_LOST.search(m) or FAULTS.EXIT_CODE.search(m) or CANCELED.search(m) for m in errors))


# A Real unfold place whose first launch found the simulator shut down, before any unfold began: no app code ran, so it
# is retried once, as a shard that ran none is. Main's run 46371783539 at a06546c7 failed 0.12 that way (job
# 141701960614: 0 of 6 begun, no Gatefold crash report among the 7 system ones) and nothing retried it. Our own words,
# from scripts/unfold-verdicts.sh: the launch's error with the device's state and its cause, and the verdict's count of
# unfolds begun. SpringBoard crashing at a later launch, after app code ran (0.31 at 6954efb7, 5 of 6 begun), stays red.
SHUT_DOWN = re.compile(r"^the app's launch at [\d.]+ failed: device: Shutdown; [^;]+; the simulator had shut down$")
NONE_BEGUN = re.compile(r"^a launch failed, so the unfolds after it never ran \(0 of \d+ begun\)$")


def shut_down(annotations):
    """`annotations` of one failed place. True when its launch failed with the simulator shut down and nothing else named,
    no unfold had begun, and every other error is a step's exit code."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return (sum(bool(SHUT_DOWN.search(m)) for m in errors) == 1 and any(NONE_BEGUN.search(m) for m in errors)
            and all(SHUT_DOWN.search(m) or NONE_BEGUN.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors))


# A Real unfold place whose simulator fell over under it after unfolds began: a launch found it shut down, the
# simulator's own launch host (SimLaunchHost) had crashed, and neither Gatefold nor SpringBoard left a crash report. The
# host's fault, not the app's, so it is retried once. Main's run 46847953337 at 0c8349bf failed "Unfold at 0.12" (job
# 143377265258) that way: 4 of 6 begun, a 5-minute load of 244 and 103 MB free. A SpringBoard crash (0.31 at 6954efb7)
# or any Gatefold crash report keeps it red. The crash list is the place's own (real-unfold-place.yml's last step).
BEGUN_SOME = re.compile(r"^a launch failed, so the unfolds after it never ran \(([1-9]\d*) of \d+ begun\)$")
CRASH_COUNT = re.compile(r"^(?:\S+Z )?(\d+) crash reports since the job started$", re.M)
CRASH_REPORT = re.compile(r"^(?:\S+Z )?(\S+)\.(?:ips|crash|diag) \|", re.M)


# Or the step found the app gone after an unfold, with SimLaunchHost's report and neither Gatefold's nor SpringBoard's
# (scripts/unfold-verdicts.sh gone): main's run 46964257648 at d6ee738a, "Unfold at 0.66" (job 143775544471), whose
# screenshot then hung 61 min. The place's crash list is still read (host_crashed) before it is retried.
UNDER = re.compile(r"^the simulator's launch host \(SimLaunchHost\) crashed under the app after .+, so the unfolds after "
                   r"it never ran \([1-9]\d* of \d+ begun\)$")
# Or the app was found gone with no report yet: crash reports land seconds after the crash. Main's run 47137841934 at
# de61ec46, "Unfold at 0.47" (job 144404461385): `gone` looked at 16:30:44 and named the app; SimLaunchHost's report
# (SIGBUS, KERN_MEMORY_ERROR) is stamped 16:30:46, and the job's crash step listed it 31 s later. So the place's crash
# list, which that later step writes, decides (host_crashed), not what `gone` saw.
GONE = re.compile(r"^the app was gone after .+, so the unfolds after it never ran \([1-9]\d* of \d+ begun\)$")


def fell_over(annotations):
    """`annotations` of one failed place. True when its launch found the simulator shut down and nothing else named
    (shut_down's words, never SpringBoard's), some unfolds had begun, and every other error is a step's exit code; or
    when one error says SimLaunchHost crashed under the app after an unfold (UNDER), or that the app was gone after one
    (GONE: its crash list, read after, decides), and every other is an exit code."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    for said in (UNDER, GONE):
        if sum(bool(said.search(m)) for m in errors) == 1:
            return all(said.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors)
    return (sum(bool(SHUT_DOWN.search(m)) for m in errors) == 1 and any(BEGUN_SOME.search(m) for m in errors)
            and all(SHUT_DOWN.search(m) or BEGUN_SOME.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors))


def host_crashed(log):
    """True when a place's job log (None: unread) lists every crash report since the job started, one of them
    SimLaunchHost's and none Gatefold's or SpringBoard's. A list cut short, or no list, keeps it red."""
    count = CRASH_COUNT.search(log or "")
    names = [n.split("-")[0] for n in CRASH_REPORT.findall(log or "")]
    return (bool(count) and int(count.group(1)) == len(names) and any(n.startswith("SimLaunchHost") for n in names)
            and not any(n.startswith(("Gatefold", "SpringBoard")) for n in names))


# A Real unfold place whose app log stream died twice, or wouldn't restart (scripts/unfold-stream.sh): its unfolds
# can't be judged, so it is the runner's fault, retried once. Main's run 46657121020 at 141f5565 failed "Unfold at 0.83"
# (job 142687060666) "no unfold reached a spread (5 of 5 begun)" with the app at a spread: simctl's log stream aborted
# ("Invalid parameter not satisfying: devicePair"). Our own words, from scripts/unfold-verdicts.sh.
LOG_LOST = re.compile(r"^the app's log stream died .*, so the unfolds after it were never judged \(\d+ of \d+ begun\)$")


def log_lost(annotations):
    """`annotations` of one failed place. True when one error says its log stream died for good and every other is a
    step's exit code."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return (sum(bool(LOG_LOST.search(m)) for m in errors) == 1
            and all(LOG_LOST.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors))


# A Real unfold place whose DeviceHub lost a control this place had pressed before (scripts/unfold-verdicts.sh `press`
# keeps the controls each place pressed): DeviceHub's or the runner's doing, retried once. Main's run 47040260751 at
# d03d8590 failed "Unfold at 0.31" (job 144040931322): Open answered 0 four times, then at the early unfold DeviceHub had
# no "Open" control, 5 of 6 begun. A control never pressed before ("has no") stays red: our own tooling may be wrong.
HUB_LOST = re.compile(r'^press [\w ]+: DeviceHub lost its "[\w ]+" control, which this place had pressed before')


def hub_lost(annotations):
    """`annotations` of one failed place. True when its errors are the lost control's press and verdict, and every other
    is a step's exit code."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return (any(HUB_LOST.search(m) for m in errors)
            and all(HUB_LOST.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors))


# A shard whose app log stream gave nothing while its tests ran (scripts/ci-app-log.sh --check): the proof in its
# reader.log can't be read, so it is the runner's fault, retried once. Run 46871562341's ipad-place-rest (job
# 143426904527) passed 9 tests with every log empty, and nothing said so. Our own words, from scripts/ci-app-log.sh.
LOG_EMPTY = re.compile(r"^reader\.log is empty though \d+ tests? ran: the app's log stream \(scripts/ci-app-log\.sh\) gave nothing")


def log_empty(annotations):
    """`annotations` of one failed shard. True when one error says its reader.log was empty after its tests ran and
    every other is a step's exit code: a failed test or a crash beside it keeps it red."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return (sum(bool(LOG_EMPTY.search(m)) for m in errors) == 1
            and all(LOG_EMPTY.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors))


# GitHub's words for a runner that dropped mid-job: a runner starved of memory can drop this way, so the plan counts them.
LOST = re.compile(r"The hosted runner lost communication with the server")


SIM_LOST = re.compile(r'^the simulator lost its device at [0-9:]{8}: CoreSimulator answered "Bad or unknown session" for '
                      r'\S+ \(scripts/ci-app-log\.sh\), so nothing this shard reported can be trusted$')


def sim_lost(annotations):
    """`annotations` of one failed shard. True when one error says CoreSimulator lost its device (scripts/ci-app-log.sh
    --check). Its other errors may be anything, test failures included: once the device is lost, nothing the shard
    reported can be trusted."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return any(SIM_LOST.search(m) for m in errors)


# ci-crashes.sh's line for Apple's accessibility crash (ci-runner-faults.py's MARKS), and what XCTest says of the app it
# took down: the app crashed, and a query lost its connection to it.
AX_CRASHED = re.compile(r"Apple's accessibility code crashed, not the app")
APP_LOST = re.compile(r"^bot\.ouro\.gatefold crashed$|Lost connection to the application \(pid \d+\)")


def ax_crashed(annotations):
    """`annotations` of one failed shard. True when one error says Apple's accessibility code crashed the app
    (gatefold#695) and every other is the app's crash as XCTest saw it or a step's exit code: an assertion, a failed test
    case or a crash of the app's own keeps it failed."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return (any(AX_CRASHED.search(m) for m in errors)
            and all(AX_CRASHED.search(m) or APP_LOST.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors))


def test_failures(annotations):
    """`annotations` of one failed shard: its tests' own failures, each "<test>: <message>" (an annotation with a title,
    the test's name), without the step's exit codes or ci-app-log.sh's line about the lost device."""
    return [f"{a.get('title')}: {a.get('message', '')}" for a in annotations
            if a.get("annotation_level") == "failure" and a.get("title") and not SIM_LOST.search(a.get("message", ""))]


def under_lost_device(jobs, prefixes, group=None):
    """Lines naming each first-try test failure of a shard whose simulator lost its device (`sim_lost`), with its
    retry's outcome, for the run summary: a retry that passes doesn't erase them, so a real flake that shared a run
    with a lost device is still counted. With `group`, only that group's shards."""
    retried = {m["shard"]: j["conclusion"] for j in jobs for m in [RETRY.match(j["name"])] if m and m["inner"] == "Tests"}
    lines = []
    for j in jobs:
        m = FIRST.match(j["name"])
        if not (m and m["inner"] == "Tests" and j.get("sim_lost") is True):
            continue
        if group and m["prefix"] != prefixes.get(group):
            continue
        outcome = retried.get(m["shard"])
        said = ("its retry passed" if outcome == "success" else "not retried" if outcome is None
                else f"its retry: {outcome}")
        lines += [f"{m['shard']} (job {j.get('id')}), under a lost device ({said}): {f}" for f in j.get("test_failures") or []]
    return lines


def lost_runner(annotations):
    """`annotations` of one failed job. True when one of its errors says its runner was lost and every other is a step's
    exit code: an assertion, a failed test case or a crash beside it means a test failed first, and keeps it failed."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return any(LOST.search(m) for m in errors) and all(LOST.search(m) or FAULTS.EXIT_CODE.search(m) for m in errors)


def unreachable(annotations):
    """`annotations` of one failed job. True when every error is GitHub's artifact action failing to reach GitHub
    (scripts/ci-runner-faults.py's UNREACHABLE): no step of ours failed, so no test can have. A step's exit code beside
    it, an assertion or a failed test case keeps it failed."""
    errors = [a.get("message", "") for a in annotations if a.get("annotation_level") == "failure"]
    return bool(errors) and all(FAULTS.fault(m, FAULTS.UNREACHABLE) for m in errors)


def lost_jobs(jobs):
    """The names of a run's jobs whose runner was lost, first tries, retries and builds alike."""
    return [j["name"] for j in jobs if j.get("lost_runner") is True]


# xcodebuild's line for a test that failed, as each test's result prints in the shard's step (ui-tests.yml).
FAILED_TEST = re.compile(r"Test Case '-\[[^\]]+\]' failed \(")


def failed_test(log):
    """True when a cancelled shard's job log (None: unread) shows a test case that failed before the cancel. Such a shard
    keeps its gate red and isn't retried: its retry passing would hide a real failure (main's run 46354781409)."""
    return bool(log) and FAILED_TEST.search(log) is not None


def _shards():
    spec = importlib.util.spec_from_file_location("ci_shards", os.path.join(HERE, "ci-shards.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def app_shards(text, placed=None):
    """([{shard, device, sim, tests, skip, pr_tests, pr_when, cold, lane}], {job id: its name's prefix, "iPad place"}). A retry's limit is
    its shard's, which its caller reads from `changes` (scripts/ci-shards.py `timeouts`), as the first try's does. Its
    lists are its shard's merged ones, app.yml's with the tests scripts/ci-shards/ places in it (ci-shards.py `shards`;
    `placed` as there), the ones its first try ran (`changes`' `lists`)."""
    ci = _shards()
    entries, prefixes, merged = [], {}, {}
    for job, _device, e in ci.shards(text, placed):
        merged.setdefault(job, []).append(e)
    for job, lines in ci.jobs(text).items():
        body = "\n".join(lines)
        if "uses: ./.github/workflows/ui-tests.yml" not in body or job.startswith("retry") or job == "canary":
            continue
        name = re.search(r"^\s+name:\s*(.+?) shard \(\$\{\{ matrix\.shard \}\}\)\s*$", body, re.M)
        sim = re.search(r"^\s+sim:\s*(.+)$", body, re.M)
        device = re.search(r"^\s+device:\s*(.+)$", body, re.M)
        prefixes[job] = name.group(1)
        for e in merged.get(job, []):
            entries.append({
                "shard": e["shard"], "device": ci.scalar(device.group(1)), "sim": ci.scalar(sim.group(1)),
                "tests": e.get("tests", "").strip(), "skip": e.get("skip", "").strip(),
                "pr_tests": e.get("pr_tests", "").strip(), "pr_when": e.get("pr_when", "").strip(),
                "cold": e.get("cold") == "true", "lane": int(e["lane"]),
            })
    return entries, prefixes


def real_places(text):
    """([{place, early, timeout, lane, main_lane}], {"unfold": "Unfold"}) for Real unfold's `unfold` matrix."""
    block = "\n".join(_shards().jobs(text)["unfold"])
    block = block.split("\n    permissions:")[0]
    entries = []
    for part in re.split(r"^ {10}- ", block, flags=re.M)[1:]:
        e = dict(re.findall(r"^\s*(place|early|timeout|lane|main_lane):\s*\"?([^\"\n#]+?)\"?\s*(?:#.*)?$", part, re.M))
        entries.append({"place": e["place"], "early": e["early"], "timeout": int(e["timeout"]), "lane": int(e["lane"]),
                        "main_lane": int(e["main_lane"])})
    return entries, {"unfold": "Unfold"}


def classify(jobs, prefixes, group=None):
    """`jobs`: [{name, conclusion, starved?, no_app_code?, launch_hung?, springboard_sick?, slow_springboard?, ax_lost?, log_empty?, sim_lost?, ax_crashed?, shut_down?, log_lost?, hub_lost?, host_crashed?,
    lost_runner?, failed_test?}] of one run (`starved`, `no_app_code`, `launch_hung`, `log_empty`, `sim_lost`, `shut_down`, `log_lost`,
    `lost_runner`: a failed job's annotations pass that test; `failed_test`: a cancelled job's or a lost one's log passes
    `failed_test`, and such a shard counts as failed). Returns ({job id: "ok" | "bad"}, [shards to retry]): a cancelled
    shard or place, one whose runner was lost, a failed shard that is starved, ran no app code, whose launch hung, whose
    SpringBoard never went idle, one with a test out of time while SpringBoard missed idle waits, whose XCUITest lost its accessibility connection (`ax_lost`) or whose app log stream gave nothing while its tests ran, or a failed place whose
    simulator had shut down before any unfold, whose log stream died for good, whose DeviceHub lost a control it had
    pressed (`hub_lost`), or whose simulator's launch host
    crashed under it after unfolds began (`host_crashed`, from its annotations and its log); with
    `group` (a job id of `prefixes`), only that group's shards are listed to retry."""
    first, retried = {}, {}
    for j in jobs:
        m = FIRST.match(j["name"]) or FIRST_PLACE.match(j["name"])
        if m and m["prefix"] == CANARY:
            continue
        if m and m["inner"] in ("Tests", "Place"):
            cancelled = j["conclusion"] == "cancelled"
            lost = j["conclusion"] == "failure" and (j.get("lost_runner") is True or j.get("unreachable") is True)
            if (cancelled or lost) and j.get("failed_test") is True:
                first[m["shard"]] = (m["prefix"], "failure")
                continue
            again = cancelled or lost or (j["conclusion"] == "failure" and (j.get("starved") is True or j.get("no_app_code") is True
                                                                          or j.get("launch_hung") is True
                                                                          or j.get("springboard_sick") is True
                                                                          or j.get("slow_springboard") is True
                                                                          or j.get("ax_lost") is True
                                                                          or (m["inner"] == "Tests" and (j.get("log_empty") is True
                                                                                                         or j.get("sim_lost") is True
                                                                                                         or j.get("ax_crashed") is True))
                                                                          or (m["inner"] == "Place" and (j.get("shut_down") is True
                                                                                                         or j.get("log_lost") is True
                                                                                                         or j.get("hub_lost") is True
                                                                                                         or j.get("host_crashed") is True))))
            first[m["shard"]] = (m["prefix"], "retry" if again else j["conclusion"])
            continue
        m = RETRY.match(j["name"])
        if m and m["inner"] in ("Tests", "Place"):
            retried[m["shard"]] = j["conclusion"]
    out = {job: "ok" for job in prefixes}
    byprefix = {prefix: job for job, prefix in prefixes.items()}
    for shard, (prefix, conclusion) in first.items():
        if conclusion in PASSED or (conclusion == "retry" and retried.get(shard) == "success"):
            continue
        if prefix in byprefix:
            out[byprefix[prefix]] = "bad"
    return out, sorted(s for s, (p, c) in first.items() if c == "retry" and (group is None or p == prefixes.get(group)))


# App's proof job ("Full suite passed on tree <tree>") needs exactly the required checks, which judge the shards after
# their retries; it runs on always() and passes only when each of those passed (see `proof_ok`).
PROOF_NEEDS = ["changes", "core", "app", "ipad-place-gate", "ipad-undo-gate", "ipad-taps-gate", "ipad-reviewer-gate", "duo-gate"]


def proof_ok(results):
    """results: {need: result} from toJSON(needs). (ok, lines): ok only when every one of PROOF_NEEDS is there and
    passed. A failed, cancelled, skipped or missing check is red: the job fails, never skips."""
    lines = [f"{n}: {results.get(n) or 'missing'}" for n in PROOF_NEEDS]
    return all(results.get(n) == "success" for n in PROOF_NEEDS), lines


def proof_job(text):
    """(if, needs, run) of app.yml's `proof` job, as written."""
    m = re.search(r"^  proof:\n((?:(?:    .*|\s*)\n)+?)(?=^  \S|\Z)", text, re.M)
    block = m.group(1) if m else ""
    cond = re.search(r"^    if: (.*)$", block, re.M)
    needs = re.search(r"^    needs: \[(.*)\]$", block, re.M)
    return (cond.group(1) if cond else "", [n.strip() for n in needs.group(1).split(",")] if needs else [],
            "python3 -I scripts/ci-retry.py proof" in block)


# Unit tests' one retry (app.yml's `unit-retry`): only when the first try's tests never started, for a reason in the
# machine (scripts/ci-bootstrap.py `why`), or our own stop ended them at the time limit with no test failed (`stopped`),
# never after a test failed or crashed. Main's App run 46238422178 (job 141273691229) failed Unit tests on "Mach error
# -308 - (ipc/mig) server died" as GatefoldTests launched, and 46689373993 (job 142809689532) when they ran out of time
# with every test passed; nothing ran either again.
UNIT_RETRY_IF = "${{ !cancelled() && needs.unit.result == 'failure' && needs.unit.outputs.launch == 'true' }}"
UNIT_GATE = "UNIT: ${{ needs.unit.result == 'failure' && needs.unit-retry.result || needs.unit.result }}"


def unit_retry_problems(text):
    """What is wrong with app.yml's Unit tests retry, as written: [] when it holds."""
    jobs = _shards().jobs(text)
    unit, retry, gate = ("\n".join(jobs.get(j, [])) for j in ("unit", "unit-retry", "app"))
    problems = []
    if "      launch: ${{ steps.launch.outputs.launch }}" not in unit:
        problems.append("unit must output `launch` from its step `launch`")
    if "    steps: &unit-steps" not in unit or "    steps: *unit-steps" not in retry:
        problems.append("unit-retry must run unit's own steps (`steps: *unit-steps`)")
    step = re.search(r"^      - name: Did the tests fail, or only never start or run out of time\?.*\n((?:        .*\n)+)", unit + "\n", re.M)
    body = step.group(1) if step else ""
    if not re.search(r"^        id: launch$", body, re.M) or not re.search(
            r'if why=\$\(python3 -I scripts/ci-bootstrap\.py why "\$RUNNER_TEMP/unit\.log"\); then\n\s+echo "launch=true"', body):
        problems.append("unit's step `launch` must write launch=true only when ci-bootstrap.py finds no test started")
    if not re.search(r'\n\s+elif stopped=\$\(python3 -I scripts/ci-bootstrap\.py stopped "\$RUNNER_TEMP/unit\.log"\); then\n'
                     r'\s+echo "launch=true"', body):
        problems.append("unit's step `launch` must write launch=true when ci-bootstrap.py finds our own stop with no test "
                        "failed")
    if body.count("launch=true") != 2:
        problems.append("unit's step `launch` writes launch=true in those two places only")
    cond = re.search(r"^    if: (.*)$", retry, re.M)
    if not cond or cond.group(1) != UNIT_RETRY_IF:
        problems.append(f"unit-retry's `if` must be {UNIT_RETRY_IF}: {cond.group(1) if cond else 'none'}")
    needs = re.search(r"^    needs: \[(.*)\]$", gate, re.M)
    if not needs or "unit-retry" not in [n.strip() for n in needs.group(1).split(",")] or UNIT_GATE not in gate:
        problems.append(f"the gate `app` must need unit-retry and read {UNIT_GATE}")
    return problems


# A UI shard's retry (app.yml's `retry-<job>`) runs what its first try (`<job>`) ran: both tiers' lists from its plan's
# entry (app_shards), and the inputs that choose between them (`full`, and on a pull request `fired` and `extra`) as its
# first try passes them. Without `pr_tests`, ui-tests.yml's default `none` makes a retry on a pull request report from
# its no-op job, so the verdict never sees it pass and the shard stays red.
RETRY_LISTS = {k: "${{ matrix.%s }}" % k for k in ("tests", "skip", "pr_tests", "pr_when")}
RETRY_SAME = ("full", "fired", "extra")


def retry_caller_problems(text):
    """What is wrong with app.yml's UI shard retries, as written: [] when each passes RETRY_LISTS, and RETRY_SAME as its
    first try does."""
    jobs = _shards().jobs(text)

    def inputs(job):
        body = "\n".join(jobs.get(job, []))
        block = body.split("\n    with:\n", 1)[1] if "\n    with:\n" in body else ""
        return dict(re.findall(r"^      (\w+): (.*)$", re.split(r"^    \S", block, maxsplit=1, flags=re.M)[0], re.M))

    problems = []
    for job, lines in jobs.items():
        if not job.startswith("retry-") or "    uses: ./.github/workflows/ui-tests.yml" not in lines:
            continue
        first = job[len("retry-"):]
        mine, theirs = inputs(job), inputs(first)
        if not theirs:
            problems.append(f"{job} retries {first}, which app.yml doesn't have")
            continue
        for key, want in RETRY_LISTS.items():
            if mine.get(key) != want:
                problems.append(f"{job} must pass `{key}: {want}`, not {mine.get(key, 'nothing')}")
        for key in RETRY_SAME:
            if mine.get(key) != theirs.get(key):
                problems.append(f"{job} must pass `{key}` as {first} does ({theirs.get(key, 'nothing')}), "
                                f"not {mine.get(key, 'nothing')}")
    return problems


# The required check `Build and unit-test the app` (app.yml's job `app`), run as written: its env's expressions are
# evaluated (a small GitHub expression evaluator, below) against a run's job results and `changes` outputs, and its
# script runs under bash. gatefold#733's pull request run 46262271049 changed Gatefold/Support/AnimationCensus.swift and
# GatefoldTests/ViewAnimationLedgerTests.swift with a failing unit test, the unit tests were skipped (`native` false, #531)
# and the gate passed on Build for testing alone, so the failing test merged and main went red.
RUN_733 = {  # run 46262271049's jobs that the gate reads, as GitHub reported them
    "build": "success", "release": "skipped", "unit": "skipped", "unit-retry": "skipped",
}
RUN_733_CHANGES = {"app": "true", "native": "false", "compile": "true", "proven": "", "proof": ""}


def _tokens(expr):
    return re.findall(r"\s*(\|\||&&|==|!=|!|\(|\)|'[^']*'|[A-Za-z_][\w.-]*(?:\(\))?)", expr)


def evaluate(expr, ctx):
    """A GitHub Actions expression (`${{ }}` stripped): ||, &&, ==, !=, !, parentheses, 'strings', property paths,
    always(), cancelled(), success(). `&&` and `||` return an operand, as GitHub's do; a missing value is ''."""
    toks, i = _tokens(expr), 0
    if "".join(toks) != re.sub(r"\s+", "", expr):
        raise ValueError(f"can't read {expr!r}")

    def peek():
        return toks[i].strip() if i < len(toks) else None

    def take():
        nonlocal i
        i += 1
        return toks[i - 1].strip()

    def truthy(v):
        return v not in ("", False, None, "false", 0)

    def atom():
        t = take()
        if t == "!":
            return not truthy(atom())
        if t == "(":
            v = either()
            take()
            return v
        if t.startswith("'"):
            return t[1:-1]
        if t in ("always()", "success()", "cancelled()", "failure()"):
            return ctx.get(t[:-2], t != "cancelled()" and t != "failure()")
        if t in ("true", "false"):
            return t == "true"
        return ctx.get(t, "")

    def compare():
        v = atom()
        while peek() in ("==", "!="):
            op, w = take(), atom()
            v = (str(v).lower() == str(w).lower()) == (op == "==")
        return v

    def both():
        v = compare()
        while peek() == "&&":
            take()
            w = compare()
            v = w if truthy(v) else v
        return v

    def either():
        v = both()
        while peek() == "||":
            take()
            w = both()
            v = v if truthy(v) else w
        return v

    v = either()
    if i != len(toks):
        raise ValueError(f"can't read {expr!r} past {toks[i]!r}")
    return v


def _ctx(results, changes, event):
    ctx = {f"needs.{j}.result": r for j, r in results.items()}
    ctx.update({f"needs.changes.outputs.{k}": v for k, v in changes.items()})
    ctx["github.event_name"] = event
    return ctx


def job_runs(text, job, results, changes, event):
    """Whether app.yml's `job` runs, by its `if:`, given the results of the jobs it needs and `changes`' outputs."""
    block = "\n".join(_shards().jobs(text).get(job, []))
    cond = re.search(r"^    if: (?:>-\n((?:      .*\n?)+)|(.*)$)", block, re.M)  # one line, or folded (>-)
    expr = " ".join((cond.group(1) or cond.group(2)).split()) if cond else "success()"
    expr = re.sub(r"^\$\{\{\s*|\s*\}\}$", "", expr)
    return bool(evaluate(expr, _ctx(results, changes, event)) not in ("", False, "false"))


def build_uploads(text, changes, event):
    """Whether Build for testing packs (env TESTS) and uploads (its upload step's `if`) the build the unit tests download."""
    block = "\n".join(_shards().jobs(text)["build"])
    tests = re.search(r"^          TESTS: \$\{\{\s*(.*?)\s*\}\}$", block, re.M)
    upload = re.search(r"^      - uses: actions/upload-artifact@v4\n        if: (.*)\n        with:\n          name: \$\{\{ steps\.name\.outputs\.artifact \}\}", block, re.M)
    packs = 'if [ "$TESTS" = true ]; then tar' in block
    ctx = _ctx({}, changes, event)
    return bool(tests and upload and packs and evaluate(tests.group(1), ctx) is True and evaluate(upload.group(1), ctx) is True)


def app_gate(text, results, changes, event, job="app", outputs=None):
    """A gate's exit code and output, from its env and script as app.yml writes them (`job`: `app`, the required
    `Build and unit-test the app`, or `real-unfold`; `outputs`: other jobs' outputs, {"needs.<job>.outputs.<name>": v})."""
    block = _shards().jobs(text)[job]
    env, script, where = {}, [], None
    for line in block:
        if re.match(r"^      - env:$", line):
            where = "env"
        elif where == "env" and re.match(r"^          [A-Z_]+: ", line):
            k, v = line.strip().split(": ", 1)
            env[k] = v
        elif re.match(r"^        run: \|$", line):
            where = "run"
        elif where == "run" and (line.startswith("          ") or not line.strip()):
            script.append(line[10:])
        elif where == "env" and re.match(r"^          #", line):
            continue
        elif where == "env" and not line.startswith("          "):
            where = None
    ctx = {**_ctx(results, changes, event), **(outputs or {})}
    vals = {}
    for k, v in env.items():
        m = re.fullmatch(r"\$\{\{\s*(.*?)\s*\}\}", v)
        out = evaluate(m.group(1), ctx) if m else v
        vals[k] = "true" if out is True else "false" if out is False else str(out)
    run = subprocess.run(["bash", "-e", "-c", "\n".join(script)], env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), **vals},
                         capture_output=True, text=True)
    return run.returncode, run.stdout + run.stderr, vals


GH_WAIT = 10  # seconds between the plain tries of `gh_lines`' first two
# Between tries past those, longer and longer: 250 s of waiting in all, about 5 minutes with the tries themselves. Main
# run 47221616601's jobs list gave HTTP 502 from 00:51 to at least 00:58Z; three tries 20 s apart rode out none of it.
GH_WAITS = (GH_WAIT, GH_WAIT, 30, 60, 60, 80)
GH_UNAVAILABLE = "GitHub API unavailable: infrastructure, not the app"


def gh_lines(path, jq):
    """One JSON value per line of `gh api --paginate`. A read that fails (a 502, a dropped connection) is tried again
    after each of GH_WAITS, printing gh's own error each time. One that still fails ends the job with an `infra`
    annotation (red-main's auto-revert reads that title as infrastructure: no pull request is blamed) and exit 1, so the
    gate can't pass on a verdict it never read."""
    tries = len(GH_WAITS) + 1
    for attempt in range(1, tries + 1):
        r = subprocess.run(["gh", "api", "--paginate", path, "--jq", jq], capture_output=True, text=True)
        if r.returncode == 0:
            return [json.loads(line) for line in r.stdout.splitlines() if line.strip()]
        print(f"gh api {path} failed (try {attempt} of {tries}, exit {r.returncode}): {r.stderr.strip()}", file=sys.stderr)
        if attempt < tries:
            time.sleep(GH_WAITS[attempt - 1])
    last = " ".join(r.stderr.split())[:200]
    print(f"::error title=infra::{GH_UNAVAILABLE}: gh api {path} failed {tries} times over {sum(GH_WAITS)} s of waits "
          f"(last: {last})")
    sys.exit(1)


def gh_jobs(run_id):
    """The run's latest jobs; every failed job gets `lost_runner`, and a shard's first try that failed also gets
    `starved`, `no_app_code`, `launch_hung`, `springboard_sick`, `slow_springboard`, `ax_lost`, `log_empty`, `sim_lost` and `ax_crashed`, from its annotations (needs checks: read). A lost shard or place gets `failed_test`
    from its log."""
    jobs = gh_lines(f"repos/{{owner}}/{{repo}}/actions/runs/{run_id}/jobs?filter=latest", ".jobs[]|{id, name, conclusion}|tojson")
    for j in jobs:
        m = FIRST.match(j["name"])  # App's shards only: Real unfold's places have no ci-failures.py mark
        place = FIRST_PLACE.match(j["name"])
        if j["conclusion"] == "failure":
            # Every failed job's, so the plan can count the runners lost in the run (`lost_jobs`).
            annotations = gh_lines(f"repos/{{owner}}/{{repo}}/check-runs/{j['id']}/annotations", ".[]|tojson")
            j["lost_runner"] = lost_runner(annotations)
            j["unreachable"] = unreachable(annotations)
            if m and m["inner"] == "Tests":
                j["starved"] = starved(annotations)
                j["no_app_code"] = no_app_code(annotations)
                j["launch_hung"] = launch_hung(annotations)
                j["springboard_sick"] = springboard_sick(annotations)
                j["slow_springboard"] = slow_springboard(annotations)
                j["ax_lost"] = ax_lost(annotations)
                j["log_empty"] = log_empty(annotations)
                j["sim_lost"] = sim_lost(annotations)
                j["ax_crashed"] = ax_crashed(annotations)
                j["test_failures"] = test_failures(annotations)
            if place:
                j["shut_down"] = shut_down(annotations)
                j["log_lost"] = log_lost(annotations)
                j["hub_lost"] = hub_lost(annotations)
                j["host_crashed"] = fell_over(annotations) and host_crashed(gh_log(j["id"], HOST_LOG_UNREAD))
            if j["lost_runner"] and ((m and m["inner"] == "Tests") or place):
                j["failed_test"] = failed_test(gh_log(j["id"], LOST_LOG_UNREAD))
        if j["conclusion"] == "cancelled" and m and m["inner"] == "Tests":
            j["failed_test"] = failed_test(gh_log(j["id"], CANCEL_LOG_UNREAD))
    return jobs


# Between tries of a job's log. One read that failed left a place red that its log would have retried: main run
# 47534039965's "Which places were cancelled" (job 145738426010) read "Unfold at 0.12"'s log once at 16:14Z, 16 minutes
# after the place ended, and couldn't, so the place's SimLaunchHost crash (job 145730260448) was never retried. Read
# later, that log gives `fell_over` and `host_crashed` both true. A short wait, since a plan may read several logs inside
# its job's timeout. That read printed no reason; main run 47623888326's three did: the runners' gh refused the log's
# colour codes, every time, until it was told to allow them (ci-runner-faults.py `job_log`).
LOG_WAITS = (GH_WAIT, 20)
# Every run reads one of its own job logs, whether or not a failure needs one (`main("logs")`, its own step in "Which
# ipad-place shards to retry"), and fails that job if it can't. A read that fails only when a fault needs it went
# unnoticed: gh 2.97.0 (2026-07-31) and later refuse a job log without the flag, every runner image since these scripts
# first read a log (11-16) has carried one (2.103.3 to 2.106.0), so no read in CI ever worked, and only a place left red
# said so, as a warning.
LOGS_UNREAD = "this run's job logs can't be read"
STAMPED = re.compile(r"^\ufeff?\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d", re.M)


def logs_readable(jobs, read):
    """`jobs` of this run ({id, name, conclusion}). Reads one finished job's log with `read` (gh_log): "What this change
    touches" if it ran, or else any job that succeeded or failed. (True, what it read) when the log has the runner's
    timestamped lines; (False, why) when it is unread or has none."""
    done = [j for j in jobs if j.get("conclusion") in ("success", "failure")]
    job = next((j for j in done if j["name"] == "What this change touches"), done[0] if done else None)
    if job is None:
        return True, "no finished job to read"
    log = read(job["id"], LOGS_UNREAD)
    if log is None or not STAMPED.search(log):
        return False, (f"job {job['id']} ({job['name']})'s log can't be read, so every retry that needs a job's log is "
                       "lost: a place whose simulator's launch host crashed, a lost runner's failed test, a cancel's "
                       "(scripts/ci-runner-faults.py `job_log`)")
    return True, f"job {job['id']} ({job['name']})'s log read, {len(log.splitlines())} lines"


# What an unread log means, for the warning.
HOST_LOG_UNREAD = "its place stays red: whether only the simulator's host crashed is in that log"
LOST_LOG_UNREAD = "it is retried as one that ran no test"
CANCEL_LOG_UNREAD = "its cancel is retried as one that ran no test"


def gh_log(job_id, unread):
    """A job's log (needs actions: read), tried again after each of LOG_WAITS, printing gh's own error each time; or
    None when GitHub still doesn't give it, with a warning that says what that means for the caller (`unread`)."""
    tries = len(LOG_WAITS) + 1
    for attempt in range(1, tries + 1):
        run = FAULTS.job_log(job_id)
        if run.returncode == 0:
            return run.stdout
        print(f"gh api .../jobs/{job_id}/logs failed (try {attempt} of {tries}, exit {run.returncode}): {run.stderr.strip()}",
              file=sys.stderr)
        if attempt < tries:
            time.sleep(LOG_WAITS[attempt - 1])
    print(f"::warning::job {job_id}'s log couldn't be read in {tries} tries, so {unread}")
    return None


def emit(**kv):
    lines = "".join(f"{k}={v}\n" for k, v in kv.items())
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a") as f:
            f.write(lines)
    print(lines, end="")


def main(mode):
    if mode == "logs":
        ok, said = logs_readable(gh_lines(f"repos/{{owner}}/{{repo}}/actions/runs/{os.environ['RUN_ID']}/jobs?filter=latest",
                                          ".jobs[]|{id, name, conclusion}|tojson"), gh_log)
        print(said if ok else f"::error::{said}")
        sys.exit(0 if ok else 1)
    if mode == "proof":
        results = {k: (v or {}).get("result") for k, v in json.loads(os.environ.get("RESULTS") or "{}").items()}
        ok, lines = proof_ok(results)
        print("\n".join(lines))
        if not ok:
            print("::error::Not every required check passed, so this run proves nothing about its tree.")
        sys.exit(0 if ok else 1)
    real = os.environ.get("GROUP") == "unfold"
    entries, prefixes = (real_places if real else app_shards)(open(APP).read())
    key = "place" if real else "shard"
    jobs = gh_jobs(os.environ["RUN_ID"])
    group = os.environ.get("GROUP") or None
    verdict, again = classify(jobs, prefixes, group)
    if mode == "plan":
        todo = [e for e in entries if e[key] in again]
        why = {}
        for j in jobs:
            m = FIRST.match(j["name"]) or FIRST_PLACE.match(j["name"])
            if m and m["shard"] in again:
                why[m["shard"]] = ("cancelled" if j["conclusion"] == "cancelled" else "its runner was lost"
                                   if j.get("lost_runner") else "its runner couldn't reach GitHub" if j.get("unreachable")
                                   else "no app code ran" if j.get("no_app_code")
                                   else "its launch made no app process" if j.get("launch_hung")
                                   else "SpringBoard never went idle: the runner, not the app" if j.get("springboard_sick")
                                   else "a test ran out of time while SpringBoard missed idle waits: the runner, not the app" if j.get("slow_springboard")
                                   else "XCUITest lost its accessibility connection: the runner, not the app" if j.get("ax_lost")
                                   else "the simulator had shut down before any unfold" if j.get("shut_down")
                                   else "its app log stream died for good" if j.get("log_lost")
                                   else "DeviceHub lost a control it had pressed" if j.get("hub_lost")
                                   else "its app log stream gave nothing while its tests ran" if j.get("log_empty")
                                   else "its simulator lost its device" if j.get("sim_lost")
                                   else "Apple's accessibility code crashed the app" if j.get("ax_crashed")
                                   else "the simulator's launch host crashed under it" if j.get("host_crashed")
                                   else "a starved runner failed it")
        print(f"Shards to retry{f' in {group}' if group else ''}: "
              f"{', '.join(f'{s} ({why.get(s)})' for s in again) or 'none'}")
        held = [m["shard"] for j in jobs if j.get("failed_test") is True
                for m in [FIRST.match(j["name"])] if m and (group is None or m["prefix"] == prefixes.get(group))]
        for shard in held:
            print(f"::error::{shard} was cancelled after a test had failed, so it stays red and isn't retried "
                  "(its log names the test; scripts/ci-retry.py `failed_test`)")
        lost = lost_jobs(jobs)
        # Run-wide, so each group's plan shows the same count: is our own load dropping runners?
        print(f"Runners lost in this run: {len(lost)}" + (f" ({', '.join(lost)})" if lost else ""))
        emit(matrix=json.dumps({"include": todo}, separators=(",", ":")), count=len(todo), lost=len(lost))
    else:
        print("\n".join(f"{job}: {v}" for job, v in verdict.items()))
        # A retried shard's first-try failures under a lost device stay on the record, in the log, as warnings and in
        # the run summary: the retry's pass decides the gate, not whether they happened.
        listed = under_lost_device(jobs, prefixes, group)
        for line in listed:
            print(f"::warning title=Under a lost device::{line}")
        path = os.environ.get("GITHUB_STEP_SUMMARY")
        if listed and path:
            with open(path, "a") as f:
                f.write("### Test failures under a lost device\n\nThe simulator lost its device (scripts/ci-app-log.sh), so "
                        "these shards ran again; their first try's failures, kept here:\n\n"
                        + "".join(f"- {line}\n" for line in listed) + "\n")
        emit(**verdict)


def selftest():
    text = open(APP).read()
    entries, prefixes = app_shards(text)
    bad = 0

    def check(ok, what):
        nonlocal bad
        if not ok:
            bad += 1
            print("FAIL:", what)

    check(len(entries) > 20 and len({e["shard"] for e in entries}) == len(entries), "every shard is read once")
    check(set(prefixes.values()) >= {"iPad place", "iPad taps", "Duo"}, f"job names: {prefixes}")
    check(all(e["device"] and e["sim"] and e["tests"] or e["skip"] for e in entries), "each shard has its inputs")
    check(any(e["cold"] for e in entries) and any(not e["cold"] for e in entries), "cold is read as a boolean")
    # A retry runs its shard's merged lists, as the first try does: app.yml's and the tests scripts/ci-shards/ places
    # in it (a `tier|device|shard` line in a test's file).
    try:
        placed = {("main", "iPhone Duo", "NewUITests/testNew"): "duo-turnback"}
        merged = {e["shard"]: e for e in app_shards(text, placed)[0]}
        plain = {e["shard"]: e for e in app_shards(text, {})[0]}
        check(merged["duo-turnback"]["tests"].split()[-1] == "NewUITests/testNew"
              and merged["duo-turnback"]["tests"].split()[:-1] == plain["duo-turnback"]["tests"].split(),
              f"a retried shard runs the test the store places in it: {merged['duo-turnback']['tests']}")
        check(all(merged[s] == plain[s] for s in plain if s != "duo-turnback"), "every other shard's lists as they were")
    except Exception as err:  # noqa: BLE001 - counted, so the selftest names it
        check(False, f"a retried shard runs the test the store places in it: {type(err).__name__}: {err}")
    # A retry on a pull request runs the pull-request list its first try ran: the plan's entry carries it, merged with
    # the store's, and each retry caller passes it and the inputs that choose it.
    try:
        jumps = next(e for e in entries if e["shard"] == "ipad-rotate-midturn")
        check(jumps.get("pr_when") == "place-jumps" and jumps.get("pr_tests", "").split()
              == ["NavigationPlaceUITests/testAContentsJumpKeepsThePlace", "RotationMidTransitionUITests/testTurningDuringAPageTurn"],
              f"a retry's entry carries its shard's pull-request list and pr_when: {jumps}")
        check(all(e.get("pr_tests") == "none" and e.get("pr_when", "") == "" for e in entries
                  if e["shard"] == "duo-turnback"), "a shard that runs on main only carries `none`")
        placed = {("pr", "iPad Pro 13-inch", "NewUITests/testNew"): "ipad-rotate-midturn"}
        moved = next(e for e in app_shards(text, placed)[0] if e["shard"] == "ipad-rotate-midturn")
        check(moved.get("pr_tests", "").split()[-1:] == ["NewUITests/testNew"],
              f"a retry's pull-request list has the test the store places in it: {moved.get('pr_tests')}")
    except Exception as err:  # noqa: BLE001 - counted, so the selftest names it
        check(False, f"a retry's entry carries its shard's pull-request list: {type(err).__name__}: {err}")
    check(retry_caller_problems(text) == [], f"each UI shard's retry passes what its first try ran: {retry_caller_problems(text)}")
    caller = "\n".join(_shards().jobs(text)["retry-ipad-place"])
    retry_breaks = {
        "a retry with no pull-request list": ("      pr_tests: ${{ matrix.pr_tests }}\n", ""),
        "a retry with no pr_when": ("      pr_when: ${{ matrix.pr_when }}\n", ""),
        "a retry that doesn't know what fired": ("      fired: ${{ needs.changes.outputs.fired }}\n", ""),
        "a retry with another group's extra": ("      extra: ${{ needs.changes.outputs.edited-ipad }}",
                                               "      extra: ${{ needs.changes.outputs.edited-duo }}"),
        "a retry of the main list only": ("      full: ${{ needs.changes.outputs.full }}", "      full: \"true\""),
    }
    for what, (old, new) in retry_breaks.items():
        broken = text.replace(caller, caller.replace(old, new))
        check(broken != text and retry_caller_problems(broken), f"{what} is caught")
    places, groups = real_places(text)
    check([p["place"] for p in places] == ["0.12", "0.31", "0.47", "0.66", "0.83"] and groups == {"unfold": "Unfold"}, f"places: {places}")
    check(all(p["early"] and p["timeout"] == 77 and 1 <= p["lane"] <= 2 and 1 <= p["main_lane"] <= 3 for p in places), f"each place has its inputs: {places}")
    j = lambda name, c: {"name": name, "conclusion": c}
    t = lambda p, s, c: j(f"{p} shard ({s}) / Tests", c)
    check(classify([t("iPad place", "a", "success"), j("iPad (place)", "success")], prefixes)[0]["ipad-place"] == "ok", "a passed shard")
    r = classify([t("iPad place", "a", "cancelled"), j("Retry (a) / Tests", "success")], prefixes)
    check(r == ({k: "ok" for k in prefixes}, ["a"]), f"a cancelled shard that passed its retry: {r}")
    r = classify([t("iPad place", "a", "cancelled"), t("iPad place", "b", "success")], prefixes)
    check(r[0]["ipad-place"] == "bad" and r[1] == ["a"], "a cancelled shard with no retry is bad")
    r = classify([t("iPad place", "a", "cancelled"), j("Retry (a) / Tests", "failure")], prefixes)
    check(r[0]["ipad-place"] == "bad", "a retry that failed is bad")
    r = classify([t("iPad place", "a", "cancelled"), j("Retry (a) / Tests", "cancelled")], prefixes)
    check(r[0]["ipad-place"] == "bad", "a retry that was cancelled too is bad")
    r = classify([t("iPad place", "a", "cancelled"), t("iPad taps", "b", "cancelled")], prefixes, "ipad-taps")
    check(r[1] == ["b"], f"a group's plan lists only its own cancelled shards: {r}")
    r = classify([t("iPad place", "a", "cancelled"), t("iPad taps", "b", "failure")], prefixes, "ipad-taps")
    check(r[1] == [] and r[0]["ipad-taps"] == "bad", "a failed shard is not planned for retry in its group")
    r = classify([t("iPad taps", "a", "failure"), j("Retry (a) / Tests", "success")], prefixes)
    check(r[0]["ipad-taps"] == "bad" and r[1] == [], "a failed shard is never retried or excused")
    # A starved runner's failure (gatefold#363): main's run 46191591093, ipad-place-loading (job 141138175635), whose
    # annotations these are, as GitHub gave them.
    loading = [
        {"annotation_level": "warning", "title": "", "message": "Node.js 20 is deprecated. The following actions ..."},
        {"annotation_level": "failure", "title": "NavigationPlaceUITests/testAJumpFromAPageStillLoadingStartsAtOnce()",
         "message": "Failed to terminate bot.ouro.gatefold:11653: Failed to terminate bot.ouro.gatefold:0"},
        {"annotation_level": "failure", "title": "CountingPlaceholderUITests/testAFreshOpenOnItsSideNeverLeavesTheNumbersSlotBlank()",
         "message": "Failed to get matching snapshots: Timed out while evaluating UI query."},
        {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 65."},
    ]
    # The mark as GitHub stores it from ci-failures.py's own line, not as this file spells it: the line's title once
    # carried an unescaped comma, GitHub stored "The runner was starved", and no starved shard was ever retried.
    failures = FAULTS.load("ci-failures.py")
    line = failures.starved_line([(a["title"], a["message"]) for a in loading[1:3]], False)
    mark = {"annotation_level": "warning", "title": FAULTS.stored_title(line),
            "message": line.split("::", 2)[2]}
    check(starved(loading + [mark]), f"the starved run's annotations, with ci-failures.py's mark as stored: starved ({mark['title']!r})")
    # gatefold#667's run 46235938225, ipad-reviewer-rest (job 141261903952): its annotations as GitHub gave them, its
    # mark's title as ci-failures.py's line now has GitHub store it.
    reviewer = [
        {"annotation_level": "warning", "title": "", "message": "Node.js 20 is deprecated. The following actions ..."},
        {"annotation_level": "warning", "title": FAULTS.stored_title(failures.starved_line([("ControlsOverPageUITests/x()",
         "Failed to terminate bot.ouro.gatefold:18013: Failed to terminate bot.ouro.gatefold:0")], False)),
         "message": "Every one of the 1 failure(s) is a starved runner's (#363's Failed to terminate), and none is an "
                    "assertion, so scripts/ci-retry.py runs this shard once more (gatefold#363)."},
        {"annotation_level": "failure", "title": "ControlsOverPageUITests/testShowingTheControlsLeavesEveryLineTurningPages()",
         "message": "Failed to terminate bot.ouro.gatefold:18013: Failed to terminate bot.ouro.gatefold:0"},
        {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 65."},
    ]
    check(starved(reviewer), f"#667's starved ipad-reviewer-rest, its mark as GitHub stores it: starved ({reviewer[1]['title']!r})")
    check(not starved(loading), "the same without the mark (the bundle had more, or was unread): not starved")
    assertion = {"annotation_level": "failure", "title": "PlaceUndoUITests/testATap()", "message": "XCTAssertEqual failed (text withheld)"}
    check(not starved(loading + [mark, assertion]), "a real assertion next to them: not starved")
    crash = {"annotation_level": "failure", "title": "", "message": "The app crashed during the tests: Gatefold.ips"}
    check(not starved(loading + [mark, crash]), "an app crash next to them: not starved")
    late = {"annotation_level": "failure", "title": "", "message": "The job has exceeded the maximum execution time of 1h17m0s"}
    check(not starved(loading + [mark, late]), "a job out of time: not starved")
    s = lambda p, n, st: {**t(p, n, "failure"), "starved": st}
    r = classify([s("iPad place", "ipad-place-loading", True), t("iPad place", "b", "success")], prefixes, "ipad-place")
    check(r == ({**{k: "ok" for k in prefixes}, "ipad-place": "bad"}, ["ipad-place-loading"]),
          f"a starved shard is planned for retry, and is bad until it passes: {r}")
    r = classify([s("iPad place", "ipad-place-loading", True), j("Retry (ipad-place-loading) / Tests", "success")], prefixes)
    check(r == ({k: "ok" for k in prefixes}, ["ipad-place-loading"]), f"a starved shard that passed its retry is ok: {r}")
    r = classify([s("iPad place", "ipad-place-loading", True), j("Retry (ipad-place-loading) / Tests", "failure")], prefixes)
    check(r[0]["ipad-place"] == "bad", "a starved shard whose retry failed too is bad, and its retry is never retried")
    r = classify([s("iPad place", "a", False), j("Retry (a) / Tests", "success")], prefixes, "ipad-place")
    check(r[0]["ipad-place"] == "bad" and r[1] == [], "a failure with an assertion is never retried or excused")
    r = classify([{**t("iPad place", "a", "success"), "starved": True}], prefixes, "ipad-place")
    check(r == ({k: "ok" for k in prefixes}, []), "only a failed job is ever starved")
    # A shard whose simulator never booted: main's run 46413958149 at f95bbfca, duo-reviewer-numbers (job
    # 141845431529), whose annotations these are, as GitHub gave them. Its warm device's cache-key step timed out at its
    # 2 min, boot-sim.sh then exited 97 and no test ran, but nothing retried it ("Shards to retry in duo: none"), so main
    # went red with no app code run.
    unbooted = [
        {"annotation_level": "warning", "title": "", "message": "Node.js 20 is deprecated. The following actions ..."},
        {"annotation_level": "warning", "title": "", "message": "No files were found with the provided path: "
         "/Users/runner/work/_temp/ui.xcresult. No artifacts will be uploaded."},
        {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 1."},
        {"annotation_level": "failure", "title": "Simulator did not boot", "message": "boot-sim.sh exited 97. No app code ran."},
        {"annotation_level": "failure", "title": "", "message": "The action 'The warm iPhone Duo's cache key' has timed out after 2 minutes."},
    ]
    check(no_app_code(unbooted), "a shard whose simulator never booted (boot-sim.sh exited 97, the cache key timed out): no app code ran")
    launch = {"annotation_level": "failure", "title": "The runner, not the app", "message": "No test started: the test "
              "runner could not be installed or launched. No app code ran; rerun it on a fresh runner (gatefold#135)."}
    check(no_app_code([unbooted[0], launch, unbooted[2]]), "a test runner that never launched: no app code ran")
    check(not no_app_code(unbooted[:3] + unbooted[4:]), "a step timed out without the mark (a test may have run): not retried")
    check(not no_app_code(unbooted + [assertion]), "an assertion next to the mark: a test ran, so not retried")
    failed_case = {"annotation_level": "failure", "title": "", "message": "Test Case '-[GatefoldUITests.A testB]' failed (12.0 seconds)."}
    check(not no_app_code(unbooted + [failed_case]), "a test case that failed next to the mark: not retried")
    # Main's run 46676547102 at a5c05bf4, ipad-taps-edges (job 142749966827): XCTest's runner never connected and no test
    # began, but ci-failures.py's error for the result bundle's record of it kept the shard from its retry. These are its
    # annotations as GitHub gave them, with the mark ui-tests.yml now writes.
    channel = {"annotation_level": "failure", "title": "System Failures/GatefoldUITests-Runner encountered an error",
               "message": "Failed to establish communication with the test runner. (Underlying Error: Channel disconnected)"}
    exit65 = {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 65."}
    never = {"annotation_level": "failure", "title": "The runner, not the app", "message": "No test started: the test "
             "runner never connected. No app code ran; rerun it on a fresh runner (gatefold#135)."}
    check(no_app_code([unbooted[0], channel, never, exit65]), "a test runner that never connected: no app code ran")
    check(no_app_code([unbooted[0], {**channel, "message": "Failed to install or launch the test runner."}, launch, exit65]),
          "the result bundle's record of a runner that never launched, beside the mark: no app code ran")
    check(not no_app_code([unbooted[0], channel, exit65]), "a disconnect after a test began (no mark): not retried")
    check(not no_app_code([channel, never, exit65, failed_case]), "a test case that failed beside a disconnect: not retried")
    check(not no_app_code([channel, never, exit65, assertion]), "an assertion beside a disconnect: not retried")
    check(not no_app_code(unbooted + [crash]), "an app crash next to the mark: not retried")
    check(not no_app_code(unbooted + [late]), "a job out of time next to the mark: not retried")
    check(not no_app_code(loading + [mark]), "a starved runner's failures are not this (they ran the app)")
    n = lambda p, name, v: {**t(p, name, "failure"), "no_app_code": v}
    r = classify([n("Duo", "duo-reviewer-numbers", True), t("Duo", "b", "success")], prefixes, "duo")
    check(r == ({**{k: "ok" for k in prefixes}, "duo": "bad"}, ["duo-reviewer-numbers"]),
          f"a shard that ran no app code is planned for retry, and is bad until it passes: {r}")
    r = classify([n("Duo", "duo-reviewer-numbers", True), j("Retry (duo-reviewer-numbers) / Tests", "success")], prefixes)
    check(r == ({k: "ok" for k in prefixes}, ["duo-reviewer-numbers"]), f"one that passed its retry is ok: {r}")
    r = classify([n("Duo", "duo-reviewer-numbers", True), j("Retry (duo-reviewer-numbers) / Tests", "failure")], prefixes)
    check(r[0]["duo"] == "bad", "one whose retry failed too is bad, and its retry is never retried")
    r = classify([n("Duo", "a", False), j("Retry (a) / Tests", "success")], prefixes, "duo")
    check(r[0]["duo"] == "bad" and r[1] == [], "a failed shard that ran the app is never retried or excused")
    # A launch that made no app process, which ci-within.py now stops at 90 s: probe run 46591457255's Duo (dwt) job
    # 142470485551 kept these but for its 33-min stop, which the launch line and exit 125 replace.
    never = [
        {"annotation_level": "warning", "title": "", "message": "Node.js 20 is deprecated. The following actions ..."},
        {"annotation_level": "failure", "title": "WarmPageArmsUITests/testFirstChapterAfterATap()", "message": "Testing was canceled"},
        {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 125."},
        {"annotation_level": "failure", "title": "The app never launched", "message": "XCUITest's \"Launch "
         "bot.ouro.gatefold\" made no app process in 90 s, so xcodebuild would have waited for it until the step's "
         "limit. Stopped; the shard runs once more (scripts/ci-within.py)"},
    ]
    check(launch_hung(never), "a launch that never made an app process, stopped by ci-within: retried")
    check(launch_hung(never[1:]), "its warning is not an error")
    untitled = {**never[3], "title": "", "message": "The app never launched: " + never[3]["message"]}
    check(launch_hung(never[:3] + [untitled]), "the untitled line ci-within.py now prints, its title leading: retried")
    check(not launch_hung(never[:3]), "the shard's own cancel without ci-within's line: not this")
    stopped = {"annotation_level": "failure", "title": "", "message": "Still running 33 min 13 s in: stopping it so "
               "its results can be written and uploaded (gatefold#126)"}
    check(not launch_hung(never[:3] + [stopped]), "the same job as it ran, stopped at its limit: not this, a test may hang")
    check(not launch_hung(never + [assertion]), "an assertion before the launch: a test failed, so not retried")
    check(not launch_hung(never + [failed_case]), "a test case that failed before it: not retried")
    check(not launch_hung(never + [crash]), "an app crash (ci-crashes.sh): it launched and crashed, so not retried")
    check(not launch_hung(never + [late]), "a job out of time beside it: not retried")
    other = {**never[1], "message": "Failed to launch app with identifier: bot.ouro.gatefold"}
    check(not launch_hung(never + [other]), "a failure of its own from the result bundle: not retried")
    check(not launch_hung(never[:3] + [{**never[3], "title": ""}]), "its words without ci-within's title: not this")
    # A test step whose runner never started (the reader lane's run 46635577401, job 142625879189, stalled so for 24 min):
    # ci-within.py stops it under the same title, and ui-tests.yml may add its own "No test started" line. Retried, as a
    # new job on a fresh runner, never on that simulator.
    unstarted = [never[2], {"annotation_level": "failure", "title": "The app never launched", "message": "The test step "
                 "started no test runner or app process in 180 s, so xcodebuild would have waited until the step's limit. "
                 "No app code ran. Stopped; the shard runs once more, on a fresh runner (scripts/ci-within.py)"}]
    bootstrap = {"annotation_level": "failure", "title": "The runner, not the app", "message": "No test started: the "
                 "test runner never launched. No app code ran; rerun it on a fresh runner (gatefold#135)."}
    check(launch_hung(unstarted), "a test runner that never started, stopped by ci-within: retried")
    check(launch_hung(unstarted + [bootstrap]), "...with ui-tests.yml's own no-test-started line beside it: retried")
    check(launch_hung(unstarted + [never[1]]), "...with the result bundle's \"Testing was canceled\": retried")
    check(not launch_hung(unstarted + [assertion]), "...but an assertion beside it: not retried")
    check(not launch_hung([never[2], bootstrap]), "ui-tests.yml's line alone is no_app_code's, not this")
    # Main's App run 46254509934, duo-justify (job 141332681399): SpringBoard crashed as the app launched, as the
    # result bundle says. Not retried: a crash beside the launch is judged as a crash, not as a launch that hung.
    board = {**never[1], "title": "JustifyPlaceUITests/testJustifyKeepsHisPageAtAnEighth()", "message": "com.apple.springboard crashed"}
    check(not launch_hung(never + [board]), "SpringBoard crashed as it launched: not retried")
    # gh_jobs marks a failed shard from its annotations.
    real, answers = gh_lines, {"jobs": [{"id": 7, "name": "Duo shard (duo-justify) / Tests", "conclusion": "failure"}],
                               "annotations": never}
    globals()["gh_lines"] = lambda path, jq: answers["jobs" if "/jobs?" in path else "annotations"]
    try:
        got = gh_jobs(1)
    finally:
        globals()["gh_lines"] = real
    check(got[0].get("launch_hung") is True, f"gh_jobs reads a hung launch from a failed shard's annotations: {got}")
    h = lambda p, name, v: {**t(p, name, "failure"), "launch_hung": v}
    r = classify([h("Duo", "duo-justify", True), t("Duo", "b", "success")], prefixes, "duo")
    check(r == ({**{k: "ok" for k in prefixes}, "duo": "bad"}, ["duo-justify"]),
          f"a shard whose launch hung is planned for retry, and is bad until it passes: {r}")
    r = classify([h("Duo", "duo-justify", True), j("Retry (duo-justify) / Tests", "success")], prefixes)
    check(r == ({k: "ok" for k in prefixes}, ["duo-justify"]), f"one that passed its retry is ok: {r}")
    r = classify([h("Duo", "duo-justify", True), j("Retry (duo-justify) / Tests", "failure")], prefixes)
    check(r[0]["duo"] == "bad", "one whose launch hung again on its retry is bad: a hang that repeats is the app's")
    r = classify([h("Duo", "duo-justify", False), j("Retry (duo-justify) / Tests", "success")], prefixes, "duo")
    check(r[0]["duo"] == "bad" and r[1] == [], "a failed shard whose launch didn't hang is never retried for it")
    # A shard whose SpringBoard never went idle, as ci-within.py would have stopped main's App run 47641022752's
    # ipad-taps-rest (job 146064119226) at its third miss, about 6 min into its tests, not cancelled by hand 3 h 7 min in.
    sick = [
        never[0],
        {"annotation_level": "failure", "title": "FineTuneTapUITests/testFineTuneShowsEveryWordWhole()", "message": "Testing was canceled"},
        {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 122."},
        {"annotation_level": "failure", "title": "", "message": "SpringBoard never went idle: 3 of XCUITest's 5 waits for "
         "SpringBoard on this runner ran out at 60 s (\"App animations complete notification not "
         "received\"), so each of its steps lost a minute. The runner, not the app: SpringBoard is the simulator's, and the "
         "app's own waits are not counted. Stopped; the shard runs once more, on a fresh runner (scripts/ci-within.py)"},
    ]
    check(springboard_sick(sick), "a shard stopped for a SpringBoard that never went idle: retried")
    query = {**sick[1], "title": "FineTuneTapUITests/testAQuickTouchChangesEverySwitchOnceInLandscape()",
             "message": "Timed out while evaluating UI query."}
    check(springboard_sick(sick + [query]), "...with a query that timed out beside it, a slow SpringBoard's: retried")
    check(not springboard_sick(sick[:3]), "the shard's own cancel without ci-within's line: not this")
    check(not springboard_sick(sick + [assertion]), "...but an assertion beside it: not retried")
    check(not springboard_sick(sick + [failed_case]), "...or a test case that failed: not retried")
    check(not springboard_sick(sick + [crash]), "...or an app crash: not retried")
    check(not springboard_sick(sick + [late]), "...or a job out of time: not retried")
    check(not springboard_sick(sick[:3] + [{**sick[3], "message": sick[3]["message"].split(": ", 1)[1]}]),
          "its words without the title that leads them: not this")
    check(not launch_hung(sick) and not springboard_sick(never), "a hung launch and a sick SpringBoard are told apart")
    answers["annotations"] = sick
    globals()["gh_lines"] = lambda path, jq: answers["jobs" if "/jobs?" in path else "annotations"]
    try:
        got = gh_jobs(1)
    finally:
        globals()["gh_lines"] = real
    check(got[0].get("springboard_sick") is True and got[0].get("launch_hung") is False,
          f"gh_jobs reads a sick SpringBoard from a failed shard's annotations: {got}")
    b = lambda p, name, v: {**t(p, name, "failure"), "springboard_sick": v}
    r = classify([b("Duo", "duo-justify", True), t("Duo", "b", "success")], prefixes, "duo")
    check(r == ({**{k: "ok" for k in prefixes}, "duo": "bad"}, ["duo-justify"]),
          f"a shard whose SpringBoard never went idle is planned for retry, and is bad until it passes: {r}")
    r = classify([b("Duo", "duo-justify", True), j("Retry (duo-justify) / Tests", "success")], prefixes)
    check(r == ({k: "ok" for k in prefixes}, ["duo-justify"]), f"one that passed its retry is ok, never an app red: {r}")
    r = classify([b("Duo", "duo-justify", True), j("Retry (duo-justify) / Tests", "failure")], prefixes)
    check(r[0]["duo"] == "bad", "one whose retry failed too is bad")
    # A test out of its time allowance (ui-tests.yml's 13 min) in a shard whose SpringBoard missed idle waits, but
    # fewer than the stop's 3: the runner's, retried once. With no miss, the test's or the app's: red.
    out = {"annotation_level": "failure", "title": "PageResponderUITests/testALongPressIsNeverATap()",
           "message": "Test exceeded execution time allowance of 13 minutes"}
    missed = {"annotation_level": "warning", "title": "SpringBoard missed idle waits", "message": "SpringBoard missed 2 of "
              "its 140 idle waits in this shard, each a minute lost (scripts/ci-within.py)"}
    code = {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 65."}
    check(slow_springboard([out, code, missed]), "a test out of time while SpringBoard missed waits: retried")
    check(slow_springboard([out, sick[1], code, missed]), "...with the result bundle's \"Testing was canceled\": retried")
    check(not slow_springboard([out, code]), "a test out of time with SpringBoard healthy: the test's, not retried")
    check(not slow_springboard([out, code, missed, assertion]), "...an assertion beside it: not retried")
    check(not slow_springboard([out, code, missed, crash]), "...an app crash beside it: not retried")
    check(not slow_springboard([code, missed]), "SpringBoard's misses alone fail nothing: not this")
    check(not slow_springboard([out, code, {**missed, "annotation_level": "failure"}]), "the warning only as a warning")
    check(not slow_springboard([out, code, {**missed, "title": ""}]), "its words without ci-within.py's title: not this")
    answers["annotations"] = [out, code, missed]
    globals()["gh_lines"] = lambda path, jq: answers["jobs" if "/jobs?" in path else "annotations"]
    try:
        got = gh_jobs(1)
    finally:
        globals()["gh_lines"] = real
    check(got[0].get("slow_springboard") is True, f"gh_jobs reads a test out of time on a slow SpringBoard: {got}")
    o = lambda p, name, v: {**t(p, name, "failure"), "slow_springboard": v}
    r = classify([o("Duo", "duo-justify", True), j("Retry (duo-justify) / Tests", "success")], prefixes)
    check(r == ({k: "ok" for k in prefixes}, ["duo-justify"]), f"one that passed its retry is ok, never an app red: {r}")
    r = classify([o("Duo", "duo-justify", False), t("Duo", "b", "success")], prefixes, "duo")
    check(r[0]["duo"] == "bad" and r[1] == [], f"a test out of time with no SpringBoard miss is red and not retried: {r}")
    # A shard cancelled after a test had failed (main's run 46354781409 at 30d4fa79, ipad-rotate-midturn, job
    # 141637903358): RotationMidTransitionUITests.swift:462 failed at 05:16, then GitHub cancelled the job from outside
    # at 05:23:54, 18 min into its 97-min step. Its annotations kept only "The operation was canceled.", and it was
    # retried as if no test had run, so a passing retry would have hidden a real assertion.
    midturn = (
        "2026-11-30T05:13:05.6455690Z Test Case '-[GatefoldUITests.RotationMidTransitionUITests testATurnBackIntoAChapterWhoseParagraphsComeLateLandsOnItsLastSpread]' started.\n"
        "2026-11-30T05:16:18.9707820Z /Users/runner/work/gatefold/gatefold/GatefoldUITests/RotationMidTransitionUITests.swift:462: error: -[GatefoldUITests.RotationMidTransitionUITests testATurnBackIntoAChapterWhoseParagraphsComeLateLandsOnItsLastSpread] : XCTAssertEqual failed\n"
        "2026-11-30T05:16:36.5435130Z Test Case '-[GatefoldUITests.RotationMidTransitionUITests testATurnBackIntoAChapterWhoseParagraphsComeLateLandsOnItsLastSpread]' failed (207.180 seconds).\n"
        "2026-11-30T05:23:54.3771060Z ##[error]The operation was canceled.\n")
    booting = ("2026-11-30T05:02:31.2171360Z waiting for the build: 4 min\n"
               "2026-11-30T05:12:31.2171360Z ##[error]The operation was canceled.\n")
    passed = ("2026-11-30T05:13:05.4155150Z Test Case '-[GatefoldUITests.RotationMidTransitionUITests testATurnBackIntoAChapterThatLaysOutLateLandsOnItsLastSpread]' passed (118.062 seconds).\n"
              "2026-11-30T05:23:54.3771060Z ##[error]The operation was canceled.\n")
    check(failed_test(midturn), "a log with a failed test case shows a failed test")
    check(not failed_test(booting), "a log cancelled while the simulator booted shows none")
    check(not failed_test(passed), "a log whose tests passed before the cancel shows none")
    check(not failed_test(None), "an unread log shows none (the cancel is retried, as before)")
    f = lambda p, n, ft: {**t(p, n, "cancelled"), "failed_test": ft}
    r = classify([f("iPad place", "ipad-rotate-midturn", True), t("iPad place", "b", "success")], prefixes, "ipad-place")
    check(r == ({**{k: "ok" for k in prefixes}, "ipad-place": "bad"}, []),
          f"a cancelled shard whose log shows a failed test is bad and never retried: {r}")
    r = classify([f("iPad place", "ipad-rotate-midturn", True), j("Retry (ipad-rotate-midturn) / Tests", "success")], prefixes)
    check(r[0]["ipad-place"] == "bad", "a retry that passed doesn't excuse a test that failed before the cancel")
    r = classify([f("iPad place", "a", False), j("Retry (a) / Tests", "success")], prefixes, "ipad-place")
    check(r == ({k: "ok" for k in prefixes}, ["a"]), f"a cancelled shard with no failed test is retried as before: {r}")
    for job in re.findall(r"^  (retry-(?:plan|verdict)-[\w-]+):", text, re.M):
        block = "\n".join(_shards().jobs(text)[job])
        check(re.search(r"^    permissions:\n(?:      \w+: \w+\n)*      checks: read$", block, re.M),
              f"{job} may read a failed shard's annotations (checks: read)")
    r = classify([t("Duo", "d", "success"), t("iPad taps", "a", "cancelled"), j("Retry (a) / Tests", "success")], prefixes)
    check(r[0]["duo"] == "ok" and r[0]["ipad-taps"] == "ok", "groups are judged apart")
    r = classify([j("iPad place shard (a) / Main only", "success"), j("Build for testing", "success")], prefixes)
    check(set(r[0].values()) == {"ok"}, "a shard with nothing to run is ok")
    u = lambda p, c: j(f"Unfold at {p} / Place", c)
    r = classify([u("0.12", "cancelled"), u("0.31", "success"), j("Retry (0.12) / Place", "success")], groups)
    check(r == ({"unfold": "ok"}, ["0.12"]), f"a cancelled place that passed its retry: {r}")
    r = classify([u("0.12", "cancelled"), u("0.31", "success")], groups)
    check(r == ({"unfold": "bad"}, ["0.12"]), "a cancelled place with no retry is bad")
    r = classify([u("0.12", "failure"), j("Retry (0.12) / Place", "success")], groups)
    check(r == ({"unfold": "bad"}, []), "a failed place is never retried or excused")
    # A place whose first launch found the simulator shut down, before any unfold began (live list 5a: main's run
    # 46371783539 at a06546c7, "Unfold at 0.12", job 141701960614: 0 of 6 begun, no Gatefold crash report). No app code
    # ran, so it is retried once, as a shard that ran none is. Its annotations as GitHub gave them, with the words
    # scripts/unfold-verdicts.sh has printed since #809 (then the step ended before saying why).
    exit1 = {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 1."}
    err = lambda m: {"annotation_level": "failure", "title": "", "message": m}
    down = [exit1, err("the app's launch at 0.12 failed: device: Shutdown; no Gatefold in launchctl; the simulator had shut down"),
            err("a launch failed, so the unfolds after it never ran (0 of 6 begun)")]
    check(shut_down(down), "0.12 at a06546c7: the simulator had shut down at the first launch, 0 of 6 begun")
    # SpringBoard crashed at the early unfold's relaunch, after 5 of 6 unfolds (live list 5b: main's run 46285673975 at
    # 6954efb7, "Unfold at 0.31", job 141426625889). App code ran, so it stays red.
    springboard = [exit1, err("the app's launch at 0.31 failed: device: Booted; Gatefold not running, last exit 0; the "
                              "simulator's system shell (SpringBoard) crashed"),
                   err("a launch failed, so the unfolds after it never ran (5 of 6 begun)")]
    check(not shut_down(springboard), "0.31 at 6954efb7: SpringBoard crashed after 5 of 6 unfolds, so it stays red")
    check(not shut_down([exit1, down[1], err("a launch failed, so the unfolds after it never ran (2 of 6 begun)")]),
          "shut down after 2 of 6 unfolds began: app code ran, so it stays red")
    check(not shut_down([exit1, err(down[1]["message"] + "; the simulator's system shell (SpringBoard) crashed"), down[2]]),
          "shut down with SpringBoard crashed too: not retried")
    check(not shut_down([exit1, err("the app's launch at 0.12 failed")]), "the words from before #809, with no cause: not retried")
    check(not shut_down(down[:2]), "no count of unfolds begun: not retried")
    check(not shut_down(down + [assertion]), "an assertion beside it: not retried")
    check(not shut_down(down + [err("press Open stalled twice")]), "another error beside it: not retried")
    check(not shut_down(unbooted), "a shard's no-app-code words: not this")
    # The words come from scripts/unfold-verdicts.sh itself, run on a shut-down device (a fake xcrun) with nothing begun.
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        fake = os.path.join(d, "xcrun")
        with open(fake, "w") as f:
            f.write('#!/bin/sh\ncase "$*" in\n  "simctl list devices") echo "    Fold (U-1) (Shutdown)" ;;\n'
                    '  *) echo "Unable to lookup in current state: Shutdown" >&2; exit 149 ;;\nesac\n')
        os.chmod(fake, 0o755)
        verdicts = os.path.join(HERE, "unfold-verdicts.sh")
        env = {**os.environ, "XCRUN": fake}
        said = lambda *a: subprocess.run(["bash", verdicts, *a], capture_output=True, text=True, env=env).stdout
        launch = f"the app's launch at 0.12 failed: {said('state', d, 'U-1', 'launch').strip()}"
        verdict = [line[len("::error::"):] for line in said("verdicts", d, "6", "1", "0", "0", "U-1").splitlines()
                   if line.startswith("::error::")]
    check(shut_down([exit1, err(launch)] + [err(v) for v in verdict]),
          f"scripts/unfold-verdicts.sh's own words for a shut-down first launch are read as one: {launch!r}, {verdict!r}")
    d = lambda p, v: {**u(p, "failure"), "shut_down": v}
    r = classify([d("0.12", True), u("0.31", "success")], groups)
    check(r == ({"unfold": "bad"}, ["0.12"]), f"a place whose simulator had shut down is planned for retry, and is bad until it passes: {r}")
    r = classify([d("0.12", True), j("Retry (0.12) / Place", "success")], groups)
    check(r == ({"unfold": "ok"}, ["0.12"]), f"one that passed its retry is ok: {r}")
    r = classify([d("0.12", True), j("Retry (0.12) / Place", "failure")], groups)
    check(r[0] == {"unfold": "bad"}, "one whose retry failed too is bad, and its retry is never retried")
    r = classify([d("0.31", False), j("Retry (0.31) / Place", "success")], groups)
    check(r == ({"unfold": "bad"}, []), "a failed place whose app ran is never retried or excused")
    r = classify([{**t("Duo", "a", "failure"), "shut_down": True}], prefixes, "duo")
    check(r[1] == [], "the rule is a place's: a shard's failure isn't read for it")
    # A place whose simulator fell over under it after unfolds began: the simulator's own launch host crashed and it
    # shut down, with no Gatefold or SpringBoard crash report. Main's run 46847953337 at 0c8349bf, "Unfold at 0.12" (job
    # 143377265258): 4 of 6 begun at a 5-minute load of 244 and 103 MB free, SimLaunchHost.arm64 crashed at 10:16:27,
    # and the next launch found the device shut down. Its annotations and its log's crash list, as GitHub gave them.
    fell = [exit1, err("a launch failed, so the unfolds after it never ran (4 of 6 begun)"),
            err("the app's launch at 0.12 failed: device: Shutdown; no Gatefold in launchctl; the simulator had shut down")]
    listed = lambda names: "\n".join(
        [f"2026-12-02T10:21:58.1Z {len(names)} crash reports since the job started",
         "2026-12-02T10:21:58.1Z == /Users/runner/Library/Logs/DiagnosticReports"]
        + [f'2026-12-02T10:21:58.1Z {n} | {{"app_name":"{n.split("-2026")[0]}","timestamp":"2026-12-02 10:16:27.00 +0000"}}'
           for n in names]
        + ["2026-12-02T10:21:58.1Z == /Users/runner/Library/Developer/CoreSimulator/Devices/A3CB/data/Library/Logs/CrashReporter",
           "2026-12-02T10:21:58.1Z (no folder)"]) + "\n"
    seen = ["activitysharingd-2026-12-02-101628.000.ips", "AppIntentsLiveEntityService-2026-12-02-101247.ips",
            "AppIntentsLiveEntityService-2026-12-02-101257.ips", "assistantd-2026-12-02-1012323.ips",
            "chronod-2026-12-02-101232.0003.ips", "financed-2026-12-02-1012323.ips", "maild-2026-12-02-101233.ips",
            "ScreenTimeSettingsAgent-2026-12-02-101628.ips", "SimLaunchHost.arm64-2026-12-02-101627.ips",
            "siriknowledged-2026-12-02-1012323.ips"]
    try:
        check(fell_over(fell), "0.12 at 0c8349bf: shut down after 4 of 6 unfolds began, and nothing else named")
        check(not fell_over(down), "0 of 6 begun is shut_down's, not this")
        check(not fell_over(springboard), "SpringBoard crashed: stays red")
        check(not fell_over([exit1, fell[1], err(fell[2]["message"] + "; the simulator's system shell (SpringBoard) crashed")]),
              "shut down with SpringBoard crashed too: stays red")
        check(not fell_over(fell + [assertion]) and not fell_over(fell + [err("press Open stalled twice")]),
              "another error beside it: stays red")
        check(not fell_over(fell[:2]), "no shutdown named: stays red")
        # Main's run 46964257648, 0.66 at d6ee738a: the app gone after the early unfold, SimLaunchHost crashed under
        # it, and the step's capped screenshot and alive check name it (scripts/unfold-verdicts.sh gone).
        under = [exit1, err("the simulator's launch host (SimLaunchHost) crashed under the app after the early unfold "
                            "at 0.66, so the unfolds after it never ran (5 of 6 begun)")]
        check(fell_over(under), "0.66 at d6ee738a: the launch host crashed under the app after 5 of 6 unfolds began")
        # Main's run 47137841934, 0.47 at de61ec46 (job 144404461385): `gone` looked at 16:30:44 and saw no crash
        # report, so it named the app; SimLaunchHost's report (SIGBUS, KERN_MEMORY_ERROR) is stamped 16:30:46, and the
        # job's crash step listed it 31 s later. The app gone is judged by that later list (host_crashed), not `gone`'s.
        gone = [exit1, err("the app was gone after the early unfold at 0.47, so the unfolds after it never ran (5 of 6 "
                           "begun)")]
        check(fell_over(gone), "0.47 at de61ec46: the app gone after 5 of 6 unfolds began, its crash list decides")
        check(host_crashed(listed(seen[:-2] + ["SimLaunchHost.arm64-2026-12-03-163046.ips"])),
              "0.47's list: SimLaunchHost crashed after `gone` looked, and Gatefold didn't")
        check(not fell_over([exit1, err("the app was gone after the early unfold at 0.47, so the unfolds after it never "
                                        "ran (0 of 6 begun)")]), "the app gone before any unfold began: stays red")
        check(not fell_over(gone + [assertion]) and not fell_over(gone + under[1:]), "another error beside it: stays red")
        check(not fell_over(under + [assertion]) and not fell_over(under + [err("press Open stalled twice")]),
              "another error beside it: stays red")
        check(not fell_over(under + [fell[2]]), "two causes named: stays red")
        check(host_crashed(listed(seen)), "its crash list: SimLaunchHost crashed and Gatefold didn't")
        check(not host_crashed(listed(seen + ["Gatefold-2026-12-02-101630.ips"])), "a Gatefold crash report too: stays red")
        check(not host_crashed(listed(seen + ["SpringBoard-2026-12-02-101630.ips"])), "a SpringBoard crash report too: stays red")
        check(not host_crashed(listed([n for n in seen if not n.startswith("SimLaunchHost")])),
              "no SimLaunchHost report: stays red, whatever else crashed")
        cut = listed(seen).replace("10 crash reports", "70 crash reports")
        check(not host_crashed(cut), "a list cut short (head -60) could hide a Gatefold report: stays red")
        check(not host_crashed(None) and not host_crashed(""), "a log GitHub won't give: stays red")
        h = lambda p, v: {**u(p, "failure"), "host_crashed": v}
        r = classify([h("0.12", True), u("0.31", "success")], groups)
        check(r == ({"unfold": "bad"}, ["0.12"]), f"a place whose launch host crashed is retried, bad until it passes: {r}")
        r = classify([h("0.12", True), j("Retry (0.12) / Place", "success")], groups)
        check(r == ({"unfold": "ok"}, ["0.12"]), f"one that passed its retry is ok: {r}")
        r = classify([h("0.12", True), {**j("Retry (0.12) / Place", "failure"), "host_crashed": True}], groups)
        check(r[0] == {"unfold": "bad"}, "a retry whose host crashed too is bad: one retry only")
        r = classify([{**t("Duo", "a", "failure"), "host_crashed": True}], prefixes, "duo")
        check(r[1] == [], "the rule is a place's: a shard's failure isn't read for it")
        src = open(os.path.abspath(__file__)).read()
        check('j["host_crashed"] = fell_over(annotations) and host_crashed(gh_log(j["id"], HOST_LOG_UNREAD))' in src,
              "gh_jobs reads a place's log only when its annotations show it fell over")
        check("the simulator's launch host crashed under it" in src, "the plan says why it retries one")
    except NameError as err_:
        check(False, f"a place whose simulator's launch host crashed is retried: {err_}")
    r = classify([u("0.12", "cancelled"), j("Retry (0.12) / Place", "cancelled")], groups)
    check(r[0] == {"unfold": "bad"}, "a retry that was cancelled too is bad")
    r = classify([u("0.12", "success"), u("0.31", "success")], groups)
    check(r == ({"unfold": "ok"}, []), "every place passed")
    # A place whose log stream died twice, or wouldn't restart (scripts/unfold-stream.sh): its unfolds can't be judged,
    # so it is a runner fault, retried once on a fresh runner. Main's run 46657121020 at 141f5565 failed "Unfold at 0.83"
    # (job 142687060666) "no unfold reached a spread (5 of 5 begun)" with the app at a spread: simctl's log stream had
    # aborted ("Invalid parameter not satisfying: devicePair") and nothing retried it. The words are
    # scripts/unfold-verdicts.sh's own, from the fault scripts/unfold-stream.sh writes.
    lost_log = log_lost
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "marks.log"), "w") as f:
            f.write("UNFOLD place 0.83 round 1\nUNFOLD place 0.83 round 2\n")
        with open(os.path.join(d, "stream.fault"), "w") as f:
            f.write("the app's log stream died a second time (simctl abort: Invalid parameter not satisfying: devicePair)\n")
        said = subprocess.run(["bash", verdicts, "verdicts", d, "6", "0", "0", "0"], capture_output=True, text=True).stdout
        died = [err(line[len("::error::"):]) for line in said.splitlines() if line.startswith("::error::")]
    check(len(died) == 1 and "simctl abort" in died[0]["message"] and "devicePair" in died[0]["message"],
          f"scripts/unfold-verdicts.sh names the stream's fault with its signature: {died}")
    check(lost_log([exit1] + died), f"0.83 at 141f5565, its log stream dead twice: a runner fault: {died}")
    nostart = err("the app's log stream died at its start (simctl abort: Invalid parameter not satisfying: devicePair), "
                  "so the unfolds after it were never judged (0 of 6 begun)")
    norestart = err("the app's log stream died (simctl abort: Invalid parameter not satisfying: devicePair) and didn't "
                    "restart (simctl exit 1: no message), so the unfolds after it were never judged (1 of 6 begun)")
    check(lost_log([exit1, nostart]) and lost_log([exit1, norestart]), "one that never started, or didn't restart: a runner fault")
    check(not lost_log([exit1] + died + [assertion]), "an assertion beside it: not retried")
    check(not lost_log([exit1] + died + [err("press Open stalled twice")]), "another error beside it: not retried")
    check(not lost_log([exit1, err("a posture change lost the reader's words")]), "the app's own failure: not retried")
    check(not lost_log([exit1, err("no unfold reached a spread (5 of 5 begun)")]), "no spread, the stream alive: not retried")
    check(not lost_log(down), "a shut-down simulator's words: not this")
    ll = lambda p, v: {**u(p, "failure"), "log_lost": v}
    r = classify([ll("0.83", True), u("0.31", "success")], groups)
    check(r == ({"unfold": "bad"}, ["0.83"]), f"a place whose log stream died is planned for retry, bad until it passes: {r}")
    r = classify([ll("0.83", True), j("Retry (0.83) / Place", "success")], groups)
    check(r == ({"unfold": "ok"}, ["0.83"]), f"one that passed its retry is ok: {r}")
    r = classify([ll("0.83", True), {**j("Retry (0.83) / Place", "failure"), "log_lost": True}], groups)
    check(r[0] == {"unfold": "bad"}, "a retry whose stream died too is bad: one retry only")
    r = classify([{**t("Duo", "a", "failure"), "log_lost": True}], prefixes, "duo")
    check(r[1] == [], "the rule is a place's: a shard's failure isn't read for it")
    # A place whose DeviceHub lost a control this place had pressed before: DeviceHub's or the runner's doing, retried
    # once. Main's run 47040260751, 0.31 (job 144040931322): Open answered 0 four times, then at the early unfold
    # DeviceHub had no "Open" control, 5 of 6 unfolds begun, and nothing retried it. The words are
    # scripts/unfold-verdicts.sh's own, from its `press` record of the controls this place pressed.
    hub_gone = hub_lost
    with tempfile.TemporaryDirectory() as d:
        for status, control in [("0", "Closed"), ("0", "Open"), ("0", "Closed"), ("0", "Open"), ("0", "Closed"), ("2", "Open")]:
            subprocess.run(["bash", verdicts, "press", status, control, d], capture_output=True, text=True)
        with open(os.path.join(d, "marks.log"), "w") as f:
            f.write("".join(f"mark {i}\n" for i in range(5)))
        said = subprocess.run(["bash", verdicts, "verdicts", d, "6", "0", "0", "0"], capture_output=True, text=True).stdout
        lost_hub = [err(line[len("::error::"):]) for line in said.splitlines() if line.startswith("::error::")]
    check(len(lost_hub) == 1 and 'lost its "Open" control' in lost_hub[0]["message"], f"0.31's verdict names the lost control: {lost_hub}")
    check(hub_gone([exit1, err('press Open: DeviceHub lost its "Open" control, which this place had pressed before')] + lost_hub),
          f"0.31 at d03d8590, a control it had pressed then lost: a runner fault: {lost_hub}")
    # Job 144040931322's own words, from before the press record: DeviceHub has no such control. Without the record that
    # it was there, it could be our own tooling looking for the wrong thing, so it stays red.
    never = [err('press Open: DeviceHub has no "Open" control'),
             err('press Open: DeviceHub has no "Open" control, so the unfolds after it never ran (5 of 6 begun)')]
    check(not hub_gone([exit1] + never), "a control never pressed before: not retried")
    check(not hub_gone([exit1] + lost_hub + [assertion]), "an assertion beside it: not retried")
    check(not hub_gone([exit1] + lost_hub + [err("press Open stalled twice")]), "another error beside it: not retried")
    hl = lambda p, v: {**u(p, "failure"), "hub_lost": v}
    r = classify([hl("0.31", True), u("0.12", "success")], groups)
    check(r == ({"unfold": "bad"}, ["0.31"]), f"a place whose DeviceHub lost a control is planned for retry: {r}")
    r = classify([hl("0.31", True), {**j("Retry (0.31) / Place", "failure"), "hub_lost": True}], groups)
    check(r[0] == {"unfold": "bad"}, "a retry that lost it too is bad: one retry only")
    r = classify([{**t("Duo", "a", "failure"), "hub_lost": True}], prefixes, "duo")
    check(r[1] == [], "the rule is a place's: a shard's failure isn't read for it")
    # A shard whose app log stream gave nothing while its tests ran (scripts/ci-app-log.sh --check): its proof can't be
    # read, so it is the runner's fault, retried once. Run 46871562341's ipad-place-rest (job 143426904527) passed 9
    # tests with reader.log, place.log and rb.log empty, and nothing said so. The words are ci-app-log.sh's own.
    with tempfile.TemporaryDirectory() as d:
        open(os.path.join(d, "reader.log"), "w").close()
        with open(os.path.join(d, "ui.log"), "w") as f:
            f.write("\t Executed 9 tests, with 0 failures (0 unexpected) in 1880.881 (1880.914) seconds\n")
        with open(os.path.join(d, "app-log.err"), "w") as f:
            f.write("11:39:47 the app's log stream started\n12:14:43 the app's log stream closed with the step, after 0 restarts\n")
        said = subprocess.run(["sh", os.path.join(HERE, "ci-app-log.sh"), "--check", d], capture_output=True, text=True).stdout
        empty = [err(line[len("::error::"):]) for line in said.splitlines() if line.startswith("::error::")]
    check(len(empty) == 1 and "9 tests ran" in empty[0]["message"], f"scripts/ci-app-log.sh names an empty reader.log: {empty}")
    check(log_empty([exit1] + empty), f"ipad-place-rest in 46871562341, its log empty after 9 tests: a runner fault: {empty}")
    check(not log_empty([exit1] + empty + [assertion]), "an assertion beside it: not retried")
    check(not log_empty([exit1] + empty + [failed_case]), "a failed test case beside it: not retried")
    check(not log_empty([exit1]), "an exit code alone: not this")
    check(not log_empty(died + [exit1]), "a place's dead stream: not this")
    le = lambda s, v: {**t("iPad place", s, "failure"), "log_empty": v}
    r = classify([le("ipad-place-rest", True)], prefixes, "ipad-place")
    check(r[1] == ["ipad-place-rest"], f"a shard whose log was empty is planned for retry: {r}")
    r = classify([le("ipad-place-rest", True), {**j("Retry (ipad-place-rest) / Tests", "failure"), "log_empty": True}],
                 prefixes, "ipad-place")
    check(r[0]["ipad-place"] == "bad", f"a retry whose log was empty too is bad: one retry only: {r}")
    r = classify([{**u("0.83", "failure"), "log_empty": True}], groups)
    check(r[1] == [], "the rule is a shard's: a place's failure isn't read for it")
    # A shard whose simulator lost its device (scripts/ci-app-log.sh --check): main's run 47094027092 at c51dce5b,
    # ipad-place-scroll-stalled (job 144215829933). Its tests crawled (782 s and 798 s), two failed, the app wouldn't
    # terminate, and the app log stream died with simctl's "Bad or unknown session" for the device. Once CoreSimulator
    # has lost the device nothing the shard reported can be trusted, its failures included, so it is retried once,
    # whatever else failed. These are that job's annotations as GitHub gave them, with the check's own words beside them.
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "reader.log"), "w") as f:
            f.write("open: page 1\n")
        with open(os.path.join(d, "ui.log"), "w") as f:
            f.write("\t Executed 3 tests, with 2 failures (0 unexpected) in 1880.881 (1880.914) seconds\n")
        with open(os.path.join(d, "app-log.err"), "w") as f:
            f.write("12:43:11 the app's log stream died (simctl signal 21: \tBad or unknown session: "
                    "com.apple.CoreSimulator.SimDevice.E0F7045D-4422-4022-AB1F-53DE03C586BA) after 3 restarts; no more\n")
        said = subprocess.run(["sh", os.path.join(HERE, "ci-app-log.sh"), "--check", d], capture_output=True, text=True).stdout
        gone = [err(line[len("::error::"):]) for line in said.splitlines() if line.startswith("::error::")]
    check(len(gone) == 1 and "Bad or unknown session" in gone[0]["message"], f"scripts/ci-app-log.sh names a lost device: {gone}")
    terminate = {"annotation_level": "failure", "title": "NavigationPlaceUITests/testScrolledAfterASwitchToScrollWhoseScriptStalledKeepsWhereHeScrolled()",
                 "message": "Failed to terminate bot.ouro.gatefold:23577: Failed to terminate bot.ouro.gatefold:0"}
    not_nil = {"annotation_level": "failure", "title": "NavigationPlaceUITests/testScrolledAfterAStalledSwitchToScrollKeepsWhereHeScrolled()",
               "message": "XCTAssertNotNil failed (text withheld)"}
    exit65 = {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 65."}
    check(not sim_lost([terminate, not_nil, exit65]), "job 144215829933 as it was, with no note of the lost device: not this")
    check(sim_lost([terminate, not_nil, exit65] + gone + [exit1]),
          f"job 144215829933 with the check's note: a runner fault, its failures included: {gone}")
    check(sim_lost(gone + [exit1]), "the note alone, its tests green: retried too")
    check(not sim_lost([not_nil, exit65] + empty + [exit1]), "an empty reader.log is log_empty's, not this")
    sl = lambda s, v: {**t("iPad place", s, "failure"), "sim_lost": v}
    r = classify([sl("ipad-place-scroll-stalled", True)], prefixes, "ipad-place")
    check(r[1] == ["ipad-place-scroll-stalled"], f"a shard whose simulator lost its device is planned for retry: {r}")
    # Main's run 47398537204, ipad-reviewer-reopen (job 145292383707): its annotations as they were.
    reopen = "ReviewerChecksUITests/testEveryReopenReturnsTheSameWords()"
    ax = [{"annotation_level": "failure", "title": reopen, "message": "bot.ouro.gatefold crashed"},
          {"annotation_level": "failure", "title": reopen, "message": "Failed to get matching snapshot: Lost connection to the "
           "application (pid 20162). (Underlying Error: Couldn\u2019t communicate with a helper application.)"},
          exit1,
          {"annotation_level": "failure", "title": "The runner", "message": "Gatefold-2026-12-04-201053.ips: Apple's "
           "accessibility code (AXBinaryMonitor) crashed on its own queue, with no app frame. Apple's accessibility code "
           "crashed, not the app; rerun it (gatefold#695)."},
          exit65]
    check(ax_crashed(ax), "job 145292383707: Apple's accessibility crash, the lost app and exit codes: retried")
    check(not ax_crashed(ax + [not_nil]), "an assertion beside the accessibility crash keeps it red")
    check(not ax_crashed(ax[:2] + [exit65]), "the app crashed with no accessibility line: the app's own, red")
    check(not ax_crashed([exit65]), "an exit code alone: not this")
    # Main's App run 47667449232, duo-sheets (job 146160977811): its annotations as they were.
    sheets = "SheetDismissPlaceUITests/testClosingContentsAfterScrollingKeepsThePage()"
    lost = [{"annotation_level": "failure", "title": sheets,
             "message": "Failed to get list of active applications: Accessibility error Unknown kAXError (text withheld)"},
            exit65]
    check(ax_lost(lost), "job 146160977811: XCUITest's lost accessibility connection and an exit code: retried")
    check(ax_lost(lost + [{"annotation_level": "failure", "title": "", "message": "Testing was canceled"}]),
          "...with the result bundle's \"Testing was canceled\": retried")
    check(not ax_lost(lost + [not_nil]), "an assertion beside the lost connection keeps it red")
    check(not ax_lost(lost + [ax[0]]), "...or the app's crash beside it: red")
    check(not ax_lost([exit65]), "an exit code alone: not this")
    check(not ax_lost([{**lost[0], "annotation_level": "warning"}, exit65]), "the words only as a warning: not this")
    check(not ax_lost([{**lost[0], "message": "XCTAssertTrue failed: Failed to get list of active applications: "
                        "Accessibility error"}, exit65]), "the words inside an assertion's message: not this")
    check(not ax_crashed(lost) and not ax_lost(ax), "Apple's accessibility crash and a lost connection are told apart")
    r = classify([{**t("Duo", "duo-sheets", "failure"), "ax_lost": True}], prefixes, "duo")
    check(r[1] == ["duo-sheets"], f"a shard whose XCUITest lost its accessibility connection is planned for retry: {r}")
    r = classify([{**t("Duo", "duo-sheets", "failure"), "ax_lost": True},
                  {**j("Retry (duo-sheets) / Tests", "failure"), "ax_lost": True}], prefixes, "duo")
    check(r[0]["duo"] == "bad", f"a retry that lost it again is bad: one retry only: {r}")
    r = classify([{**t("iPad reviewer", "ipad-reviewer-reopen", "failure"), "ax_crashed": True}], prefixes, "ipad-reviewer")
    check(r[1] == ["ipad-reviewer-reopen"], f"a shard Apple's accessibility code crashed is planned for retry: {r}")
    r = classify([sl("ipad-place-scroll-stalled", True),
                  {**j("Retry (ipad-place-scroll-stalled) / Tests", "failure"), "sim_lost": True}], prefixes, "ipad-place")
    check(r[0]["ipad-place"] == "bad", f"a retry that lost its device too is bad: one retry only: {r}")
    r = classify([{**u("0.83", "failure"), "sim_lost": True}], groups)
    check(r[1] == [], "the rule is a shard's: a place's failure isn't read for it")
    # A retried shard's first-try failures stay in the run summary, marked as under a lost device: a real flake that
    # shared a run with a lost device is counted, not erased by the retry's pass.
    fails = test_failures([terminate, not_nil, exit65] + gone + [exit1])
    check(fails == ["NavigationPlaceUITests/testScrolledAfterASwitchToScrollWhoseScriptStalledKeepsWhereHeScrolled(): "
                    "Failed to terminate bot.ouro.gatefold:23577: Failed to terminate bot.ouro.gatefold:0",
                    "NavigationPlaceUITests/testScrolledAfterAStalledSwitchToScrollKeepsWhereHeScrolled(): "
                    "XCTAssertNotNil failed (text withheld)"],
          f"job 144215829933's test failures, without exit codes or the lost device's own line: {fails}")
    first_try = {**sl("ipad-place-scroll-stalled", True), "id": 144215829933, "test_failures": fails}
    retry_ok = j("Retry (ipad-place-scroll-stalled) / Tests", "success")
    listed = under_lost_device([first_try, retry_ok], prefixes, "ipad-place")
    check(len(listed) == 2 and all(line.startswith("ipad-place-scroll-stalled (job 144215829933), under a lost device "
                                                   "(its retry passed): NavigationPlaceUITests/") for line in listed),
          f"a retried shard's first-try failures are listed under a lost device: {listed}")
    check(under_lost_device([first_try, retry_ok], prefixes, "duo") == [], "only its own group's")
    check(under_lost_device([{**first_try, "sim_lost": False}, retry_ok], prefixes, "ipad-place") == [],
          "a shard that didn't lose its device isn't listed here")
    red_retry = j("Retry (ipad-place-scroll-stalled) / Tests", "failure")
    check(all("(its retry: failure)" in line for line in under_lost_device([first_try, red_retry], prefixes, "ipad-place")),
          "a retry that failed too says so")
    judges = re.findall(r"^  retry-verdict-([\w-]+):\n((?:    .*\n|\s*\n)+?)(?=^  \S)", text, re.M)
    check(len(judges) >= 5 and all(re.search(rf"^          GROUP: {g}$", body, re.M) for g, body in judges),
          f"each verdict job names its group, so it lists only its own shards: {[g for g, _ in judges]}")
    # A job whose runner dropped: main's Real unfold run 46419964540 at 5b2df8b6, "Unfold at 0.12" (job 141865828626),
    # whose one annotation this is, as GitHub gave it. It counts as failed, not cancelled, so it wasn't retried, and
    # rerun-runner skips a run a newer push replaced. A runner starved of memory can drop this way.
    dropped = [{"annotation_level": "failure", "title": "", "message": "The hosted runner lost communication with the "
                "server. Anything in your workflow that terminates the runner process, starves it for CPU/Memory, or "
                "blocks its network access can cause this error."}]
    check(lost_runner(dropped), "0.12's annotation: its runner was lost")
    check(not lost_runner(unbooted) and not lost_runner(loading + [mark]), "no app code ran, or a starved runner: not lost")
    check(not lost_runner(dropped + [assertion]), "an assertion beside it: a test failed before the drop, so not retried")
    check(not lost_runner(dropped + [failed_case]), "a failed test case beside it: not retried")
    lr = lambda name, extra={}: {**j(name, "failure"), "lost_runner": True, **extra}
    r = classify([lr("Unfold at 0.12 / Place"), u("0.31", "success")], groups)
    check(r == ({"unfold": "bad"}, ["0.12"]), f"a place whose runner was lost is retried, bad until it passes: {r}")
    r = classify([lr("Unfold at 0.12 / Place"), j("Retry (0.12) / Place", "success")], groups)
    check(r == ({"unfold": "ok"}, ["0.12"]), f"one that passed its retry is ok: {r}")
    r = classify([lr("Unfold at 0.12 / Place"), lr("Retry (0.12) / Place")], groups)
    check(r[0] == {"unfold": "bad"}, "a retry that lost its runner again is bad: one retry only")
    r = classify([lr("Duo shard (d) / Tests"), j("Retry (d) / Tests", "success")], prefixes, "duo")
    check(r == ({k: "ok" for k in prefixes}, ["d"]), f"an App shard whose runner was lost is retried: {r}")
    r = classify([lr("Duo shard (d) / Tests", {"failed_test": True}), j("Retry (d) / Tests", "success")], prefixes, "duo")
    check(r[0]["duo"] == "bad" and r[1] == [], f"one whose log shows a failed test is bad and never retried: {r}")
    run = [lr("Unfold at 0.12 / Place"), lr("Retry (0.12) / Place"), lr("Build for testing"), u("0.31", "failure"),
           {**j("Duo shard (d) / Tests", "failure"), "lost_runner": False}]
    check(lost_jobs(run) == ["Unfold at 0.12 / Place", "Retry (0.12) / Place", "Build for testing"],
          f"each job that lost its runner is counted, first tries, retries and builds: {lost_jobs(run)}")
    # A shard whose runner couldn't reach GitHub's artifact service: main's App run 46831022123 at daaffe45,
    # duo-pagenumber (job 143287943571). Both tries to download the build failed on a DNS lookup, so no test ran, and the
    # plan said "Shards to retry in duo: none". Its annotations, as GitHub gave them.
    hint = ("\nIf you are using self-hosted runners, please make sure your runner has access to all GitHub endpoints: "
            "https://docs.github.com/en/actions/hosting-your-own-runners/managing-self-hosted-runners/"
            "about-self-hosted-runners#communication-between-self-hosted-runners-and-github")
    listing = {"annotation_level": "failure", "title": "",
               "message": "Unable to download artifact(s): Failed to ListArtifacts: Unable to make request: ENOTFOUND" + hint}
    offline = [{"annotation_level": "warning", "title": "", "message": "No files were found with the provided path: "
                "/Users/runner/work/_temp/ui.xcresult. No artifacts will be uploaded."},
               {"annotation_level": "failure", "title": "", "message": "Failed to CreateArtifact: Unable to make request: ENOTFOUND" + hint},
               listing, listing]
    exit65 = {"annotation_level": "failure", "title": "", "message": "Process completed with exit code 65."}
    try:
        check(unreachable(offline), "duo-pagenumber's annotations: its runner couldn't reach GitHub")
        check(not unreachable(offline + [exit65]), "a step of ours that failed beside it: a test may have failed, so not retried")
        check(not unreachable(offline + [assertion]), "an assertion beside it: not retried")
        check(not unreachable(offline + [failed_case]), "a failed test case beside it: not retried")
        check(not unreachable(offline[:1]) and not unreachable([]), "no error at all: not this")
        missing = {"annotation_level": "failure", "title": "",
                   "message": "Unable to download artifact(s): Artifact not found for name: gatefold-tests-abc"}
        check(not unreachable([missing]), "an artifact that isn't there: the build's, not the network's, so not retried")
        check(not unreachable(dropped) and not unreachable(unbooted), "a lost runner or no app code: their own rules")
        un = lambda name: {**j(name, "failure"), "unreachable": True}
        r = classify([un("Duo shard (duo-pagenumber) / Tests"), t("Duo", "duo-contents", "success")], prefixes, "duo")
        check(r[1] == ["duo-pagenumber"] and r[0]["duo"] == "bad", f"a shard that couldn't reach GitHub is retried, bad until it passes: {r}")
        r = classify([un("Duo shard (duo-pagenumber) / Tests"), j("Retry (duo-pagenumber) / Tests", "success")], prefixes, "duo")
        check(r == ({k: "ok" for k in prefixes}, ["duo-pagenumber"]), f"one that passed its retry is ok: {r}")
        r = classify([un("Duo shard (duo-pagenumber) / Tests"), un("Retry (duo-pagenumber) / Tests")], prefixes, "duo")
        check(r[0]["duo"] == "bad", "a retry that couldn't reach GitHub either is bad: one retry only")
        r = classify([{**j("Unfold at 0.12 / Place", "failure"), "unreachable": True}], groups)
        check(r == ({"unfold": "bad"}, ["0.12"]), f"so is a Real unfold place: {r}")
        src = open(os.path.abspath(__file__)).read()
        check('j["unreachable"] = unreachable(annotations)' in src, "gh_jobs reads it from every failed job's annotations")
        check('"its runner couldn\'t reach GitHub"' in src, "the plan says why it retries one")
    except NameError as err:
        check(False, f"a shard whose runner couldn't reach GitHub is retried: {err}")
    # App's proof job: judged by its needs, the required checks, never by the shard jobs under them.
    green = {n: "success" for n in PROOF_NEEDS}
    r = classify([t("iPad place", "a", "cancelled"), j("Retry (a) / Tests", "success")], prefixes)[0]
    gate = "success" if r["ipad-place"] == "ok" else "failure"  # each gate: shards success, or cancelled and retried ok
    check(proof_ok({**green, "ipad-place-gate": gate})[0], "a cancelled shard that passed its retry: the proof is green")
    check(not proof_ok({**green, "duo-gate": "failure"})[0], "a failed gate: the proof is red")
    check(not proof_ok({**green, "ipad-taps-gate": "skipped"})[0], "a skipped gate: the proof is red")
    check(not proof_ok({**green, "app": "cancelled"})[0], "a cancelled check: the proof is red")
    check(not proof_ok({k: v for k, v in green.items() if k != "core"})[0], "a missing check: the proof is red")
    # Unit tests' retry: fires only on a launch the machine failed before any test started, and a passed retry passes
    # the gate. Each break below must be caught.
    check(unit_retry_problems(text) == [], f"Unit tests' retry is wired: {unit_retry_problems(text)}")
    breaks = {
        "a retry on any failure": text.replace(UNIT_RETRY_IF, "${{ !cancelled() && needs.unit.result == 'failure' }}"),
        "a gate that ignores the retry": text.replace(UNIT_GATE, "UNIT: ${{ needs.unit.result }}"),
        "launch on any failure": text.replace('if why=$(python3 -I scripts/ci-bootstrap.py why "$RUNNER_TEMP/unit.log"); then\n            echo "launch=true" >> "$GITHUB_OUTPUT"',
                                              'echo "launch=true" >> "$GITHUB_OUTPUT"\n          if why=$(python3 -I scripts/ci-bootstrap.py why "$RUNNER_TEMP/unit.log"); then'),
        "a stop with a failed test retried": text.replace('elif stopped=$(python3 -I scripts/ci-bootstrap.py stopped "$RUNNER_TEMP/unit.log"); then',
                                                           'elif grep -q "Still running" "$RUNNER_TEMP/unit.log"; then'),
        "a retry with steps of its own": text.replace("    steps: *unit-steps", "    steps:\n      - run: true"),
        "no retry at all": re.sub(r"^  unit-retry:\n(?:(?:    .*|\s*)\n)+?(?=^  \S)", "", text, flags=re.M),
    }
    for what, broken in breaks.items():
        check(broken != text and unit_retry_problems(broken), f"{what} is caught")
    # The required check `Build and unit-test the app`, run as written on #733's pull request run 46262271049: it changed
    # app and unit-test code, the unit tests were skipped, and the gate must not pass.
    code, out, env = app_gate(text, RUN_733, RUN_733_CHANGES, "pull_request")
    check(code != 0, f"#733's run: unit tests skipped on a pull request that changes app code, the gate is red: {env} {out.strip()}")
    check(job_runs(text, "unit", {}, RUN_733_CHANGES, "pull_request"), "#733's run: the unit tests run on a pull request that changes app code")
    check(build_uploads(text, RUN_733_CHANGES, "pull_request"), "#733's run: Build for testing uploads the build its unit tests download")
    check(not build_uploads(text, RUN_733_CHANGES, "merge_group"), "the merge queue's build uploads nothing")
    check(build_uploads(text, {"app": "true", "native": "true"}, "push"), "main's build uploads the build")
    green = {"build": "success", "release": "skipped", "unit": "success", "unit-retry": "skipped"}
    code, out, env = app_gate(text, green, RUN_733_CHANGES, "pull_request")
    check(code == 0, f"a pull request whose app compiled and unit tests passed: the gate is green: {env} {out.strip()}")
    fails = {"unit": "failure", "unit-retry": "skipped"}, {"unit": "failure", "unit-retry": "failure"}, {"unit": "cancelled"}
    for r in fails:
        code, out, env = app_gate(text, green | r, RUN_733_CHANGES, "pull_request")
        check(code != 0, f"a pull request whose unit tests didn't pass ({r}): the gate is red: {out.strip()}")
    code, out, env = app_gate(text, green | {"unit": "failure", "unit-retry": "success"}, RUN_733_CHANGES, "pull_request")
    check(code == 0, f"a pull request whose unit tests passed on their one retry: the gate is green: {out.strip()}")
    code, out, env = app_gate(text, green | {"build": "failure"}, RUN_733_CHANGES, "pull_request")
    check(code != 0, "a pull request that doesn't compile: the gate is red")
    docs = {"app": "true", "native": "false", "compile": "false", "proven": ""}
    skipped = {"build": "skipped", "release": "skipped", "unit": "skipped", "unit-retry": "skipped"}
    code, out, env = app_gate(text, skipped, docs, "pull_request")
    check(code == 0, f"a pull request the build never reads (scripts, docs): the gate is green: {out.strip()}")
    check(not job_runs(text, "unit", {}, docs, "pull_request"), "...and runs no unit tests")
    md = {"app": "false", "native": "false", "compile": "true", "proven": ""}  # e.g. Gatefold/Notes.md alone
    code, out, env = app_gate(text, skipped, md, "pull_request")
    check(code == 0 and not job_runs(text, "unit", {}, md, "pull_request"), f"a Markdown-only pull request: green, no tests: {out.strip()}")
    # The merge queue only compiles: the pull request's own run tested its merge with main, and main tests it again.
    check(not job_runs(text, "unit", {}, RUN_733_CHANGES, "merge_group"), "the merge queue runs no unit tests")
    code, out, env = app_gate(text, RUN_733 | {"unit": "skipped"}, RUN_733_CHANGES, "merge_group")
    check(code == 0, f"the merge queue's gate is green when the build compiled: {out.strip()}")
    main = {"app": "true", "native": "true", "compile": "", "proven": ""}
    check(job_runs(text, "unit", {}, main, "push"), "main runs the unit tests")
    code, out, env = app_gate(text, {"build": "success", "release": "success", "unit": "skipped", "unit-retry": "skipped"}, main, "push")
    check(code != 0, f"main with its unit tests skipped: the gate is red: {out.strip()}")
    # A canary pull request (CI only, not how a shard runs) runs the Release build and the unit tests only when the
    # change reaches them: `changes` says `release`/`unit` false, and the gate takes the skip as theirs to judge on main.
    canary = {"app": "true", "native": "true", "compile": "true", "proven": "", "unit": "false", "release": "false"}
    built = {"build": "success", "release": "skipped", "unit": "skipped", "unit-retry": "skipped"}
    code, out, env = app_gate(text, built, canary, "pull_request")
    check(code == 0 and "runs on main" in out, f"a canary that reaches neither: green, saying so: {env} {out.strip()}")
    check(not job_runs(text, "unit", {}, canary, "pull_request") and not job_runs(text, "release", {}, canary, "pull_request"),
          "...and runs neither")
    reached = {**canary, "unit": ""}
    check(job_runs(text, "unit", {}, reached, "pull_request"), "a canary that reaches the unit tests runs them")
    code, out, env = app_gate(text, built, reached, "pull_request")
    check(code != 0, f"...and a skip of them there is red: {out.strip()}")
    code, out, env = app_gate(text, built | {"unit": "success"}, {**canary, "release": ""}, "pull_request")
    check(code != 0, f"a canary that reaches the Release build, skipped: red: {out.strip()}")
    code, out, env = app_gate(text, built, canary, "push")
    check(code != 0, f"`unit`/`release` false lets no skip pass on main: {out.strip()}")
    # Real unfold, App's own since 32ca994a's Real unfold run was replaced while it waited and TestFlight never published
    # it: it unfolds on main pushes that touch the reader and on demand, never on a pull request or in the merge queue,
    # and its gate is red unless every place passed (or passed its retry). A failed `changes` (no `reader`) unfolds.
    reader = {**main, "reader": "true"}
    for event in ("pull_request", "merge_group"):
        check(not job_runs(text, "unfold", {}, {**RUN_733_CHANGES, "reader": ""}, event), f"no unfold on {event}")
        code, out, env = app_gate(text, {"build": "success", "unfold": "skipped"}, RUN_733_CHANGES, event, "real-unfold")
        check(code == 0 and "run on main" in out, f"Real unfold reports green on {event} by saying so: {out.strip()}")
    for event in ("push", "workflow_dispatch"):
        check(job_runs(text, "unfold", {}, reader, event) and job_runs(text, "build", {}, reader, event), f"{event} unfolds")
    check(not job_runs(text, "unfold", {}, {**main, "reader": "false"}, "push"), "a main push off the reader doesn't unfold")
    check(job_runs(text, "unfold", {}, {}, "push") and job_runs(text, "build", {}, {}, "push"), "a failed `changes` unfolds")
    proven = {**reader, "proven": "true"}
    check(job_runs(text, "build", {}, proven, "push") and job_runs(text, "unfold", {}, proven, "push")
          and not job_runs(text, "unit", {}, proven, "push"),
          "a main push the proof passed still builds and unfolds when it touches the reader (nobody else unfolds)")
    check(not job_runs(text, "build", {}, {**proven, "reader": "false"}, "push"), "a proven push off the reader builds nothing")
    only = {"app": "false", "native": "true", "reader": "true"}
    check(job_runs(text, "build", {}, only, "workflow_dispatch") and not job_runs(text, "core", {}, only, "workflow_dispatch"),
          "an unfold-only dispatch builds and unfolds, and runs nothing else")
    check(build_uploads(text, proven, "push") and build_uploads(text, only, "workflow_dispatch"), "a proven main push and an unfold-only dispatch upload the build the places install")
    verdict = lambda v: {"needs.retry-verdict-unfold.outputs.unfold": v}
    for results, out_, want, what in (
        ({"build": "success", "unfold": "success"}, "", 0, "every place passed"),
        ({"build": "success", "unfold": "failure"}, "ok", 0, "a cancelled place passed its retry"),
        ({"build": "success", "unfold": "failure"}, "bad", 1, "a place failed"),
        ({"build": "success", "unfold": "failure"}, "", 1, "no verdict"),
        ({"build": "failure", "unfold": "failure"}, "", 1, "the build failed"),
        ({"build": "failure", "unfold": "success"}, "", 1, "the build failed, whatever the places say"),
        ({"build": "success", "unfold": "skipped"}, "ok", 1, "the places skipped"),
        ({"build": "skipped", "unfold": "skipped"}, "", 1, "nothing ran on a push that touches the reader"),
    ):
        code, out, env = app_gate(text, results, reader, "push", "real-unfold", verdict(out_))
        check((code == 0) == (want == 0), f"Real unfold on main, {what}: exit {code}, {out.strip()}")
    code, out, env = app_gate(text, {"build": "skipped", "unfold": "skipped"}, {**main, "reader": "false"}, "push", "real-unfold")
    check(code == 0 and "doesn't touch the reader" in out, f"a main push off the reader: green, by saying so: {out.strip()}")
    code, out, env = app_gate(text, {"build": "skipped", "unfold": "skipped"}, {}, "push", "real-unfold")
    check(code != 0, f"a failed `changes` on main never passes Real unfold: {out.strip()}")
    # A CI pull request that gets the full suite runs it in two stages in one run (`changes`' `staged`): the canary
    # (each device's smoke shard, its pull-request list) first, then the five groups only once it passed. The canary
    # needs `changes` alone and the groups [changes, canary], so in a run that isn't staged the canary skips as soon as
    # `changes` ends and the groups' shards start as before: `needs` can't depend on the run, and a group that needed
    # the unit tests would wait some 25 min on every product pull request.
    app_jobs = _shards().jobs(text)

    def needs_of(job):
        m = re.search(r"^    needs: (\[.*\]|\S+)\s*$", "\n".join(app_jobs.get(job, [])), re.M)
        return [n.strip() for n in m.group(1).strip("[]").split(",")] if m else []

    groups = ["ipad-place", "ipad-undo", "ipad-taps", "ipad-reviewer", "duo"]
    check(needs_of("canary") == ["changes"], f"the canary needs `changes` alone: {needs_of('canary')}")
    for g in groups:
        check(needs_of(g) == ["changes", "canary"], f"{g} needs [changes, canary]: {needs_of(g)}")
    staged = {"app": "true", "native": "true", "full": "true", "ci-only": "true", "staged": "true", "proven": ""}
    product = {"app": "true", "native": "true", "full": "false", "staged": "false", "proven": ""}
    check(job_runs(text, "canary", {"changes": "success"}, staged, "pull_request"), "a staged run runs its canary")
    for changes_, event, what in ((product, "pull_request", "a product pull request"), (main, "push", "a main push"),
                                  ({**staged, "staged": "false"}, "pull_request", "a pull request that isn't staged"),
                                  ({}, "pull_request", "a failed `changes`")):
        check(not job_runs(text, "canary", {"changes": "success"}, changes_, event), f"{what} runs no canary")
    for g in groups:
        check(job_runs(text, g, {"canary": "success"}, staged, "pull_request"), f"{g}: a staged run's full suite starts after a green canary")
        for r in ("failure", "cancelled", "skipped"):
            check(not job_runs(text, g, {"canary": r}, staged, "pull_request"), f"{g}: a staged run whose canary ended {r} spends no full suite")
        check(job_runs(text, g, {"canary": "skipped"}, product, "pull_request"), f"{g}: a product pull request's shards run with no canary")
        check(job_runs(text, g, {"canary": "skipped"}, main, "push"), f"{g}: main's shards run with no canary")
    gates = {"ipad-place-gate": "ipad-place", "ipad-undo-gate": "ipad-undo", "ipad-taps-gate": "ipad-taps",
             "ipad-reviewer-gate": "ipad-reviewer", "duo-gate": "duo"}
    for gate, g in gates.items():
        check("canary" in needs_of(gate), f"{gate} reads the canary: {needs_of(gate)}")
        unjudged = {f"needs.retry-verdict-{g}.outputs.{g}": ""}
        for r in ("failure", "cancelled"):
            code, out, env = app_gate(text, {g: "skipped", "canary": r}, staged, "pull_request", gate, unjudged)
            check(code != 0 and "canary" in out, f"{gate}: a staged run whose canary ended {r} is red, naming it: {out.strip()}")
        code, out, env = app_gate(text, {g: "success", "canary": "success"}, staged, "pull_request", gate, unjudged)
        check(code == 0 and "after canary" in out, f"{gate}: a staged run green after its canary says so: {out.strip()}")
        code, out, env = app_gate(text, {g: "success", "canary": "skipped"}, product, "pull_request", gate, unjudged)
        check(code == 0, f"{gate}: a product pull request needs no canary: {out.strip()}")
        code, out, env = app_gate(text, {g: "skipped", "canary": "success"}, staged, "pull_request", gate, unjudged)
        check(code != 0, f"{gate}: a green canary alone never passes the full suite: {out.strip()}")
    # A shard the canary ran whose full list its pull-request list covers reports instead of running twice: `changes`'
    # `shards` (each group's `passed`) carries them in a staged run, from its step `canary`, which runs only then.
    outputs = "\n".join(app_jobs["changes"])
    check(re.search(r"^      shards: \$\{\{ .*\|\| steps\.canary\.outputs\.canaried \}\}$", outputs, re.M) is not None
          and re.search(r"^      canary: \$\{\{ steps\.canary\.outputs\.canary \}\}$", outputs, re.M) is not None,
          "`changes` passes the canary's matrix, and the shards it covered as `shards`")
    check(re.search(r"- id: canary\n(?:        .*\n)*?        if: steps\.diff\.outputs\.staged == 'true'\n", outputs) is not None,
          "...from its step `canary`, only in a staged run")
    # The canary's jobs are no group's shards: a group's verdict reads its own shard of that name, never the canary's.
    r = classify([j("Canary shard (s) / Tests", "success"), j("iPad reviewer shard (s) / Tests", "failure")], {"ipad-reviewer": "iPad reviewer"})
    check(r == ({"ipad-reviewer": "bad"}, []), f"a group's failed shard stays red beside the canary's pass of it: {r}")
    r = classify([j("iPad reviewer shard (s) / Tests", "failure"), j("Canary shard (s) / Tests", "success")], {"ipad-reviewer": "iPad reviewer"})
    check(r == ({"ipad-reviewer": "bad"}, []), f"...whichever GitHub lists first: {r}")
    r = classify([j("Canary shard (s) / Tests", "cancelled")], {"ipad-reviewer": "iPad reviewer"})
    check(r == ({"ipad-reviewer": "ok"}, []), f"a cancelled canary is retried by no group: {r}")
    check("canary" not in app_shards(text)[1], "no group's retry plan takes the canary for a group")
    check(evaluate("a == 'x' && b || 'y'", {"a": "x", "b": "z"}) == "z" and evaluate("!(a == 'x')", {"a": "x"}) is False
          and evaluate("a != 'false' && c", {"a": "", "c": ""}) == "", "the expression evaluator")
    cond, needs, runs = proof_job(text)
    check(cond.startswith("${{ always() && ") and "success()" not in cond and "cancelled()" not in cond,
          f"the proof job runs on always(), so a cancelled job under a gate can't skip it: {cond}")
    check(needs == PROOF_NEEDS, f"the proof job needs exactly the required checks, no shard job: {needs}")
    check(runs, "the proof job judges with `ci-retry.py proof`")
    # One failed API read is tried again, not the plan's end: "Which duo shards to retry" (job 142005842067, #776's run
    # 46418726335) died on its first `gh api` exit 1, so a starved shard it had marked never got its retry.
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        fake = os.path.join(d, "gh")
        with open(fake, "w") as f:
            f.write('#!/bin/sh\nn=$(cat "$0.n" 2>/dev/null || echo 0); echo $((n + 1)) > "$0.n"\n'
                    '[ "$n" -ge "$FAILS" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }\necho \'{"id": 1}\'\n')
        os.chmod(fake, 0o755)
        global GH_WAIT, GH_WAITS
        waits = globals().get("GH_WAITS", ())
        saved, wait, GH_WAIT = (os.environ.get("PATH", ""), os.environ.get("FAILS")), GH_WAIT, 0
        GH_WAITS = (0,) * len(waits)
        os.environ["PATH"], os.environ["FAILS"] = d + os.pathsep + saved[0], "2"
        try:
            got = gh_lines("x", ".")
        except SystemExit:
            got = None
        check(got == [{"id": 1}], f"an API read that failed twice is answered on its third try: {got}")
        # An outage of a few minutes is ridden out, and a longer one is named GitHub's, not the app's: main run
        # 47221616601's three plan and two judge jobs each got HTTP 502 three times, 20 s apart, on
        # `gh api .../runs/47221616601/jobs?filter=latest` from 00:51 to 00:58Z, and failed as a bare exit 1, so the run
        # read red on plumbing alone (job 144725476512) while every test in it had passed or was still running.
        # A job's log too: one read that failed left main run 47534039965's 0.12 red (`LOG_WAITS`).
        global LOG_WAITS
        log_waits, LOG_WAITS = LOG_WAITS, (0,) * len(LOG_WAITS)
        os.remove(fake + ".n")
        got = gh_log(1, "unread")
        check(got == '{"id": 1}\n', f"a job's log that failed twice is read on its third try: {got!r}")
        os.remove(fake + ".n")
        os.environ["FAILS"] = "1000"
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            got = gh_log(1, "its place stays red")
        check(got is None and "couldn't be read in 3 tries, so its place stays red" in out.getvalue(),
              f"a log never read says what that means for its caller: {got!r}, {out.getvalue()!r}")
        # The hosted runners' gh refuses a log with the runner's colour codes unless told to allow them: main run
        # 47623888326's plan read "Unfold at 0.12"'s log three times, got that refusal each time, and left its
        # SimLaunchHost crash red. Its crash list, read, retries the place.
        refusing = os.path.join(d, "refusing")
        os.makedirs(refusing)
        with open(os.path.join(refusing, "gh"), "w") as f:
            f.write('#!/bin/sh\ncase " $* " in *" --allow-escape-sequences "*) ;; *) echo "the response contains terminal '
                    'escape sequences; pass --allow-escape-sequences to output it anyway" >&2; exit 1 ;; esac\n'
                    'printf \'\\033[36;1mecho\\033[0m\\n13 crash reports since the job started\\n\'\n')
        os.chmod(os.path.join(refusing, "gh"), 0o755)
        os.environ["PATH"] = refusing + os.pathsep + saved[0]
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            got = gh_log(146002708030, HOST_LOG_UNREAD)
        check(got is not None and "13 crash reports since the job started" in got and "\x1b[36;1m" in got,
              f"a log with the runner's colour codes is read from a gh that refuses them unless told: {got!r}, {out.getvalue()!r}")
        # Every run reads one of its own logs, and fails loudly when it can't: an empty or unread log is never taken
        # for one with nothing in it.
        ran = [{"id": 7, "name": "Build", "conclusion": "skipped"}, {"id": 8, "name": "Unit tests", "conclusion": "failure"},
               {"id": 9, "name": "What this change touches", "conclusion": "success"}]
        asked = []
        stamped = "\ufeff2026-12-06T07:52:01.1234567Z Current runner version: '2.338.2'\n2026-12-06T07:52:02Z done\n"
        ok, said = logs_readable(ran, lambda i, _: asked.append(i) or stamped)
        check(ok and asked == [9] and "2 lines" in said, f"a run's own log, read: {ok}, {asked}, {said}")
        ok, said = logs_readable(ran, lambda i, _: None)
        check(not ok and "can't be read" in said and "launch host crashed" in said, f"an unread log fails the check: {said}")
        ok, said = logs_readable(ran, lambda i, _: "<html>not a log</html>")
        check(not ok, f"an answer with none of the runner's lines fails the check: {said}")
        ok, said = logs_readable(ran[:2], lambda i, _: asked.append(i) or stamped)
        check(ok and asked[-1] == 8, f"with no changes job, another finished job's log is read: {asked}")
        check(logs_readable([ran[0]], lambda i, _: None)[0], "with no finished job there is nothing to read yet")
        check("run: python3 -I scripts/ci-retry.py logs" in text, "a job of every run reads one of its logs (`logs_readable`)")
        os.environ["PATH"] = d + os.pathsep + saved[0]
        LOG_WAITS = log_waits
        os.remove(fake + ".n")
        os.environ["FAILS"] = "3"
        try:
            got = gh_lines("x", ".")
        except SystemExit:
            got = None
        check(got == [{"id": 1}], f"an API read that 502s three times in a row, as run 47221616601's did, is answered after: {got}")
        os.remove(fake + ".n")
        os.environ["FAILS"], os.environ["RUN_ID"] = "1000", "47221616601"
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                globals()["main"]("verdict")  # `main` is a local of this test above
            code = 0
        except SystemExit as e:
            code = e.code
        except subprocess.CalledProcessError:
            code = "a bare CalledProcessError"
        said = out.getvalue()
        check(code == 1 and "::error title=infra::GitHub API unavailable: infrastructure, not the app" in said,
              f"a judge that still can't read its run's jobs fails as GitHub's, not as a product red: exit {code}, said {said!r}")
        del os.environ["RUN_ID"]
        os.environ["PATH"], GH_WAIT, GH_WAITS = saved[0], wait, waits
        if saved[1] is None:
            del os.environ["FAILS"]
        else:
            os.environ["FAILS"] = saved[1]
    # A few minutes of waiting in all, inside every plan and judge job's own timeout (they had 5 minutes): a wait that
    # outlasted its job would be cancelled as a timeout and say nothing.
    total = sum(globals().get("GH_WAITS", ()))
    check(120 <= total <= 300, f"an API read waits out a few minutes in all, 2 to 5: {total} s")
    for job, body in re.findall(r"(?ms)^  ([a-z0-9-]+):\n(.*?)(?=^  [a-z0-9-]+:\n|\Z)", text):
        if re.search(r"ci-retry\.py (plan|verdict)", body):
            m = re.search(r"timeout-minutes: (\d+)", body)
            check(m and int(m[1]) * 60 >= total + 3 * 60,
                  f"{job}'s timeout leaves its API waits ({total} s) and its own work 3 minutes: {m and m[1]} minutes")
    print("checks passed" if not bad else f"{bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    elif sys.argv[1:] in (["plan"], ["verdict"], ["proof"], ["logs"]):
        main(sys.argv[1])
    else:
        sys.exit(__doc__)

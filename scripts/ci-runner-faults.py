#!/usr/bin/env python3
"""The one list of what a runner fault looks like in this repository's CI: a job that failed for a reason in the
machine, not in the app. Read by scripts/ci-bootstrap.py (a UI test log), scripts/ci-rerun-runner.py (a failed App
run's jobs) and scripts/ci-requeue.py (a failed merge-queue entry); STARVED by scripts/ci-failures.py and
scripts/ci-retry.py. Each keeps its own policy; only the words live here.

    python3 -I scripts/ci-runner-faults.py --selftest

The other scripts load this file by its path (load() below), because `python3 -I` keeps the script's folder off the
import path. Add a signature here, with the run it was seen on, and every reader picks it up.
"""
import importlib.util
import os
import re
import subprocess
import sys

# What xcodebuild says when XCTest's runner never got going (ci-bootstrap.py reads them only from a log in which no
# test started). Each seen on this repository's CI (run and job in gatefold#135).
XCODEBUILD = [
    ("the test runner could not be installed or launched", re.compile(r"Failed to install or launch the test runner")),
    ("the test runner never finished starting", re.compile(r"never finished bootstrapping")),
    ("the test runner timed out while starting", re.compile(r"timed out while preparing to run tests")),
    ("the simulator was gone from xcodebuild's devices", re.compile(r"Unable to find a device matching the provided destination")),
]

# What xcodebuild says when XCTest's runner launched but never answered it. A fault only in a log where no test started:
# the same words after a test began are that test's failure. So ci-bootstrap.py reads them, through NEVER_STARTED, and
# they are not in FAULTS, whose readers cannot tell whether a test began. Main's run 46676547102, ipad-taps-edges (job
# 142749966827): "Channel disconnected" 31 s in, no test started, and nothing retried it.
UNSTARTED = [
    ("the test runner never connected", re.compile(r"Failed to establish communication with the test runner")),
    # Main's App run 47944536245, Unit tests (iPhone Duo) (job 147073743830): the simulator's service hub couldn't be
    # blessed, and 341 s later the test host was killed (SIGTERM) before XCTest connected to it, no test started.
    ("the test host was killed before XCTest connected to it",
     re.compile(r"Test crashed with signal term before establishing connection")),
]
# Every reason a UI test run can fail before any test started (ci-bootstrap.py's why). ci-retry.py also excuses the
# result bundle's own record of one of these, beside the mark ui-tests.yml writes for it.
NEVER_STARTED = XCODEBUILD + UNSTARTED

# The lines our own steps write when they find a runner fault, and GitHub's own for a lost runner (ci-rerun-runner.py
# reads them from a failed job's error lines and annotations).
MARKS = [
    ("no app code ran", re.compile(r"No app code ran")),
    ("the hosted runner lost contact with GitHub", re.compile(r"The hosted runner lost communication with the server")),
    ("the runner's disk failed", re.compile(r"The runner's disk failed")),
    ("the simulator's runtime disk disappeared", re.compile(r"The simulator's runtime disk disappeared")),
    # gatefold#695: ci-crashes.sh's line for a crash in Apple's AXBinaryMonitor on its own queue, with no app frame.
    ("Apple's accessibility code crashed", re.compile(r"Apple's accessibility code crashed, not the app")),
    # ci-within.py's line for a shard whose SpringBoard never went idle (main's run 47641022752, ipad-taps-rest).
    ("SpringBoard never went idle", re.compile(r"SpringBoard never went idle: \d+ of XCUITest's")),
    ("the iOS simulator runtime was missing", re.compile(r"simulator runtime is not available\. runtime path not found")),
    # XCUITest lost its accessibility connection to the simulator mid-test, not the app: main's App run 47667449232,
    # duo-sheets (job 146160977811), SheetDismissPlaceUITests failed on it alone, with exit 65.
    ("XCUITest lost its accessibility connection",
     re.compile(r"Failed to get list of active applications: Accessibility error")),
]

# Further words a whole job log can show (ci-requeue.py), each seen on a merge-queue run that a person re-enqueued.
MORE = [
    # Run 44241083397 (#476), "Unfold with a book open": DeviceHub's press Open got no answer twice.
    ("a DeviceHub press stalled", re.compile(r"press \w+ stalled twice|a DeviceHub press stalled")),
    # gatefold#135: "(Mach error -308 - (ipc/mig) server died)" as the test runner launched.
    ("Mach error -308 (the simulator's server died)", re.compile(r"Mach error -308")),
    ("no test started", re.compile(r"No test started")),
    # #632's run 46579994536, duo-place-finetune (job 142411994393): simctl died of SIGABRT (-6) listing the runtimes
    # as ci-simulator.py began the boot, so boot-sim.sh exited 97 and no app code ran.
    ("simctl aborted listing the simulator runtimes",
     re.compile(r"CalledProcessError\(-6, \['xcrun', 'simctl', 'list', 'runtimes'")),
]

FAULTS = XCODEBUILD + MARKS + MORE

# What GitHub's artifact actions say when the runner can't reach GitHub at all: Node's network error code, before any
# HTTP answer (ENOTFOUND is a failed DNS lookup). Main's App run 46831022123 at daaffe45, duo-pagenumber (job
# 143287943571): both tries to download the build said "Unable to make request: ENOTFOUND", so no test ran. Not in
# FAULTS: an upload after a failed test can say the same, so only scripts/ci-retry.py reads it, from a job whose every
# error is one of these.
UNREACHABLE = [
    ("the runner couldn't reach GitHub", re.compile(r"Unable to make request: E[A-Z]+\b")),
]

# What XCUITest says when a test fails on a starved runner with no assertion (gatefold#363): main's App run
# 46191591093 failed ipad-place-loading (job 141138175635) on these two alone, at load 354 to 406, while the app's own
# log showed it healthy throughout. They are not runner faults above, so no rerun or requeue reads them:
# scripts/ci-failures.py marks a shard whose every failure is one of these (STARVED_TITLE), and scripts/ci-retry.py
# runs that shard once more in the same run, as it does a cancelled one.
STARVED = [
    ("#363's Failed to terminate", re.compile(r"Failed to terminate \S+:\d+")),
    ("an XCUITest query timed out", re.compile(r"Timed out while evaluating UI query")),
]
STARVED_TITLE = "The runner was starved, not the app"
# The error GitHub adds to any step that exits non-zero; it says nothing of its own.
EXIT_CODE = re.compile(r"^Process completed with exit code \d+\.?$")


def stored_title(command):
    """The title GitHub stores for a `::warning title=...::` command: its properties end at the first `,` or `::`, and
    %2C, %3A, %0A, %0D and %25 are read back. ci-failures.py's and ci-retry.py's selftests read their marks back with it."""
    props = command.split("::", 2)[1].split(" ", 1)[1] if " " in command.split("::", 2)[1] else ""
    for prop in props.split(","):
        key, _, value = prop.partition("=")
        if key == "title":
            for code, char in (("%2C", ","), ("%3A", ":"), ("%0A", "\n"), ("%0D", "\r"), ("%25", "%")):
                value = value.replace(code, char)
            return value
    return None


def starved(messages):
    """The STARVED names that `messages` (each failure's text) show, when every one shows one; else None. An empty
    list, or any message that is an assertion or anything else, is None: only a starved runner's words excuse a test."""
    names = []
    for message in messages:
        name = fault(message, STARVED)
        if name is None:
            return None
        names.append(name)
    return sorted(set(names)) or None

# A test of the app that ran and failed: XCTest's case line or an assertion's error line.
TEST_FAILED = re.compile(r"Test Case '-\[\S+ \S+\]' failed|: error: -\[\S+ \S+\] : (XCT\w+|failed)")

# Jobs that only gather others (app.yml's gates, Real unfold's among them, and both proofs): they fail only because a job
# they wait for did, so their failure says nothing of its own.
SUMMARIES = {"iPad (place)", "iPad (reviewer)", "iPad (taps)", "iPad (undo)", "Duo (the reviewers' checks)",
             "Build and unit-test the app", "Real unfold"}
SUMMARY_PREFIXES = ("Full suite passed on tree ", "Real unfold passed on tree ")


def summary(name):
    return name in SUMMARIES or name.startswith(SUMMARY_PREFIXES)


def fault(text, signatures=FAULTS):
    """The first signature's name that `text` shows, or None."""
    for name, pattern in signatures:
        if pattern.search(text):
            return name
    return None


# A job's log, read with `gh api`. GitHub's job logs carry the runner's colour codes (each step's script is printed
# after `\x1b[36;1m`), and the hosted runners' gh refuses to print a response with terminal escape sequences unless it
# is told to: "the response contains terminal escape sequences; pass --allow-escape-sequences to output it anyway",
# exit 1. So every job log CI read failed: main run 47623888326's "Which places were cancelled" (job 146009350768) read
# "Unfold at 0.12"'s log (job 146002708030) three times, got that answer each time, and the place's SimLaunchHost crash
# was never retried. gh 2.97.0 (2026-07-31) began refusing; 2.96.0 printed the same log. An older gh (2.86) has no
# such flag and says "unknown flag", so it is asked again without it.
ESCAPES = "--allow-escape-sequences"


def job_log(job_id, run=subprocess.run):
    """`gh api`'s answer for job `job_id`'s log, as a CompletedProcess (returncode, stdout, stderr). An empty answer is
    a failed read (exit 1), never a log with nothing in it: a job that ran has at least its set-up lines."""
    path = ["gh", "api", f"repos/{{owner}}/{{repo}}/actions/jobs/{job_id}/logs"]
    got = run(path + [ESCAPES], capture_output=True, text=True)
    if got.returncode != 0 and "unknown flag" in (got.stderr or "") and ESCAPES in (got.stderr or ""):
        got = run(path, capture_output=True, text=True)
    if got.returncode == 0 and not (got.stdout or "").strip():
        return subprocess.CompletedProcess(got.args, 1, "", f"gh api answered job {job_id}'s log with nothing")
    return got


def load(name):
    """Another script in this folder, as a module (its dashes kept), for `python3 -I` callers."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), name)
    spec = importlib.util.spec_from_file_location(name.replace("-", "_").removesuffix(".py"), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def selftest():
    cases = [
        ("xcodebuild: error: Failed to install or launch the test runner. (Underlying Error: The operation couldn't be "
         "completed. (Mach error -308 - (ipc/mig) server died))", "the test runner could not be installed or launched"),
        ("2026-11-18T06:26:15.2674890Z ##[error]press Open stalled twice", "a DeviceHub press stalled"),
        ("xcodebuild: error: Unable to find a device matching the provided destination specifier:",
         "the simulator was gone from xcodebuild's devices"),
        ("##[error]boot-sim.sh did not finish within 1200 s. No app code ran.", "no app code ran"),
        ("##[error]Gatefold-2026-11-28-190032.ips: Apple's accessibility code (AXBinaryMonitor) crashed on its own "
         "queue, with no app frame. Apple's accessibility code crashed, not the app; rerun it (gatefold#695).",
         "Apple's accessibility code crashed"),
        ("##[error]SpringBoard never went idle: 3 of XCUITest's 5 waits for SpringBoard on this runner ran out at 60 s",
         "SpringBoard never went idle"),
        ("##[error]App animations complete notification not received, will attempt to continue.", None),
        # Main's App run 47667449232, duo-sheets (job 146160977811), as ci-failures.py annotated it.
        ("##[error]Failed to get list of active applications: Accessibility error Unknown kAXError (text withheld)",
         "XCUITest lost its accessibility connection"),
        ("##[error]Failed to get matching snapshot: Application bot.ouro.gatefold is not running", None),
        # #632's run 46579994536, duo-place-finetune (job 142411994393): simctl aborted listing the runtimes, as boot
        # began.
        ("2026-12-01T06:54:15.0753740Z ci-simulator start failed: CalledProcessError(-6, ['xcrun', 'simctl', 'list', "
         "'runtimes', '-j'])", "simctl aborted listing the simulator runtimes"),
        ("ci-simulator start failed: CalledProcessError(1, ['xcrun', 'simctl', 'list', 'runtimes', '-j'])", None),
        ("##[error]The app crashed during the tests: Gatefold-2026-11-15-233401.ips", None),
        # A runner that never connected is a fault only in a log where no test started (ci-bootstrap.py), so it is not
        # one here: the readers of FAULTS cannot tell whether a test began.
        ("##[error]Failed to establish communication with the test runner. (Underlying Error: Channel disconnected)", None),
        ("##[error]Process completed with exit code 65.", None),
        ("", None),
    ]
    bad = 0
    for text, want in cases:
        if fault(text) != want:
            bad += 1
            print(f"FAIL: {text[:70]!r}: got {fault(text)!r}, want {want!r}")
    tests = [
        ("Test Case '-[GatefoldUITests.PlaceUndoUITests testATapAboveYourPageClosesItAndKeepsThePage]' failed "
         "(196.687 seconds).", True),
        ("/x/PlaceUndoUITests.swift:265: error: -[GatefoldUITests.PlaceUndoUITests testATap] : XCTAssertEqual failed "
         "(text withheld)", True),
        ("  XCTESTRUN: /Users/runner/work/_temp/dd/Build/Products/Gatefold_iphonesimulator27.2-arm64.xctestrun", False),
        ("Test Case '-[GatefoldUITests.PlaceUndoUITests testATap]' passed (12.0 seconds).", False),
    ]
    for text, want in tests:
        if bool(TEST_FAILED.search(text)) != want:
            bad += 1
            print(f"FAIL: test failed in {text[:70]!r} is not {want}")
    names = [("iPad (undo)", True), ("Full suite passed on tree abc", True), ("Real unfold", True),
             ("Unfold with a book open", False), ("iPad undo shard (ipad-undo-rest) / Tests", False)]
    for name, want in names:
        if summary(name) != want:
            bad += 1
            print(f"FAIL: summary({name!r}) is not {want}")
    # Main's run 46191591093, ipad-place-loading: both failures a starved runner's, no assertion.
    loading = ["Failed to get matching snapshots: Timed out while evaluating UI query.",
               "Failed to terminate bot.ouro.gatefold:11653: Failed to terminate bot.ouro.gatefold:0"]
    starving = [
        (loading, ["#363's Failed to terminate", "an XCUITest query timed out"]),
        (loading[1:], ["#363's Failed to terminate"]),
        (loading + ["XCTAssertEqual failed (text withheld)"], None),
        (["(no failure message recorded)"], None),
        ([], None),
    ]
    for messages, want in starving:
        if starved(messages) != want:
            bad += 1
            print(f"FAIL: starved({messages!r}) is {starved(messages)!r}, want {want!r}")
    exits = [("Process completed with exit code 65.", True), ("Process completed with exit code 1", True),
             ("The app crashed during the tests: Process completed with exit code 65.", False)]
    for text, want in exits:
        if bool(EXIT_CODE.search(text)) != want:
            bad += 1
            print(f"FAIL: EXIT_CODE on {text!r} is not {want}")
    never = NEVER_STARTED
    unstarted = [
        ("Failed to establish communication with the test runner. (Underlying Error: Channel disconnected)",
         "the test runner never connected"),
        ("xcodebuild: error: Failed to install or launch the test runner.", "the test runner could not be installed or launched"),
        ("Process completed with exit code 65.", None),
    ]
    for text, want in unstarted:
        if fault(text, never) != want:
            bad += 1
            print(f"FAIL: NEVER_STARTED on {text[:70]!r}: got {fault(text, never)!r}, want {want!r}")
    offline = [
        ("Unable to download artifact(s): Failed to ListArtifacts: Unable to make request: ENOTFOUND",
         "the runner couldn't reach GitHub"),
        ("Failed to CreateArtifact: Unable to make request: ENOTFOUND", "the runner couldn't reach GitHub"),
        ("Unable to download artifact(s): Artifact not found for name: gatefold-tests-abc", None),
        ("Failed to CreateArtifact: Received non-retryable error: Failed request: (409) Conflict", None),
    ]
    for text, want in offline:
        if fault(text, UNREACHABLE) != want:
            bad += 1
            print(f"FAIL: UNREACHABLE on {text[:70]!r}: got {fault(text, UNREACHABLE)!r}, want {want!r}")
        if fault(text) is not None:
            bad += 1
            print(f"FAIL: {text[:70]!r} is in FAULTS, whose readers can't tell it from an upload after a failed test")
    # A job's log: the hosted runners' gh prints one only with ESCAPES (main run 47623888326's unread 0.12); an older gh
    # doesn't know the flag and prints it without.
    coloured = "2026-12-06T07:57:34Z \x1b[36;1mecho done\x1b[0m\n13 crash reports since the job started\n"
    refused = "the response contains terminal escape sequences; pass --allow-escape-sequences to output it anyway"

    def gh(refuses, knows_flag):
        asked = []

        def run(args, **_):
            asked.append(args)
            if ESCAPES in args and not knows_flag:
                return subprocess.CompletedProcess(args, 1, "", f"unknown flag: {ESCAPES}\n\nUsage:  gh api <endpoint>")
            if refuses and ESCAPES not in args:
                return subprocess.CompletedProcess(args, 1, "", refused)
            return subprocess.CompletedProcess(args, 0, coloured, "")
        return run, asked

    logs = []
    for refuses, knows_flag, why in ((True, True, "a gh that refuses escape sequences is told to allow them"),
                                     (False, False, "a gh without the flag is asked again without it")):
        run, asked = gh(refuses, knows_flag)
        got = job_log(146002708030, run)
        logs.append(why)
        if got.returncode != 0 or got.stdout != coloured or not asked[0][-1] == ESCAPES:
            bad += 1
            print(f"FAIL: job_log: {why}: exit {got.returncode}, {got.stderr!r}, asked {asked}")
    failing = lambda args, **_: subprocess.CompletedProcess(args, 1, "", "HTTP 502: Bad Gateway")
    empty = lambda args, **_: subprocess.CompletedProcess(args, 0, "\n", "")
    logs.append("an empty answer is a failed read")
    got = job_log(1, empty)
    if got.returncode == 0 or "with nothing" not in got.stderr:
        bad += 1
        print(f"FAIL: job_log: an empty log passed as read: exit {got.returncode}, {got.stderr!r}")
    logs.append("a log GitHub doesn't give fails, once")
    got = job_log(1, failing)
    if got.returncode == 0:
        bad += 1
        print("FAIL: job_log: a read that failed for another reason passed")
    total = len(cases) + len(unstarted) + len(tests) + len(names) + len(starving) + len(exits) + 2 * len(offline) + len(logs)
    print(f"{total - bad} of {total} passed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(selftest() if sys.argv[1:] == ["--selftest"] else __doc__)

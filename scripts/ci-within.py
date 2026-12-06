#!/usr/bin/env python3
"""CI only: run a test command so that a hang ends it gently before its step's limit (gatefold#126).

    python3 -I scripts/ci-within.py --until <epoch seconds> [--launch-watch <ui.log> <udid>] -- xcodebuild test-without-building ...
                                    # --launch-watch also runs the SpringBoard watch on the same ui.log
    python3 -I scripts/ci-within.py left <job start> <limit> <boot> <setup> <reserve> <cap>   # the time-left action
    python3 -I scripts/ci-within.py --selftest

A step cut off at its `timeout-minutes` has its xcodebuild killed while it writes the result bundle, which then
can't be read (run 42538700258: "duo.xcresult/Info.plist does not exist"). This sends the command SIGINT 2 min
before the step's end (`until`, from the time-left action, so time the step spent before this started counts),
so xcodebuild ends the test run and closes the bundle, then kills its process group if it has not ended 90 s
later. It exits 124 when the time ran out, else with the command's own status. The step's own limit stays as the
backstop.

With `--launch-watch`, it also stops a launch that never starts the app. XCUITest's "Launch bot.ouro.gatefold" now and
then makes no app process at all: xcodebuild then waits for "-runningDidFinish" until the step's stop, 33 to 47 min
later (probe run 46591457255's job 142470485551; in App's shards, jobs 141332681399 and 142073107496 in the 7 days to
2026-12-01, whose RunningBoard logs show no app process after the launch). It reads the ui.log xcodebuild's output is teed to, and when the latest XCUITest step has
been that launch for LAUNCH_LIMIT seconds and no app process has appeared on the device since, it prints LAUNCH_TITLE's
line and stops the command as above, exiting LAUNCH_HUNG. scripts/ci-retry.py runs the shard once more on that line
alone. A process that came up and went is not this: XCUITest reports that itself. It does the same, under the same
title, when the test step has run START_LIMIT seconds and the test runner has written no line and neither it nor the app
has a process on the device: the step stalled before any test could launch anything, so no "Launch" line ever comes.
The retry is a new job on a fresh runner and simulator; a simulator whose launch hung can't launch anything after it.

It also stops a shard whose SpringBoard never goes idle (SpringBoardWatch). XCUITest waits for SpringBoard to idle
before each tap, and gives up after 60 s with "App animations complete notification not received". Main's App run
47641022752 at f592d7c4 had ipad-taps-rest (job 146064119226) give up on 119 of its 436 waits, each a minute lost, its
tests passing at 1.7 to 30 min each, until it was cancelled 3 h 7 min into its tests. In the 1,075 other shard logs of the 20 main
runs from 47470522905 to 47661572439 (12-05 to 12-06), SpringBoard ran out on 1 of 132,910 idle waits (the app's and
SpringBoard's), in 47587909332's ipad-place-shelf. So SPRINGBOARD_LIMIT such misses stop the command as above, with
SPRINGBOARD_TITLE's line, exiting SPRINGBOARD_SICK: the runner, not the app, and scripts/ci-retry.py runs the shard once
more on a fresh runner (`springboard_sick`). Only a miss straight after a wait for com.apple.springboard counts; one
after a wait for the app is the app's.

`left` is the time-left action's sum (gatefold#198): the step's `until` is the end of the tests' whole budget plus
GRACE, so the stop comes when the budget ends, not GRACE before it. It came out of the budget before, and a minute
was rounded off, so a 6 min budget stopped its tests at 3 min 59 s (gatefold#353). That was hidden while setup ended
before `setup` minutes, which leaves spare minutes, and showed when a slow boot used them up. A setup that ran past
`boot` minutes, so the tests could no longer get their whole budget, fails as infrastructure before any test runs.
"""
import io
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from contextlib import redirect_stdout

GRACE = 120  # seconds before the step's end: the 90 s for the command to end, and a margin
SETTLE = 90
POLL = 5  # seconds between reads of the ui.log under --launch-watch
# The app's process comes up well inside this even on a slow runner: the slowest launch in 47 shard logs read
# (ipad-place-finetune, job 140612218630) took 244 s to its automation session, but RunningBoard had its app process
# 22 s after "Launch". The watch waits on the process only, never on XCUITest's next step.
LAUNCH_LIMIT = 90
LAUNCH_HUNG = 125
LAUNCH_TITLE = "The app never launched"
# The test step can stall before the test runner starts, so no "Launch" line is ever written (the reader lane's run
# 46635577401, job 142625879189: a rerun on a simulator whose relaunch had hung sat 24 min with xcodebuild and
# testmanagerd up, no runner and no app). In 449 passing and failing UI test jobs of 8 main App runs (11-30 to 12-01),
# the step's "running:" line to its first test case took a median 48 s, 70 s at the 99th percentile, and 266 s at most
# (ipad-undo-chapter, job 142534597958, whose runner wrote its first line 249 s in). 360 s clears that by 111 s.
START_LIMIT = 360
# A shard whose SpringBoard misses this many idle waits is stopped. No healthy shard had more than 1 (the doc above), so
# 3 lets a passing blip by, and the stop costs 3 min, not the hour the sick one took.
SPRINGBOARD_LIMIT = 3
SPRINGBOARD_SICK = 122
SPRINGBOARD_TITLE = "SpringBoard never went idle"
MISSED_TITLE = "SpringBoard missed idle waits"
IDLE_WAIT = re.compile(r"^\s+t = +[\d.]+s +Wait for (\S+) to idle$")
IDLE_MISS = re.compile(r"^\s+t = +[\d.]+s +App animations complete notification not received, will attempt to continue\.?$")
ACTIVITY = re.compile(r"^\s+t = +(?:[\d.]+|nan)s ")
# A line only the test runner writes: its suites and cases, or an XCUITest step.
RUNNER_LINE = re.compile(r"^Test (?:Suite|Case) '|^\s+t = +(?:[\d.]+|nan)s |^\S+ \S+ \S+-Runner\[\d+:")
LAUNCH = re.compile(r"^\s+t = +[\d.]+s +Launch bot\.ouro\.gatefold$")
TERMINATE = re.compile(r"^\s+t = +[\d.]+s +Terminate bot\.ouro\.gatefold:(\d+)$")


def app_pattern(udid):
    """pgrep -f's pattern for the app's own process on this device: its binary, with or without arguments."""
    return re.escape(udid) + r"/.*/Gatefold\.app/Gatefold( |$)"


def runner_pattern(udid):
    """pgrep -f's pattern for the UI test runner's process on this device: the binary in its `-Runner.app`, named for
    the test target or XCTRunner."""
    return re.escape(udid) + r"/.*-Runner\.app/[^/ ]+( |$)"


def pgrep(udid, pattern=app_pattern):
    found = subprocess.run(["pgrep", "-f", pattern(udid)], capture_output=True, text=True, timeout=10).stdout
    return [int(p) for p in found.split()]


class LogLines:
    """Reads the ui.log at `path` as it grows: new() gives the whole lines written since it last did."""

    def __init__(self, path):
        self.path, self.offset, self.partial = path, 0, ""

    def new(self):
        try:
            with open(self.path, errors="replace") as log:
                log.seek(self.offset)
                text = log.read()
                self.offset = log.tell()
        except FileNotFoundError:
            text = ""
        *lines, self.partial = (self.partial + text).split("\n")
        return lines


class LaunchWatch:
    """Reads the ui.log at `path` as it grows. poll(now) returns the error line once the latest XCUITest step has been
    "Launch bot.ouro.gatefold" for `limit` seconds and `pids()` has shown no app process since, else None. A pid that
    XCUITest terminated before the launch is the old app's, not the launch's. It also returns one when `start` seconds
    have passed since its first poll (the test step's start) and the test runner has neither written a line nor had a
    process (`runners()`), nor the app a process: the step stalled before any test could run."""

    title, status = LAUNCH_TITLE, LAUNCH_HUNG

    def __init__(self, path, udid, pids=None, limit=LAUNCH_LIMIT, runners=None, start=START_LIMIT):
        self.log, self.limit, self.start = LogLines(path), limit, start
        self.pids = pids or (lambda: pgrep(udid))
        self.runners = runners or (lambda: pgrep(udid, runner_pattern))
        self.since, self.came_up, self.gone = None, False, set()
        self.began, self.runner_up = None, False

    def poll(self, now):
        if self.began is None:
            self.began = now
        for line in self.log.new():
            if RUNNER_LINE.match(line):
                self.runner_up = True
            if TERMINATE.match(line):
                self.gone.add(int(TERMINATE.match(line)[1]))
            if ACTIVITY.match(line):
                self.since, self.came_up = (now, False) if LAUNCH.match(line) else (None, False)
        if not self.runner_up:
            return self.unstarted(now)
        if self.since is None or self.came_up:
            return None
        try:
            self.came_up = bool(set(self.pids()) - self.gone)
        except (OSError, subprocess.SubprocessError):
            return None  # can't tell: leave it to the step's limit
        if self.came_up or now - self.since < self.limit:
            return None
        return (f"XCUITest's \"Launch bot.ouro.gatefold\" made no app process in {self.limit} s, so xcodebuild would "
                "have waited for it until the step's limit. Stopped; the shard runs once more (scripts/ci-within.py)")

    def unstarted(self, now):
        """The start watch: the line once `start` s have passed with no runner line and no runner or app process."""
        if now - self.began < self.start:
            return None
        try:
            self.runner_up = bool(self.runners()) or bool(self.pids())
        except (OSError, subprocess.SubprocessError):
            return None  # can't tell: leave it to the step's limit
        if self.runner_up:
            return None
        return (f"The test step started no test runner or app process in {self.start} s, so xcodebuild would have "
                "waited until the step's limit. No app code ran. Stopped; the shard runs once more, on a fresh "
                "runner (scripts/ci-within.py)")


class SpringBoardWatch:
    """Reads the ui.log at `path` as it grows. poll(now) returns the error line once `limit` of XCUITest's waits for
    SpringBoard to idle have run out ("App animations complete notification not received" straight after "Wait for
    com.apple.springboard to idle"), else None."""

    title, status = SPRINGBOARD_TITLE, SPRINGBOARD_SICK

    def __init__(self, path, limit=SPRINGBOARD_LIMIT):
        self.log, self.limit = LogLines(path), limit
        self.waits = self.misses = 0
        self.after_springboard = False

    def poll(self, now):
        for line in self.log.new():
            if IDLE_MISS.match(line):
                self.misses += self.after_springboard
                self.after_springboard = False
            elif ACTIVITY.match(line):
                wait = IDLE_WAIT.match(line)
                self.after_springboard = bool(wait) and wait[1] == "com.apple.springboard"
                self.waits += self.after_springboard
        if self.misses < self.limit:
            return None
        return (f"{self.misses} of XCUITest's {self.waits} waits for SpringBoard on this runner ran "
                "out at 60 s (\"App animations complete notification not received\"), so each of its steps lost a "
                "minute. The runner, not the app: SpringBoard is the simulator's, and the app's own waits are not "
                "counted. Stopped; the shard runs once more, on a fresh runner (scripts/ci-within.py)")

    def told(self):
        """For a shard that ended without the stop: a warning when SpringBoard missed any of its waits, read once more
        for lines written since the last poll. scripts/ci-retry.py reads it beside a test that ran out of its time
        allowance: a test out of time on a runner whose SpringBoard missed waits is the runner's (`slow_springboard`)."""
        self.poll(None)
        if not self.misses:
            return None
        return (f"::warning title={MISSED_TITLE}::SpringBoard missed {self.misses} of its {self.waits} idle waits in "
                "this shard, each a minute lost (scripts/ci-within.py)")


def stop(child, settle):
    """SIGINT, so xcodebuild closes its result bundle; its process group killed if it hasn't ended `settle` s later."""
    child.send_signal(signal.SIGINT)
    try:
        child.wait(timeout=settle)
    except subprocess.TimeoutExpired:
        print(f"ci-within: no end {settle} s after SIGINT; killing it", flush=True)
        try:
            os.killpg(child.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        child.wait()


def tell(watches):
    """Each watch's last word on a command that ended on its own or at the step's limit: SpringBoard's misses, if any."""
    for w in watches:
        line = getattr(w, "told", lambda: None)()
        if line:
            print(line, flush=True)


def run(seconds, argv, settle=SETTLE, watch=None, poll=POLL):
    seconds = max(1, int(seconds))
    # Its own process group, so the kill below also ends whatever it started that still holds the pipe open.
    child = subprocess.Popen(argv, start_new_session=True)
    forward = lambda sig, _: child.send_signal(sig)  # the runner's own cancel reaches the command
    signal.signal(signal.SIGINT, forward)
    signal.signal(signal.SIGTERM, forward)
    watches = [] if watch is None else watch if isinstance(watch, list) else [watch]
    deadline = time.monotonic() + seconds
    while True:
        try:
            status = child.wait(timeout=max(0, min(poll if watches else seconds, deadline - time.monotonic())))
            tell(watches)
            return status
        except subprocess.TimeoutExpired:
            pass
        for w in watches:
            line = w.poll(time.monotonic())
            if line:
                # Untitled, with the title leading its words: ui-tests.yml's step passes only `::error::` lines through
                # its grep to the job's log, so a `::error title=...::` line never became an annotation, and
                # scripts/ci-retry.py never saw a launch that hung.
                print(f"::error::{w.title}: {line}", flush=True)
                stop(child, settle)
                return w.status
        if time.monotonic() >= deadline:
            break
    print(f"::error::Still running {seconds // 60} min {seconds % 60} s in: stopping it so its results can be written and uploaded (gatefold#126)", flush=True)
    stop(child, settle)
    tell(watches)
    return 124


def left(job_start, limit, boot, setup, reserve, cap, now):
    """(minutes, until, line) for the test step, all whole numbers; or (None, None, error) when setup ran too long.

    The tests get `limit - boot - reserve` minutes from the later of now and `setup` minutes into the job, and ci-within
    stops them GRACE before `until`, so `until` is their end plus GRACE: the GRACE comes out of the reserve, not the
    tests (gatefold#353). `minutes`, the step's timeout-minutes, is rounded up, so the step's own limit never comes
    before `until`."""
    budget = limit - boot - reserve
    if budget < 1:
        return None, None, f"A limit of {limit} min leaves no tests' budget after {boot} for setup and {reserve} for logs"
    took = now - job_start
    if took > boot * 60:
        return None, None, (f"Setup (the build wait, the boot and the download) took {took // 60} min {took % 60} s, "
                            f"past the {boot} min this job holds for it, so its tests can't have their whole {budget} "
                            f"min. Infrastructure, not the app: no test ran. Rerun the failed job (gatefold#353)")
    # Never past `boot`, so the step never runs into the reserve by more than GRACE.
    tests_end = max(now, job_start + min(setup, boot) * 60) + budget * 60
    until = min(tests_end + GRACE, now + cap * 60)
    minutes = max(1, -(-(until - now) // 60))
    line = (f"{minutes} min for this step: {(tests_end - now) // 60} min {(tests_end - now) % 60} s of tests "
            f"({budget} min of budget) then {GRACE} s to stop them, after {took // 60} min of setup; "
            f"the job's limit is {limit} min, {reserve} kept for its logs")
    return minutes, until, line


def gone(pid):
    """True when pid has exited (a zombie counts: it holds no pipe)."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    stat = subprocess.run(["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return stat == "" or stat.startswith("Z")


# The ui.log of probe run 46591457255's Duo (dwt) job 142470485551, as xcodebuild wrote it (its Xcode noise lines cut):
# the test launched the app, closed it and launched it again, and that second launch made no app process. xcodebuild
# waited for "-runningDidFinish" until ci-within stopped it 33 min in.
RECORDED = """\
Test Case '-[GatefoldUITests.WarmPageArmsUITests testFirstChapterAfterATap]' started.
    t =     0.02s Start Test at 2026-12-01 07:33:17.787
    t =     1.24s Set Up
    t =     1.24s     Setting device orientation to Portrait
    t =     1.30s         Device orientation changed to Portrait
    t =     1.40s         Wait for com.apple.springboard to idle
    t =     1.72s Open bot.ouro.gatefold
    t =     1.72s     Launch bot.ouro.gatefold
2026-12-01 07:33:20.474 xcodebuild[20171:65489] [MT] IDELaunchParametersSnapshot: no debugger version
    t =    18.68s         Setting up automation session
    t =    27.15s         Wait for bot.ouro.gatefold to idle
    t =    31.81s Waiting 120.0s for "library.grid" Any to exist
    t =    32.83s     Checking `Expect predicate `existsNoRetry == 1` for object "library.grid" Any`
    t =    32.83s         Checking existence of `"library.grid" Any`
    t =    40.43s Terminate bot.ouro.gatefold:21873
    t =    41.52s Open bot.ouro.gatefold
    t =    41.52s     Launch bot.ouro.gatefold
2026-12-01 07:33:59.304 xcodebuild[20171:65489] [MT] IDELaunchParametersSnapshot: no debugger version
"""


def replay(text, pids_at, until, step=1.0, limit=None, runners_at=None):
    """Feeds `text` (or a list of its chunks) to a LaunchWatch a line per `step` seconds of a fake clock, then waits to `until`; `pids_at(now)` is
    what pgrep finds then, and `runners_at(now)` the test runner's processes (none when not given). Returns (the time it
    fired or None, its line)."""
    with tempfile.TemporaryDirectory() as scratch:
        path = os.path.join(scratch, "ui.log")
        now = [0.0]
        extra = {"limit": limit} if limit else {}
        if runners_at:
            extra["runners"] = lambda: runners_at(now[0])
        watch = LaunchWatch(path, "UDID", pids=lambda: pids_at(now[0]), **extra)
        assert watch.poll(0.0) is None, "a log not yet written is no launch"
        lines = text.splitlines(keepends=True) if isinstance(text, str) else list(text)  # or its chunks
        with open(path, "w") as log:
            while now[0] <= until:
                if lines:
                    log.write(lines.pop(0))
                    log.flush()
                line = watch.poll(now[0])
                if line:
                    return now[0], line
                now[0] += step
    return None, None


def launch_selftest():
    n = RECORDED.count("\n")
    # The first launch's process came up (pid 21873) and the test went on; the second made none.
    up = lambda now: [21873] if 8 <= now < 14 else []
    at, line = replay(RECORDED, up, 300)
    assert at is not None, "the recorded launch that never made a process is stopped"
    assert n - 2 + LAUNCH_LIMIT <= at <= n + LAUNCH_LIMIT + 1, f"{LAUNCH_LIMIT} s after the launch, not before: {at}"
    assert "Launch bot.ouro.gatefold" in line and f"{LAUNCH_LIMIT} s" in line, line
    # The closed app's pid still listed (its process not yet reaped): it is not the new launch's.
    at, _ = replay(RECORDED, lambda now: [21873] if now >= 8 else [], 300)
    assert at is not None, "the terminated pid doesn't count as the relaunch's process"
    # The second launch's process came up 30 s late: no stop, however long the test then runs.
    at, _ = replay(RECORDED, lambda now: [21873] if 8 <= now < 14 else [30001] if now >= n + 30 else [], 600)
    assert at is None, "a launch whose process came up is never stopped"
    # A process seen once is enough: the app may then exit, and XCUITest reports that itself.
    at, _ = replay(RECORDED, lambda now: [21873] if 8 <= now < 14 else [30001] if n + 5 <= now < n + 6 else [], 600)
    assert at is None, "a launch whose process came up and went is not this hang"
    # XCUITest went on past the launch (pgrep found nothing, say): no stop.
    went_on = RECORDED + "    t =    58.02s         Setting up automation session\n"
    at, _ = replay(went_on, lambda now: [21873] if 8 <= now < 14 else [], 600)
    assert at is None, "an activity after the launch ends the watch"
    # No launch at all (a test that hangs elsewhere): ci-within's time limit is the only stop.
    at, _ = replay(RECORDED.replace("Launch bot.ouro.gatefold", "Find the Target Application"), lambda now: [], 600)
    assert at is None, "no launch, no stop"
    # A launch line not yet written out in full is not read.
    at, _ = replay(RECORDED[:RECORDED.rindex("Launch bot") + 6], lambda now: [21873] if 8 <= now < 14 else [], 300)
    assert at is None, "half a line is not a launch"
    cut = RECORDED.rindex("Launch bot") + 10  # the launch line written in two parts, read between them
    chunks = RECORDED[:cut].splitlines(keepends=True) + [RECORDED[cut:]]
    at, _ = replay(chunks, lambda now: [21873] if 8 <= now < 14 else [], 300)
    assert at is not None, "a line read in two parts is one line"
    # The test step stalls before the test runner starts (the reader lane's run 46635577401, job 142625879189: an
    # in-place rerun on a simulator whose Duo relaunch had hung; at 96 s its ps showed xcodebuild and testmanagerd, no
    # test runner and no app, and it sat until the step's limit, 24 min on). No "Launch" line is ever written, so the
    # launch watch alone never fires. The log here is a made-up preamble: no test case line, no XCUITest step.
    preamble = ("2026-12-01 10:58:02.120 xcodebuild[5120:31104] Writing error result bundle to /tmp/ResultBundle.xcresult\n"
                "Command line invocation:\n    /Applications/Xcode_27.1.app/Contents/Developer/usr/bin/xcodebuild test-without-building\n"
                "2026-12-01 10:58:05.871 xcodebuild[5120:31104] [MT] IDETestOperationsObserverDebug: (01D1) Beginning test session\n")
    at, line = replay(preamble, lambda now: [], 2 * START_LIMIT)
    assert at is not None, "a test step whose runner never started is stopped"
    assert START_LIMIT <= at <= START_LIMIT + 1, f"{START_LIMIT} s after the step began, not before: {at}"
    assert "no test runner" in line and "No app code ran" in line and f"{START_LIMIT} s" in line, line
    # The runner started late, but inside the limit: its first test case's line ends this watch for good.
    late = preamble + "\n" * (START_LIMIT - 20) + "Test Suite 'All tests' started at 2026-12-01 11:01:01.002.\n"
    at, _ = replay(late, lambda now: [], 4 * START_LIMIT)
    assert at is None, "a runner that started inside the limit is never stopped by it"
    # Its process is up but has written nothing yet: not this.
    at, _ = replay(preamble, lambda now: [], 2 * START_LIMIT, runners_at=lambda now: [4242] if now >= 30 else [])
    assert at is None, "a runner process on the device, not yet logging: no stop"
    # The app is up (a runner that launched it before logging): not this either.
    at, _ = replay(preamble, lambda now: [4243] if now >= 30 else [], 2 * START_LIMIT)
    assert at is None, "an app process on the device: no stop"
    # The recorded hang started its runner: only the launch watch stops it, at the same time as before.
    at, line = replay(RECORDED, lambda now: [21873] if 8 <= now < 14 else [], 300)
    assert at is not None and "Launch bot.ouro.gatefold" in line, line
    # The runner's pgrep: this device's test runner, by either name its binary has had.
    run_pat = re.compile(runner_pattern("AED89D91-4DBD-4298-9008-9236525E87AC"))
    runner = ("/Users/runner/Library/Developer/CoreSimulator/Devices/AED89D91-4DBD-4298-9008-9236525E87AC/data/Containers/"
              "Bundle/Application/77AB/GatefoldUITests-Runner.app/")
    assert run_pat.search(runner + "GatefoldUITests-Runner") and run_pat.search(runner + "XCTRunner -NSTreatUnknown 1")
    assert not run_pat.search((runner + "XCTRunner").replace("AED89D91", "11111111")), "another device's runner"
    assert not run_pat.search(runner + "PlugIns/GatefoldUITests.xctest/GatefoldUITests"), "its test bundle is no process"
    # The pgrep: this device's app, the binary itself with or without arguments.
    pat = re.compile(app_pattern("AED89D91-4DBD-4298-9008-9236525E87AC"))
    app = ("/Users/runner/Library/Developer/CoreSimulator/Devices/AED89D91-4DBD-4298-9008-9236525E87AC/data/Containers/"
           "Bundle/Application/0F5C/Gatefold.app/Gatefold")
    assert pat.search(app) and pat.search(app + " -GatefoldWarm 1"), "the app, launched with arguments or none"
    assert not pat.search(app.replace("AED89D91", "11111111")), "another device's app"
    assert not pat.search(app + "Tests-Runner") and not pat.search(app.replace("Gatefold.app/Gatefold", "Gatefold.app/PlugIns/x"))
    # Through run(): a command that writes the launch and hangs is stopped with LAUNCH_HUNG and the line.
    with tempfile.TemporaryDirectory() as scratch, redirect_stdout(io.StringIO()) as said:
        log = os.path.join(scratch, "ui.log")
        hang = f"import sys, time; open(sys.argv[1], 'w').write({RECORDED!r}); time.sleep(60)"
        began = time.monotonic()
        status = run(30, [sys.executable, "-c", hang, log], settle=5,
                     watch=LaunchWatch(log, "UDID", pids=lambda: [], limit=1), poll=0.2)
        assert status == LAUNCH_HUNG and time.monotonic() - began < 15, (status, time.monotonic() - began)
        ok = f"import sys; open(sys.argv[1], 'w').write({RECORDED!r})"
        status = run(30, [sys.executable, "-c", ok, log], watch=LaunchWatch(log, "UDID", pids=lambda: [], limit=60), poll=0.2)
        assert status == 0, "a command that ends keeps its own status"
    assert f"::error::{LAUNCH_TITLE}: XCUITest's" in said.getvalue(), said.getvalue()
    # The line passes ui-tests.yml's grep, which keeps `::error::` lines and drops titled ones.
    shown = re.compile(r"Test Case .*(started|passed|failed|skipped)|\.swift:[0-9]+: error|::error::")
    assert all(shown.search(l) for l in said.getvalue().splitlines() if l.startswith("::error")), said.getvalue()


# ipad-taps-rest's ui.log in main's App run 47641022752 (job 146064119226), as xcodebuild wrote it, 3 of its taps in
# FineTuneTapUITests' second test: each "Check for interrupting elements" waits for SpringBoard to idle, and each wait
# ran out a minute later.
SICK = """\
    t =    36.00s Tap "reader.page" Any[0.50, 0.50]
    t =    36.00s     Wait for bot.ouro.gatefold to idle
    t =    36.01s     Find the "reader.page" Any
    t =    39.11s     Check for interrupting elements affecting "reader.page" Other
    t =    39.37s         Wait for com.apple.springboard to idle
    t =    99.40s App animations complete notification not received, will attempt to continue.
    t =    99.48s     Synthesize event
    t =   102.12s     Wait for bot.ouro.gatefold to idle
    t =   106.37s Tap "reader.appearance" Button
    t =   106.37s     Wait for bot.ouro.gatefold to idle
    t =   106.37s     Find the "reader.appearance" Button
    t =   106.70s     Check for interrupting elements affecting "reader.appearance" Button
    t =   106.89s         Wait for com.apple.springboard to idle
    t =   166.91s App animations complete notification not received, will attempt to continue.
    t =   166.98s     Synthesize event
    t =   167.37s     Wait for bot.ouro.gatefold to idle
    t =   170.35s Tap "appearance.customize" Button
    t =   170.35s     Wait for bot.ouro.gatefold to idle
    t =   170.35s     Find the "appearance.customize" Button
    t =   170.68s     Check for interrupting elements affecting "appearance.customize" Button
    t =   170.84s         Wait for com.apple.springboard to idle
    t =   230.87s App animations complete notification not received, will attempt to continue.
    t =   230.93s     Synthesize event
    t =   231.36s     Wait for bot.ouro.gatefold to idle
"""


def springboard_selftest():
    def feed(text, limit=SPRINGBOARD_LIMIT):
        """The line number SpringBoardWatch fired at, fed `text` a line per poll, and its line; or (None, None)."""
        with tempfile.TemporaryDirectory() as scratch:
            path = os.path.join(scratch, "ui.log")
            watch = SpringBoardWatch(path, limit)
            assert watch.poll(0) is None, "a log not yet written: no stop"
            with open(path, "w") as log:
                for n, line in enumerate(text.splitlines(keepends=True), 1):
                    log.write(line)
                    log.flush()
                    said = watch.poll(n)
                    if said:
                        return n, said
        return None, None

    at, line = feed(SICK)
    assert at == SICK.splitlines().index(SICK.splitlines()[21]) + 1, f"stopped at the third miss, line {at}"
    assert line.startswith("3 of XCUITest's 3 waits for SpringBoard") and "The runner, not the app" in line, line
    two = SICK[:SICK.index("    t =   170.35s")]
    assert feed(two) == (None, None), "two misses (main run 47587909332's ipad-place-shelf had one): no stop"
    # A miss after a wait for the app is the app's: not counted, however many.
    apps = SICK.replace("Wait for com.apple.springboard to idle", "Wait for bot.ouro.gatefold to idle")
    assert feed(apps) == (None, None), "the app's own idle misses are never the runner's"
    # SpringBoard waits that end in time: no stop.
    healthy = "".join(l for l in SICK.splitlines(keepends=True) if "notification not received" not in l)
    assert feed(healthy) == (None, None), "waits that end are not misses"
    # The miss's line written in two parts is still one miss.
    chunks = SICK.replace("App animations complete", "App animations\n").splitlines(keepends=True)
    assert feed("".join(chunks)) == (None, None), "half a line is no miss"
    # Through run(), beside the launch watch as main() runs them: stopped with SPRINGBOARD_SICK and its title.
    with tempfile.TemporaryDirectory() as scratch, redirect_stdout(io.StringIO()) as said:
        log = os.path.join(scratch, "ui.log")
        sick = f"import sys, time; open(sys.argv[1], 'w').write({SICK!r}); time.sleep(60)"
        began = time.monotonic()
        status = run(30, [sys.executable, "-c", sick, log], settle=5, poll=0.2,
                     watch=[LaunchWatch(log, "UDID", pids=lambda: [], runners=lambda: []), SpringBoardWatch(log)])
        assert status == SPRINGBOARD_SICK and time.monotonic() - began < 15, (status, time.monotonic() - began)
    assert f"::error::{SPRINGBOARD_TITLE}: 3 of XCUITest's 3 waits for SpringBoard on this runner" in said.getvalue(), said.getvalue()
    assert SPRINGBOARD_SICK not in (0, 124, LAUNCH_HUNG)
    # A shard that ended with misses short of the stop says so, as a titled warning ui-tests.yml's grep keeps, for
    # scripts/ci-retry.py to read beside a test out of time (`slow_springboard`).
    with tempfile.TemporaryDirectory() as scratch, redirect_stdout(io.StringIO()) as said:
        log = os.path.join(scratch, "ui.log")
        some = f"import sys; open(sys.argv[1], 'w').write({two!r})"
        assert run(30, [sys.executable, "-c", some, log], poll=0.2, watch=[SpringBoardWatch(log)]) == 0
        quiet = f"import sys; open(sys.argv[1], 'w').write({healthy!r})"
        assert run(30, [sys.executable, "-c", quiet, log], poll=0.2, watch=[SpringBoardWatch(log)]) == 0
    told = said.getvalue().splitlines()
    assert told == [f"::warning title={MISSED_TITLE}::SpringBoard missed 2 of its 2 idle waits in this shard, each a "
                    "minute lost (scripts/ci-within.py)"], told
    assert re.search(r"^::(error|warning)( [^:]*)?::", told[0]), "ui-tests.yml's grep keeps it"


def selftest():
    start = time.monotonic()
    assert run(30, [sys.executable, "-c", "pass"]) == 0
    assert run(30, [sys.executable, "-c", "raise SystemExit(3)"]) == 3
    # Ends on SIGINT, as xcodebuild does. Its stop's `::error::` is captured: printed here, it would be a real annotation
    # on every run (ci-quiet-selftests.py).
    with redirect_stdout(io.StringIO()) as said:
        assert run(1, [sys.executable, "-c", "import time; time.sleep(60)"], settle=10) == 124
    assert said.getvalue().startswith("::error::Still running 0 min 1 s in: stopping it"), said.getvalue()
    # Ignores SIGINT, and has started a child of its own: both killed after the settle time.
    ignore = ("import signal, subprocess, sys, time; signal.signal(signal.SIGINT, signal.SIG_IGN); "
              "p = subprocess.Popen(['sleep', '60']); open(sys.argv[1], 'w').write(str(p.pid)); time.sleep(60)")
    with tempfile.TemporaryDirectory() as scratch, redirect_stdout(io.StringIO()):
        pidfile = os.path.join(scratch, "pid")
        status = run(1, [sys.executable, "-c", ignore, pidfile], settle=2)
        grandchild = int(open(pidfile).read())
    assert status == 124
    deadline = time.monotonic() + 3
    while not gone(grandchild) and time.monotonic() < deadline:
        time.sleep(0.1)
    assert gone(grandchild), "the command's own child outlived the kill"
    # A deadline already past still gives the command a moment, then stops it.
    assert main(["--until", str(int(time.time())), "--", sys.executable, "-c", "pass"]) == 0
    assert time.monotonic() - start < 20, "a stop waited out the command"
    launch_selftest()
    springboard_selftest()
    # left: job_start 0; a 48 min limit, 30 for setup, 12 for logs: 6 min of tests.
    m, u, _ = left(0, 48, 30, 12, 12, 600, now=11 * 60)  # gatefold#353's ipad-place-counting: setup 11 min
    assert u - GRACE == 18 * 60, "the tests end their whole budget after the 12 min setup allowance"
    assert m * 60 >= u - 11 * 60 and (m - 1) * 60 < u - 11 * 60, "the step's limit is `until`, rounded up"
    m, u, _ = left(0, 51, 30, 12, 12, 600, now=10 * 60 + 9)  # its ipad-taps-rest: 9 min of tests, setup 10 min 9 s
    assert u - GRACE - (10 * 60 + 9) >= 9 * 60, "the stop never comes before the budget's end"
    m, u, _ = left(0, 48, 30, 12, 12, 600, now=20 * 60)  # setup past the 12 min: the whole budget from now
    assert u == 20 * 60 + 6 * 60 + GRACE and m == 8
    m, u, _ = left(0, 48, 30, 12, 12, 600, now=30 * 60)  # setup at its allowance exactly: still the whole budget
    assert u - GRACE == 36 * 60 and u <= (48 - 12) * 60 + GRACE, "the GRACE comes out of the reserve, no more"
    m, u, why = left(0, 48, 30, 12, 12, 600, now=30 * 60 + 1)
    assert m is None and "Infrastructure" in why, "a setup past its allowance fails, never a short test step"
    m, u, why = left(0, 42, 30, 12, 12, 600, now=60)
    assert m is None and "no tests' budget" in why
    m, u, _ = left(0, 48, 30, 12, 12, 3, now=60)
    assert u == 60 + 3 * 60 and m == 3, "the cap bounds the step"
    m, u, _ = left(0, 48, 5, 12, 12, 600, now=60)  # a `setup` past `boot` counts as `boot`
    assert u == (5 + 31) * 60 + GRACE
    with tempfile.TemporaryDirectory() as scratch, redirect_stdout(io.StringIO()) as said:
        out = os.path.join(scratch, "out")
        os.environ["GITHUB_OUTPUT"] = out
        began = int(time.time())
        assert main(["left", str(began - 60), "48", "30", "12", "12", "600"]) == 0
        got = dict(l.split("=", 1) for l in open(out).read().split())
        assert int(got["minutes"]) * 60 >= int(got["until"]) - began >= (int(got["minutes"]) - 1) * 60 - 2
        assert int(got["until"]) == began - 60 + 18 * 60 + GRACE, "the step's outputs are the sum's"
        assert main(["left", "0", "48", "30", "12", "12", "600"]) == 1, "a job that began at the epoch overran"
        assert main(["left", "0", "48.0", "30", "12", "12", "600"]) == 2
        del os.environ["GITHUB_OUTPUT"]
    assert "Setup overran" in said.getvalue() and "must be whole numbers" in said.getvalue()
    print("ci-within: selftest passed")
    return 0


def main(argv):
    if argv == ["--selftest"]:
        return selftest()
    if argv[:1] == ["left"]:
        if len(argv) != 7 or not all(a.isdigit() for a in argv[1:]):
            print(f"::error::ci-within.py left: its six inputs must be whole numbers, not {argv[1:]}", flush=True)
            return 2
        minutes, until, line = left(*map(int, argv[1:]), now=int(time.time()))
        if minutes is None:
            print(f"::error title=Setup overran::{line}", flush=True)
            return 1
        print(line, flush=True)
        out = os.environ.get("GITHUB_OUTPUT")
        if out:
            with open(out, "a") as f:
                f.write(f"minutes={minutes}\nuntil={until}\n")
        return 0
    watch = None
    if argv[2:3] == ["--launch-watch"] and len(argv) >= 5:
        watch = [LaunchWatch(argv[3], argv[4]), SpringBoardWatch(argv[3])]
        argv = argv[:2] + argv[5:]
    if len(argv) < 4 or argv[0] != "--until" or argv[2] != "--" or not argv[1].isdigit():
        print(__doc__, file=sys.stderr)
        return 2
    return run(int(argv[1]) - time.time() - GRACE, argv[3:], watch=watch)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

#!/usr/bin/env python3
"""CI only: run a test command so that a hang ends it gently before its step's limit (gatefold#126).

    python3 -I scripts/ci-within.py --until <epoch seconds> -- xcodebuild test-without-building ...
    python3 -I scripts/ci-within.py left <job start> <limit> <boot> <setup> <reserve> <cap>   # the time-left action
    python3 -I scripts/ci-within.py --selftest

A step cut off at its `timeout-minutes` has its xcodebuild killed while it writes the result bundle, which then
can't be read (run 42538700258: "duo.xcresult/Info.plist does not exist"). This sends the command SIGINT 2 min
before the step's end (`until`, from the time-left action, so time the step spent before this started counts),
so xcodebuild ends the test run and closes the bundle, then kills its process group if it has not ended 90 s
later. It exits 124 when the time ran out, else with the command's own status. The step's own limit stays as the
backstop.

`left` is the time-left action's sum (gatefold#198): the step's `until` is the end of the tests' whole budget plus
GRACE, so the stop comes when the budget ends, not GRACE before it. It came out of the budget before, and a minute
was rounded off, so a 6 min budget stopped its tests at 3 min 59 s (gatefold#353). That was hidden while setup ended
before `setup` minutes, which leaves spare minutes, and showed when a slow boot used them up. A setup that ran past
`boot` minutes, so the tests could no longer get their whole budget, fails as infrastructure before any test runs.
"""
import io
import os
import signal
import subprocess
import sys
import tempfile
import time
from contextlib import redirect_stdout

GRACE = 120  # seconds before the step's end: the 90 s for the command to end, and a margin
SETTLE = 90


def run(seconds, argv, settle=SETTLE):
    seconds = max(1, int(seconds))
    # Its own process group, so the kill below also ends whatever it started that still holds the pipe open.
    child = subprocess.Popen(argv, start_new_session=True)
    forward = lambda sig, _: child.send_signal(sig)  # the runner's own cancel reaches the command
    signal.signal(signal.SIGINT, forward)
    signal.signal(signal.SIGTERM, forward)
    try:
        return child.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        pass
    print(f"::error::Still running {seconds // 60} min {seconds % 60} s in: stopping it so its results can be written and uploaded (gatefold#126)", flush=True)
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


def replay(text, pids_at, until, step=1.0, limit=None):
    """Feeds `text` to a LaunchWatch a line per `step` seconds of a fake clock, then waits to `until`; `pids_at(now)` is
    what pgrep finds then. Returns (the time it fired or None, its line)."""
    with tempfile.TemporaryDirectory() as scratch:
        path = os.path.join(scratch, "ui.log")
        now = [0.0]
        watch = LaunchWatch(path, "UDID", pids=lambda: pids_at(now[0]), **({"limit": limit} if limit else {}))
        assert watch.poll(0.0) is None, "a log not yet written is no launch"
        lines = text.splitlines(keepends=True)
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
    at, _ = replay(went_on, lambda now: [], 600)
    assert at is None or at < n + LAUNCH_LIMIT + 1, "an activity after the launch ends the watch"
    at, _ = replay(went_on.replace("    t =     1.72s     Launch bot.ouro.gatefold\n", ""), lambda now: [], 600)
    assert at is None, "an activity after the only launch: never stopped"
    # No launch at all (a test that hangs elsewhere): ci-within's time limit is the only stop.
    at, _ = replay(RECORDED.replace("Launch bot.ouro.gatefold", "Find the Target Application"), lambda now: [], 600)
    assert at is None, "no launch, no stop"
    # A launch line not yet written out in full is not read.
    at, _ = replay(RECORDED[:-80], lambda now: [21873] if 8 <= now < 14 else [], 300)
    assert at is None, "half a line is not a launch"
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
    assert f"::error title={LAUNCH_TITLE}::" in said.getvalue(), said.getvalue()


def selftest():
    start = time.monotonic()
    assert run(30, [sys.executable, "-c", "pass"]) == 0
    assert run(30, [sys.executable, "-c", "raise SystemExit(3)"]) == 3
    # Ends on SIGINT, as xcodebuild does.
    assert run(1, [sys.executable, "-c", "import time; time.sleep(60)"], settle=10) == 124
    # Ignores SIGINT, and has started a child of its own: both killed after the settle time.
    ignore = ("import signal, subprocess, sys, time; signal.signal(signal.SIGINT, signal.SIG_IGN); "
              "p = subprocess.Popen(['sleep', '60']); open(sys.argv[1], 'w').write(str(p.pid)); time.sleep(60)")
    with tempfile.TemporaryDirectory() as scratch:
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
    if len(argv) < 4 or argv[0] != "--until" or argv[2] != "--" or not argv[1].isdigit():
        print(__doc__, file=sys.stderr)
        return 2
    return run(int(argv[1]) - time.time() - GRACE, argv[3:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

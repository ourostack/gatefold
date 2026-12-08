#!/usr/bin/env python3
"""CI only: did a UI test run fail before any test started, for a reason in the machine, not the app?

    python3 -I scripts/ci-bootstrap.py why <ui.log>   # prints the reason and exits 0 if so; exits 1 if not
    python3 -I scripts/ci-bootstrap.py stopped <unit.log>   # exits 0 if our own stop (ci-within.py) ended the run
                                                            # with no test failed (below); 1 if not
    python3 -I scripts/ci-bootstrap.py crash <.ips>   # exits 0 if the crash is the runner's disk or Apple's
                                                      # accessibility monitor (below); 1 if not
    python3 -I scripts/ci-bootstrap.py lost <simdiskimaged.log> <.ips>   # exits 0 if the iOS runtime's disk went
                                                                         # away as the app crashed (below); 1 if not
    python3 -I scripts/ci-bootstrap.py --selftest

The hosted simulators often fail to start XCTest's runner: "Failed to install or launch the test runner" (Mach error
-308, "server died", or SpringBoard refusing the launch), the runner crashing or stalling "while preparing to run
tests", the device gone from xcodebuild's list ("Unable to find a device matching the provided destination"), or the
runner launched but never answered ("Failed to establish communication with the test runner"; run 46676547102).
gatefold#135 has a dozen of them since 2026-11-09, and main's App run at 15fe8ab lost 3 of its 7 red shards this way
(run 43799490331). None of them runs a line of the app. Erasing the device or booting another on the same host did not
help (#429's first run: the boot hung or the erase ran out of time), so the shard's step fails with a line that
scripts/ci-rerun-runner.py reads, and the shard runs again on a fresh runner. A run in which any test started is never
retried: its failure is the test's.
"""
import datetime
import importlib.util
import json
import os
import re
import sys

# A test that started: XCTest's case line, or Swift Testing's, which the unit tests (GatefoldTests) use.
STARTED = re.compile(r"^(?:Test Case '-\[\S+ \S+\]' started\.|\u25c7 (?:Test|Suite) .+ started\.)", re.M)

# What xcodebuild says when the runner never got going: scripts/ci-runner-faults.py's NEVER_STARTED, the one list.
def _faults():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ci-runner-faults.py")
    spec = importlib.util.spec_from_file_location("ci_runner_faults", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


REASONS = _faults().NEVER_STARTED


def why(log):
    """The reason, when the run failed before any test started for one of REASONS; else None."""
    if STARTED.search(log):
        return None
    for reason, pattern in REASONS:
        if pattern.search(log):
            return reason
    return None


# ci-within.py's line when it stops a test run at the step's time limit (gatefold#126), and a test that failed or crashed
# before it: XCTest's failed case or assertion, Swift Testing's failure lines (each starts with its cross), or xcodebuild
# restarting the tests after a crash.
STOPPED = re.compile(r"^::error::Still running (\d+ min \d+ s) in: stopping it", re.M)
FAILED = re.compile(r"Test Case '-\[\S+ \S+\]' failed|: error: -\[\S+ \S+\] :|^\u2718 |Restarting after unexpected exit", re.M)


def stop_reason(log):
    """The reason, when our own stop (ci-within.py) ended the run and no test had failed or crashed before it; else None.
    Main's run 46689373993 (job 142809689532) lost its Unit tests this way: its first test began 4 min 16 s into the
    step, not the usual 1 to 1.5 min, and the suite ran out of time mid-test with every test so far passed. The test in
    flight is only "canceled", which says nothing of its own. Any failure before the stop keeps the run the tests'."""
    m = STOPPED.search(log)
    if not m or FAILED.search(log):
        return None
    return f"our own stop ended the tests {m.group(1)} in, with no test failed"


def disk_fault(report):
    """The reason, when a crash report is the runner failing to read a file it had mapped: SIGBUS with
    KERN_MEMORY_ERROR (the kernel could not page the memory in) at an address in a "mapped file" region. Seen on the
    xcode-27 image (macOS 27.2 26B123) in the app and in the UI-test runner alike, inside dyld or code pages, on
    #429, #435 and main's run at 3e20f75. Any other crash, a KERN_MEMORY_ERROR outside a mapped file included, is
    None: it stays the app's."""
    try:
        d = json.loads(report.split("\n", 1)[1])
    except (IndexError, ValueError):
        return None
    exc = d.get("exception") or {}
    if exc.get("signal") != "SIGBUS" or "KERN_MEMORY_ERROR" not in (exc.get("subtype") or ""):
        return None
    region = next((l for l in (d.get("vmRegionInfo") or "").splitlines() if l.lstrip().startswith("--->")), "")
    if not re.match(r"\s*--->\s+mapped file\s", region):
        return None
    return f"{exc['subtype']} in a mapped file: the runner could not read it back"


# The queue Apple's accessibility runtime scans the process's loaded images on, and its code.
MONITOR_QUEUE = "AXBinaryMonitorQueue"
MONITOR = "AXBinaryMonitor"


def accessibility_fault(report):
    """The reason, when a crash report is Apple's accessibility image monitor crashing on its own queue: the crashing
    thread is on AXBinaryMonitorQueue, runs AXBinaryMonitor's code, and neither it nor the exception it threw has a frame
    in the app (gatefold#695). It reads dyld's image paths without copying them and scans them on that queue, and the
    images changed under it: an NSRangeException from characterAtIndex: (run 46175055588) or a wild pointer in CFRetain
    (run 43737992755). It runs only with accessibility on, as XCUITest keeps it. Any other crash is None: it stays the
    app's."""
    try:
        d = json.loads(report.split("\n", 1)[1])
        images = d.get("usedImages") or []
        thread = next(t for t in d.get("threads") or [] if t.get("triggered"))
    except (IndexError, ValueError, StopIteration, AttributeError):
        return None
    if thread.get("queue") != MONITOR_QUEUE:
        return None
    frames = (thread.get("frames") or []) + (d.get("lastExceptionBacktrace") or [])

    def image(frame):
        i = frame.get("imageIndex")
        return (images[i].get("name") or "") if isinstance(i, int) and 0 <= i < len(images) else ""
    if any(image(f).startswith("Gatefold") for f in frames):
        return None
    if not any(MONITOR in (f.get("symbol") or "") for f in frames):
        return None
    return f"Apple's accessibility code ({MONITOR}) crashed on its own queue, with no app frame"


# simdiskimaged's line when a mounted runtime image goes away without being asked to (an unmount it was asked for
# logs "Disk unmount requested" first, and only "Volume at ... is gone"). Only an iOS runtime counts: the runner image
# unmounts watchOS and tvOS runtimes on its own while the tests run.
DISAPPEARED = re.compile(r"^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d(?:\.\d+)?)Z\s.*Disk disappeared at (\S*(?:iPhoneOS\.SimulatorRuntime|/iOS_)\S*?),?\s", re.M)
# gatefold#440: the disk was logged gone 2.6 s and 8.1 s after Gatefold crashed (the processes that read it fail
# first), so the window reaches both ways.
WINDOW = 30


def runtime_lost(diskimaged, report):
    """The reason, when simdiskimaged.log (from the result bundle's diagnostics) shows an iOS simulator runtime's disk
    disappearing within WINDOW seconds of the report's crash. With it gone, the app dies however its next read of the
    runtime fails: a SIGABRT when libobjc cannot dlopen its trampolines, a SIGSEGV with no app frame (gatefold#440, run
    43870503829), or a SIGBUS. Any crash without that line nearby is None: it stays the app's."""
    try:
        d = json.loads(report.split("\n", 1)[1])
        crashed = datetime.datetime.strptime(d["captureTime"][:19], "%Y-%m-%d %H:%M:%S")
    except (IndexError, ValueError, KeyError, TypeError):
        return None
    for when, path in DISAPPEARED.findall(diskimaged):
        gone = datetime.datetime.strptime(when[:19], "%Y-%m-%d %H:%M:%S")
        if abs((gone - crashed).total_seconds()) <= WINDOW:
            return f"the simulator's iOS runtime disk disappeared at {when}Z ({path.rsplit('/', 1)[-1]})"
    return None


def selftest():
    launch = ("xcodebuild: error: Failed to install or launch the test runner. (Underlying Error: The operation "
              "couldn't be completed. (Mach error -308 - (ipc/mig) server died))\n** TEST EXECUTE FAILED **\n")
    boot = ("Early unexpected exit, operation never finished bootstrapping - no restart will be attempted. (Underlying "
            "Error: The test runner crashed while preparing to run tests: GatefoldUITests-Runner)\n")
    gone = ("xcodebuild: error: Unable to find a device matching the provided destination specifier:\n"
            "\t\t{ platform:iOS Simulator, arch:arm64, id:36DBF76A-7131-4B1E-8224-FEDB053EEAFA }\n")
    stalled = "The test runner timed out while preparing to run tests\n"
    started = "Test Case '-[GatefoldUITests.FineTuneTapUITests testATapOnTheRowsNameChangesItsSwitch]' started.\n"
    failed = ("/x/ReviewerChecksUITests.swift:355: error: -[GatefoldUITests.ReviewerChecksUITests "
              "testPageNumbersAreOnOrOffInEveryBook] : XCTAssertTrue failed\n")
    # Main's App run 46238422178, Unit tests (job 141273691229): the end of its log, as xcodebuild wrote it.
    unit = ("2026-11-29 08:00:37.072 xcodebuild[44293:112237] [MT] IDELaunchReport: f282378276616240:f282378276616a00:"
            "Launching GatefoldTests Finished with error: The operation couldn\u2019t be completed. (Mach error -308 - "
            "(ipc/mig) server died)\nTesting failed:\n\tThe operation couldn\u2019t be completed. (Mach error -308 - "
            "(ipc/mig) server died)\n\tGatefold encountered an error (Failed to install or launch the test runner. "
            "(Underlying Error: The operation couldn\u2019t be completed. (Mach error -308 - (ipc/mig) server died)))\n\n"
            "** TEST EXECUTE FAILED **\n\nTesting started\n")
    # Swift Testing's lines (main's run 46231132252, job 141248439117).
    swift = "\u25c7 Test aTurnIntoTheNextChapterWithNoWordsReadPutsBackItsStart() started.\n"
    swift_failed = ("\u2718 Test aTurnIntoTheNextChapterWithNoWordsReadPutsBackItsStart() recorded an issue at "
                    "PlaceTests.swift:40:9: Expectation failed\n\u2718 Test run with 1 test failed\n")
    # Main's App run 46676547102 at a5c05bf4, ipad-taps-edges (job 142749966827): the end of its ui.log. XCTest's runner
    # launched but never answered xcodebuild, 31 s in, before any test began.
    channel = ("2026-12-01 15:31:09.890 xcodebuild[10961:41751] [MT] IDETestOperationsObserverDebug: 31.475 elapsed -- "
               "Testing started completed.\n\nTest session results, code coverage, and logs:\n\t/Users/runner/work/_temp/"
               "ui.xcresult\n\nTesting failed:\n\tGatefoldUITests-Runner encountered an error (Failed to establish "
               "communication with the test runner. (Underlying Error: Channel disconnected))\n\n** TEST EXECUTE FAILED "
               "**\n\nTesting started\n")
    # Main's App run 47944536245 at 4ed87082, Unit tests (iPhone Duo) (job 147073743830): the simulator's service hub
    # couldn't be blessed, and 341 s later the test host was killed before XCTest connected to it. No test started.
    killed = ("2026-12-07 23:51:54.395 xcodebuild[6607:30282]  iOSSimulator: <DVTiPhoneSimulator, gatefold-duo> unable "
              "to connect to \"com.apple.instruments.deviceservice.lockdown\" (DTServiceHubClient failed to bless service "
              "hub for simulator gatefold-duo)\n2026-12-07 23:57:21.188 xcodebuild[6607:28702] [MT] "
              "IDETestOperationsObserverDebug: 341.468 elapsed -- Testing started completed.\n\nTesting failed:\n\tGatefold "
              "encountered an error (Test crashed with signal term before establishing connection.)\n\n** TEST EXECUTE "
              "FAILED **\n")
    cases = [
        (killed, "the test host was killed before XCTest connected to it"),
        # The same words after a test began stay that test's failure.
        (swift + killed, None),
        (started + killed, None),
        (channel, "the test runner never connected"),
        # A disconnect after a test began stays the test's failure.
        (started + channel, None),
        (swift + channel, None),
        (unit, "the test runner could not be installed or launched"),
        # The unit tests' strict rule: once any test has started, whether XCTest's or Swift Testing's, a failure is the
        # test's and is never retried, whatever follows it.
        (swift + unit, None),
        (swift + swift_failed + "** TEST FAILED **\n", None),
        (swift + swift_failed, None),
        (launch, "the test runner could not be installed or launched"),
        (boot, "the test runner never finished starting"),
        (stalled, "the test runner timed out while starting"),
        (gone, "the simulator was gone from xcodebuild's devices"),
        # Once a test has started, a failure is the test's, whatever follows it.
        (started + launch, None),
        (started + boot, None),
        (started + failed, None),
        ("", None),
        ("** TEST EXECUTE FAILED **\n", None),
    ]
    bad = 0
    for log, want in cases:
        got = why(log)
        if got != want:
            bad += 1
            print(f"FAIL: {log[:70]!r}: got {got!r}, want {want!r}")
    # Main's App run 46689373993 at f37bcb36, Unit tests (job 142809689532): ci-within.py's stop fired 19 min 22 s in,
    # mid-suite, with every test so far passed. Its unit.log, trimmed to the lines that are read.
    stop = "::error::Still running 19 min 22 s in: stopping it so its results can be written and uploaded (gatefold#126)\n"
    passed = ("\u25c7 Test aReflowWhileTheSlipIsUpLoadsTheWaitingPageAgain() started.\n\u2714 Test "
              "aReflowWhileTheSlipIsUpLoadsTheWaitingPageAgain() passed after 0.351 seconds.\n")
    inflight = "\u25c7 Test theSwapIsTheLandingAndTheOpeningSettleNeverPullsBack() started.\n"
    interrupted = ("Testing started\n2026-12-01 17:11:20.800 xcodebuild[5026:22708] [MT] IDETestOperationsObserverDebug: "
                   "1221.360 elapsed -- Testing started completed.\n\n** TEST EXECUTE INTERRUPTED **\n")
    xctest_failed = "Test Case '-[GatefoldTests.ChromeSymbolTests testA]' failed (0.2 seconds).\n"
    crashed = "Restarting after unexpected exit, crash, or test timeout in GatefoldTests; summary will include totals from previous launches.\n"
    halted = stop_reason
    stops = [
        (swift + passed + stop + inflight + interrupted, "our own stop ended the tests 19 min 22 s in, with no test failed"),
        (stop + interrupted, "our own stop ended the tests 19 min 22 s in, with no test failed"),
        # A test that failed or crashed before the stop: the failure is the test's.
        (swift + swift_failed + passed + stop + inflight + interrupted, None),
        (started + failed + stop + interrupted, None),
        (xctest_failed + stop + interrupted, None),
        (swift + crashed + stop + interrupted, None),
        # No stop of ours: the step's other failures are not this.
        (swift + passed + inflight + interrupted, None),
        (swift + swift_failed, None),
        (unit, None),
        ("", None),
    ]
    for log, want in stops:
        got = halted(log)
        if got != want:
            bad += 1
            print(f"FAIL: stop_reason {log[-90:]!r}: got {got!r}, want {want!r}")
    def ips(exception, arrow):
        body = {"exception": exception, "vmRegionInfo": "0x105430000 is in 0x105430000-0x105440000;\n"
                "      REGION TYPE   START - END\n      __LINKEDIT   105420000-105430000 [ 64K] r--/rwx\n" + arrow}
        return '{"app_name":"Gatefold"}\n' + json.dumps(body)
    bus = {"type": "EXC_BAD_ACCESS", "signal": "SIGBUS", "subtype": "KERN_MEMORY_ERROR at 0x0000000105430000"}
    mapped = "--->  mapped file                 105430000-105440000    [   64K] r-x/rwx SM=COW  Object_id=dc641189"
    heap = "--->  MALLOC_SMALL                105430000-105440000    [   64K] rw-/rwx SM=PRV"
    crashes = [
        (ips(bus, mapped), True),  # GatefoldUITests-Runner-2026-11-16-085254.ips, #429
        (ips(bus, heap), False),  # the same fault in the app's own memory is the app's
        (ips({"type": "EXC_BAD_ACCESS", "signal": "SIGBUS", "subtype": "KERN_PROTECTION_FAILURE at 0x1"}, mapped), False),
        (ips({"type": "EXC_BREAKPOINT", "signal": "SIGTRAP"}, mapped), False),  # a Swift trap, as #436
        ("not a report", False),
    ]
    for report, want in crashes:
        if bool(disk_fault(report)) != want:
            bad += 1
            print(f"FAIL: crash {report[-90:]!r}: want {want}")
    # gatefold#440, run 43870503829: simdiskimaged.log from each shard's result bundle and the Gatefold report's
    # timing and exception, trimmed.
    taps_log = (
        "2026-11-16 13:21:42.851Z   Info     Volume at /Library/Developer/CoreSimulator/Volumes/watchOS_24R362 is gone, "
        "cancelling any dyld cache updates under it\n"
        "2026-11-16 13:23:36.623Z   Info     Skipping Mobile Asset purge for /System/Library/AssetsV2/com_apple_MobileAsset_"
        "appleTVOSSimulatorRuntime/f6a3a9321156c52c0d245f50953d9867b2b139ab.asset/AssetData; another runtime registration "
        "still references this asset\n"
        "2026-11-16 13:23:53.304Z   Info     Disk disappeared at /private/var/run/com.apple.security.cryptexd/mnt/com.apple."
        "iPhoneOS.SimulatorRuntime-v24.1.434.0.a8xtfK, cancelling any dyld cache updates\n"
        "2026-11-16 13:23:53.362Z   Info     Volume at /private/var/run/com.apple.security.cryptexd/mnt/com.apple.iPhoneOS."
        "SimulatorRuntime-v24.1.434.0.a8xtfK is gone, cancelling any dyld cache updates under it\n")
    shelf_log = (
        "2026-11-16 13:46:16.473Z   Info     Disk disappeared at /private/var/run/com.apple.security.cryptexd/mnt/com.apple."
        "iPhoneOS.SimulatorRuntime-v24.1.434.0.17Td8m, cancelling any dyld cache updates\n"
        "2026-11-16 13:46:18.606Z   Info     Disk disappeared at /private/var/run/com.apple.security.cryptexd/mnt/com.apple."
        "XROS.SimulatorRuntime-v24.13.362.0.hvn3UY, cancelling any dyld cache updates\n")
    watch_log = (  # an unmount of another platform's runtime, as the runner image does mid-run
        "2026-11-16 13:23:50.000Z   Info     Disk disappeared at /private/var/run/com.apple.security.cryptexd/mnt/com.apple."
        "watchOS.SimulatorRuntime-v24.13.362.0.Ab12Cd, cancelling any dyld cache updates\n")
    def at(when, exception, termination):
        return ('{"app_name":"Gatefold","timestamp":"' + when[:19] + '.00 +0000","bug_type":"309"}\n'
                + json.dumps({"captureTime": when, "exception": exception, "termination": termination}))
    abort = {"codes": "0x0000000000000000, 0x0000000000000000", "type": "EXC_CRASH", "signal": "SIGABRT"}
    objc = {"namespace": "OBJC", "flags": 646, "code": 1}
    taps = at("2026-11-16 13:23:45.1886 +0000", abort, objc)  # Gatefold-2026-11-16-132347.ips
    shelf = at("2026-11-16 13:46:13.8986 +0000",  # Gatefold-2026-11-16-134615.0004.ips
               {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV", "subtype": "KERN_INVALID_ADDRESS at 0x0000000000000008"},
               {"namespace": "SIGNAL", "code": 11, "indicator": "Segmentation fault: 11"})
    losses = [
        (taps_log, taps, True),  # 8.1 s before the disk was logged gone
        (shelf_log, shelf, True),  # 2.6 s before
        (taps_log, shelf, False),  # the same disk loss 22 minutes earlier
        (watch_log, taps, False),  # another platform's runtime going
        (taps_log.split("2026-11-16 13:23:53.304Z")[0], taps, False),  # a SIGABRT with no disk loss stays the app's
        ("", taps, False),
        (taps_log, "not a report", False),
    ]
    for log, report, want in losses:
        if bool(runtime_lost(log, report)) != want:
            bad += 1
            print(f"FAIL: lost {report[-60:]!r} with {log[-90:]!r}: want {want}")
    # gatefold#695: Apple's accessibility image monitor crashing on its own queue, trimmed to what is read.
    def monitor(queue, frames, thrown=()):
        images = [{"name": "CoreFoundation"}, {"name": "Foundation"}, {"name": "AXCoreUtilities"},
                  {"name": "libdispatch.dylib"}, {"name": "Gatefold.debug.dylib"}, {}]
        index = {i.get("name"): n for n, i in enumerate(images)}
        def stack(names):
            return [{"imageIndex": index.get(image, 5), "symbol": symbol} if symbol else {"imageIndex": index.get(image, 5)}
                    for image, symbol in names]
        body = {"exception": {"type": "EXC_CRASH", "signal": "SIGABRT"}, "usedImages": images,
                "threads": [{"queue": "com.apple.main-thread", "frames": stack([("Gatefold.debug.dylib", "main")])},
                            {"triggered": True, "queue": queue, "frames": stack(frames)}]}
        if thrown:
            body["lastExceptionBacktrace"] = stack(thrown)
        return '{"app_name":"Gatefold"}\n' + json.dumps(body)
    block = ("AXCoreUtilities", "__52-[AXBinaryMonitor _processLoadedImagesMatchingName:]_block_invoke")
    drain = ("libdispatch.dylib", "_dispatch_lane_serial_drain")
    # Gatefold-2026-11-28-190032.ips, run 46175055588: an NSRangeException thrown out of the scan.
    ranged = [("CoreFoundation", "-[__NSCFString characterAtIndex:]"),
              ("AXCoreUtilities", "-[AXBinaryMonitor _loadedImagePathsMatchingName:]"), block, drain]
    # Gatefold-2026-11-15-173605.ips, run 43737992755: a wild pointer in the same block.
    wild = [("CoreFoundation", "CFRetain"), ("CoreFoundation", "CFStringCreateMutableWithExternalCharactersNoCopy"),
            ("Foundation", "-[NSString commonPrefixWithString:options:]"), block, drain]
    monitors = [
        (monitor("AXBinaryMonitorQueue", [("libc++abi.dylib", "__cxa_throw")] + ranged, thrown=ranged), True),
        (monitor("AXBinaryMonitorQueue", wild), True),
        (monitor("AXBinaryMonitorQueue", [(None, None)] + wild), True),  # an unsymbolicated Apple frame
        # Any app frame on the crashing thread, or in what it threw, keeps it the app's.
        (monitor("AXBinaryMonitorQueue", wild[:3] + [("Gatefold.debug.dylib", "ReaderModel.captureAnchor()")] + wild[3:]), False),
        (monitor("AXBinaryMonitorQueue", ranged, thrown=[("Gatefold.debug.dylib", "closure #1 in ReaderModel.load()")] + ranged), False),
        (monitor("com.apple.main-thread", wild), False),  # the monitor's code, but not on its queue
        (monitor("AXBinaryMonitorQueue", [("CoreFoundation", "CFRetain"), drain]), False),  # its queue, not its code
        (ips(bus, mapped), False),
        ("not a report", False),
    ]
    for report, want in monitors:
        if bool(accessibility_fault(report)) != want:
            bad += 1
            print(f"FAIL: accessibility {report[-120:]!r}: want {want}")
    total = len(cases) + len(stops) + len(crashes) + len(losses) + len(monitors)
    print(f"{total - bad} of {total} passed")
    return 1 if bad else 0


def main(argv):
    if argv == ["--selftest"]:
        return selftest()
    if len(argv) == 2 and argv[0] == "why":
        try:
            with open(argv[1], errors="replace") as f:
                reason = why(f.read())
        except OSError as e:
            print(f"no log to read ({e})", file=sys.stderr)
            return 1
        if reason:
            print(reason)
            return 0
        return 1
    if len(argv) == 2 and argv[0] == "stopped":
        try:
            with open(argv[1], errors="replace") as f:
                reason = stop_reason(f.read())
        except OSError as e:
            print(f"no log to read ({e})", file=sys.stderr)
            return 1
        if reason:
            print(reason)
            return 0
        return 1
    if len(argv) == 2 and argv[0] == "crash":
        try:
            with open(argv[1], errors="replace") as f:
                report = f.read()
                reason = disk_fault(report) or accessibility_fault(report)
        except OSError:
            return 1
        if reason:
            print(reason)
            return 0
        return 1
    if len(argv) == 3 and argv[0] == "lost":
        try:
            with open(argv[1], errors="replace") as f, open(argv[2], errors="replace") as g:
                reason = runtime_lost(f.read(), g.read())
        except OSError:
            return 1
        if reason:
            print(reason)
            return 0
        return 1
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

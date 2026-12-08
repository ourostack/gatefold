#!/usr/bin/env python3
"""CI only: a simulator that boots while the job does other work.

    python3 -I scripts/ci-simulator.py start <name> "<device name prefix>"   # e.g. "iPad Pro 13-inch", "iPhone Duo"
    python3 -I scripts/ci-simulator.py wait <name> "<device name prefix>" [s] # wait for it (default 1200 s)
    python3 -I scripts/ci-simulator.py settle <runtime identifier> [s]        # wait for its image to settle (900 s)
    python3 -I scripts/ci-simulator.py key "<device name prefix>"            # key=<its warm device's cache key>, restore=<its fallback prefix>
    python3 -I scripts/ci-simulator.py quiet <udid>                          # remove a booted device's first-boot jobs
    python3 -I scripts/ci-simulator.py --selftest

`start` picks the newest iOS runtime the image already has that offers that device and is no newer than the selected
Xcode's simulator SDK (an iPhone on iOS 27.2 beside Xcode 27.1 hung booting twice, spoonjoy-apple#218), then runs
.github/scripts/boot-sim.sh, the one place the boot and its escalating retries live (#57), in a detached process. It
returns at once, so the job downloads the build while the simulator boots.

`wait` waits for boot-sim.sh with its own limit, writes UDID and DESTINATION to $GITHUB_ENV, and fails with
boot-sim.sh's log, as "Simulator did not boot", when it failed or did not finish. The limit counts from `start`, so
the time spent downloading meanwhile counts toward it; a boot that has finished is read even when the wait starts after
the limit (the unit job's Release build can outlast it, #78). A boot has taken 10 min on a hosted runner, and boot-sim.sh
bounds its bootstatus at 7 min in all so a hang falls through to its next attempt; the wait step's own timeout is longer.
It asks in 60 s slices, so a bootstatus that missed the end of the boot costs one slice, not the 7 min.

Before it passes, `wait` checks that the device is still Booted and its runtime is still listed as available: a
runtime that fails to mount ("Malformed bundle") can vanish after the boot, and the test launch then fails with
"runtime path not found" (gatefold#71). If not, it runs boot-sim.sh once more for a fresh device, on the time left.
`erase <name> <udid>` is the cold step's erase: shutdown, erase, boot and bootstatus, each bounded, then the same
check; if the runtime went, one fresh device erased the same way. It prints the UDID to test on.
Every boot disables the first-boot jobs in .github/scripts/quiet-sim.labels (gatefold#404), and once a device passes
its check, `wait` and `erase` remove any still loaded (gatefold#209) on the step's time left, so XCUITest does not
launch the app inside the first boot's load. The disable at boot does not keep them off; the removal does. One
`launchctl bootout` removes every job whose plist is in the runtime, and the rest go one by one, QUIET_PARALLEL at a
time, to finish on a loaded runner (see `bootout` and `quiet`).
Offline test: bash scripts/test-ci-simulator.sh (a fake xcrun and boot-sim.sh; no simulator).

Before it boots, `start` waits until the runtime's image has settled (`settle`), and every other job that boots a
simulator calls `settle` too, so this is the one place the rule lives. On some fresh hosted runners the runtime's
cryptex mount fails when the job starts, and simdiskimaged mounts a stand-in copy of the same image from
/Library/Developer/CoreSimulator/Volumes/. Minutes later it registers the image again as a cryptex ("Image is a
duplicate of existing image - preferring cryptex variant"), tears the stand-in down and mounts the cryptex. A device
booted on the stand-in loses its runtime under the tests: "runtime path not found", "Test crashed with signal bus",
Mach error -308, "Failed to install or launch the test runner" (gatefold#71, #329, #440, #469). In job 134323696516
iOS 27.1 started on the stand-in; the cryptex copy appeared 5 min in, the stand-in went at 10 min and the cryptex was
mounted at 13.7 min, after the tests had already failed. `settle` reads `simctl runtime list -j` and waits while the
runtime's image is not Ready, has two images of one build, or is mounted anywhere but its cryptex
(/private/var/run/com.apple.security.cryptexd/mnt/). On the four probe runners of run 44177949522 iOS 27.1 was a Ready
cryptex from the start and stayed one for 25 min, so there it does not wait. It waits only on the event, never a fixed
time, up to 900 s, and then fails as "The runner, not the app", before any boot, so the job doesn't spend its test
time on a runtime that is about to move. A listing that doesn't answer never holds the boot.

`key` prints the Actions cache key of the warm device for what `start` would boot (its device type, runtime build, the
Xcode build, the CPU, the first-boot jobs boot-sim.sh disables and the ISO week), and that device type and runtime. A job that restored that device passes its set to boot-sim.sh as $BOOT_SIM_WARM_SET, and
boot-sim.sh clones and boots it first (gatefold#533); a fresh device from `wait` or `erase` never uses it.

A prefix that is a whole device name ("iPhone Duo") picks that device only, never a sibling such as "iPhone Duo Pro".
"""
import hashlib
import json
import os
import platform
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import redirect_stdout
from pathlib import Path

BOOT_SIM = Path(os.environ.get("CI_SIMULATOR_BOOT_SIM")
                or Path(__file__).resolve().parent.parent / ".github" / "scripts" / "boot-sim.sh")


def state_dir():
    d = Path(os.environ.get("RUNNER_TEMP") or tempfile.gettempdir()) / "ci-simulator"
    d.mkdir(parents=True, exist_ok=True)
    return d


def version(v):
    return [int(p) for p in v.split(".")]


def pick(runtimes, prefix, sdk):
    """(runtime identifier, device type identifier): the newest runtime at or below the SDK that offers the device."""
    top = version(sdk)[:2]
    fits = [r for r in runtimes
            if r.get("platform") == "iOS" and r.get("isAvailable") and version(r["version"])[:2] <= top
            and any(d["name"].startswith(prefix) for d in r.get("supportedDeviceTypes", []))]
    if not fits:
        raise SystemExit(f"ci-simulator: no available iOS runtime at or below the iOS {sdk} SDK offers {prefix!r}")
    r = max(fits, key=lambda r: version(r["version"]))
    kinds = [d for d in r["supportedDeviceTypes"] if d["name"].startswith(prefix)]
    exact = [d for d in kinds if d["name"] == prefix]
    return r["identifier"], sorted(d["identifier"] for d in (exact or kinds))[-1]


SETTLE_NAP = 10


CRYPTEX_MOUNTS = "/com.apple.security.cryptexd/mnt/"


def pending(images, runtime):
    """Why the runtime's image may still move (not Ready, two images of one build, or mounted from a stand-in, not its
    cryptex), or None."""
    mine = [v for v in images.values() if v.get("runtimeIdentifier") == runtime]
    for v in mine:
        if v.get("state") != "Ready":
            return f"an image of {runtime} (build {v.get('build')}) is {v.get('state')}"
    builds = [v.get("build") for v in mine]
    for b in sorted(set(builds), key=str):
        if builds.count(b) > 1:
            return f"{runtime} has {builds.count(b)} images of build {b}"
    for v in mine:
        if CRYPTEX_MOUNTS not in (v.get("mountPath") or ""):
            return f"{runtime} is mounted from {v.get('mountPath') or 'nowhere'}, not its cryptex"
    return None


def runtime_images():
    """`simctl runtime list -j`, or None when it doesn't answer."""
    try:
        out = subprocess.run(["xcrun", "simctl", "runtime", "list", "-j"], capture_output=True, text=True, timeout=60)
        return json.loads(out.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def settle(runtime, limit=None, images=runtime_images, clock=time.time, nap=time.sleep):
    """Seconds waited until the runtime's image settled; None when it hadn't by the limit."""
    limit = setting("CI_SIMULATOR_SETTLE_LIMIT", "900") if limit is None else limit
    began = clock()
    said = None
    while True:
        listed = images()
        why = pending(listed, runtime) if isinstance(listed, dict) else None
        waited = clock() - began
        if why is None:
            if said:
                print(f"::notice title=Runtime settled::{runtime} settled after {int(waited)} s ({said}); booting now.",
                      flush=True)
            else:
                print(f"{runtime} is settled (a Ready cryptex); booting now.", flush=True)
            return waited
        if said is None:
            said = why
            print(f"Waiting for {runtime} to settle before booting: {why}", flush=True)
        if waited >= limit:
            print(f"::error title=The runner, not the app::{runtime} had not settled after {int(waited)} s ({why}). "
                  "simdiskimaged was still moving its image, so no simulator was booted and no app code ran.",
                  flush=True)
            return None
        nap(min(SETTLE_NAP, max(1, limit - waited)))


UNSETTLED = 98  # <name>.status when `settle` reached its limit


def start(name, prefix):
    sdk = subprocess.run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], capture_output=True, text=True,
                         check=True, timeout=60).stdout.strip()
    listing = subprocess.run(["xcrun", "simctl", "list", "runtimes", "-j"], capture_output=True, text=True,
                             check=True, timeout=120).stdout
    runtime, kind = pick(json.loads(listing)["runtimes"], prefix, sdk)
    print(f"Booting {kind} on {runtime} (simulator SDK {sdk})")
    d = state_dir()
    (d / f"{name}.started").write_text(f"{time.time()}\n")
    (d / f"{name}.plan").write_text(json.dumps({"kind": kind, "runtime": runtime, "prefix": prefix, "sdk": sdk}))
    # Detached, so it outlives this step: it waits for the runtime to settle, then boots. The UDID goes to
    # <name>.udid, boot-sim.sh's exit code to <name>.status (UNSETTLED when the runtime never settled).
    subprocess.Popen(
        ["sh", "-c", f'"$6" -I "$7" settle "$4" || {{ echo {UNSETTLED} > "$5.status"; exit; }}; '
         '"$1" "$2" "$3" "$4" > "$5.udid"; echo $? > "$5.status"', "boot",
         str(BOOT_SIM), name, kind, runtime, str(d / name), sys.executable, str(Path(__file__).resolve())],
        stdout=open(d / f"{name}.log", "ab"), stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
        start_new_session=True)


def warm_key(runtimes, prefix, sdk, xcode, machine, labels, week):
    """The Actions cache key of the warm device (gatefold#533), and the device type and runtime it is: the device
    `start` would boot, by its runtime build, the Xcode build and the CPU, so a new runner image misses and boots fresh;
    by the first-boot jobs boot-sim.sh disables (`labels`, `labels_key`), which shape the seed; by
    the ISO week, so a bad seed is replaced within a week; and by the seed's recipe (`warm-sim-2`: saved once its
    first-boot work quieted, warm-sim.yml), so a seed made the old way is restored only after every new one misses
    (`key_output`)."""
    runtime, kind = pick(runtimes, prefix, sdk)
    build = next(r.get("buildversion") or "" for r in runtimes if r.get("identifier") == runtime)
    if not build or not xcode:
        raise SystemExit(f"ci-simulator: no build to key the warm {prefix!r} by (runtime {build!r}, Xcode {xcode!r})")
    return f"warm-sim-2-{machine}-{kind}-{build}-xcode-{xcode}-quiet-{labels}-{week}", kind, runtime


def key(prefix):
    sdk = subprocess.run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], capture_output=True, text=True,
                         check=True, timeout=60).stdout.strip()
    listing = subprocess.run(["xcrun", "simctl", "list", "runtimes", "-j"], capture_output=True, text=True,
                             check=True, timeout=120).stdout
    version = subprocess.run(["xcodebuild", "-version"], capture_output=True, text=True, check=True, timeout=60).stdout
    xcode = next((line.split()[-1] for line in version.splitlines() if line.startswith("Build version")), "")
    return warm_key(json.loads(listing)["runtimes"], prefix, sdk, xcode, platform.machine(), labels_key(),
                    time.strftime("%G-W%V", time.gmtime()))


def key_output(k, kind, runtime):
    """`key`'s lines for $GITHUB_OUTPUT, with `restore`: the key up to its labels and week. A shard whose exact key
    misses (a new quiet-sim.labels, a new ISO week, before warm-sim.yml has saved that seed) restores the newest warm
    device of the same type, runtime, Xcode and CPU instead of booting a new one, whose first boot runs the runner into
    swap (gatefold#404). boot-sim.sh still boots it with this checkout's labels disabled, and `quiet` removes them.
    `restore_before`, tried last, is the same prefix for a seed saved the old way, as soon as it booted (`warm-sim-1`):
    until warm-sim.yml has saved one the new way, which a pull request's and the merge queue's runs can't read (only
    main's), a clone that repeats some of its first boot still beats a first boot."""
    restore = f"{k.rsplit('-quiet-', 1)[0]}-quiet-"
    before = "warm-sim-1-" + restore.removeprefix("warm-sim-2-")
    return f"key={k}\nkind={kind}\nruntime={runtime}\nrestore={restore}\nrestore_before={before}"


UI_TESTS = Path(__file__).resolve().parent.parent / ".github" / "workflows" / "ui-tests.yml"


def warm_restore_problems(text):
    """What in ui-tests.yml keeps a shard from booting the nearest warm device when its own key misses."""
    bad = []
    if not re.search(r"restore-keys: \|\n\s+\$\{\{ steps\.warm-key\.outputs\.restore \}\}\n"
                     r"\s+\$\{\{ steps\.warm-key\.outputs\.restore_before \}\}\n", text):
        bad.append("the warm restore's `restore-keys` are not `${{ steps.warm-key.outputs.restore }}` and then "
                   "`${{ steps.warm-key.outputs.restore_before }}`, one per line")
    if "steps.warm.outputs.cache-hit" in text:
        bad.append("a step reads steps.warm.outputs.cache-hit, which is false on a restore-keys match: read "
                   "steps.warm.outputs.cache-matched-key")
    return bad


def wait_boot(name, limit, clock=time.time, nap=time.sleep):
    """boot-sim.sh's exit code, or None if it has not finished within the limit, counted from `start`."""
    status = state_dir() / f"{name}.status"
    started = state_dir() / f"{name}.started"
    end = (float(started.read_text()) if started.exists() else clock()) + limit
    said = clock()
    while True:
        # Read before the deadline check: a job that builds past the limit while the boot finishes must
        # still see it (#78: 8 of 9 "did not finish" reports came from a boot that had already finished).
        if status.exists() and status.read_text().strip():
            return int(status.read_text().strip())
        if clock() >= end:
            return None
        # A line a minute: every job GitHub cancelled from outside had sat 10 to 15 min in a silent wait (gatefold#404).
        if clock() - said >= 60:
            said = clock()
            print(f"still booting {name}: {int(end - said)} s left", flush=True)
        nap(2)


def outcome(code, udid, limit):
    if code is None:
        return f"boot-sim.sh did not finish within {limit} s"
    if code == UNSETTLED:
        return "the runtime never settled, so nothing was booted (see the log above)"
    if code != 0:
        return f"boot-sim.sh exited {code}"
    return "booted" if udid else "boot-sim.sh printed no UDID"


def unready(udid, runtimes, devices):
    """Why a booted device can't take the tests yet, or None. The runtime can vanish after the boot ("Malformed
    bundle" while it mounts; the test launch then says "runtime path not found", gatefold#71)."""
    runtime = next((rt for rt, ds in devices.items() for d in ds if d.get("udid") == udid), None)
    if runtime is None:
        return f"{udid} is no longer listed"
    device = next(d for d in devices[runtime] if d.get("udid") == udid)
    state = device.get("state")
    if device.get("isAvailable") is False:
        return f"{udid} is unavailable ({device.get('availabilityError', 'no reason given')})"
    if state != "Booted":
        return f"{udid} is {state}, not Booted"
    if not any(r.get("identifier") == runtime and r.get("isAvailable") for r in runtimes):
        return f"its runtime {runtime} is no longer available"
    return None


def setting(name, default):
    """A number from the environment; unset or empty means the default."""
    return float(os.environ.get(name) or default)


BEGAN = time.time()
# The seconds this run may take: the step's own limit less a margin, from the workflow. Past it the step would be
# killed with no clear error, so what is left is checked before each bounded call (gatefold#74).
BUDGET = setting("CI_SIMULATOR_BUDGET", "inf")
MARGIN = 30  # kept to print the outcome and exit


class OutOfTime(Exception):
    pass


def left():
    return BEGAN + BUDGET - MARGIN - time.time()


def bounded(seconds):
    """A call's timeout, cut to what is left of the budget; OutOfTime when nothing is."""
    remaining = left()
    if remaining < 1:
        raise OutOfTime()
    return min(seconds, remaining)


def out_of_time(udid, doing):
    """The step's time ran out before the device was seen ready: it fails, with its own warning, never a kill.
    (A device is passed only on a check that answered Booted with its runtime available; no path runs out of
    time after such an answer, so out of time is always a failure, gatefold#74 review.)"""
    print(f"::warning title=Simulator check out of time::The step's time ran out {doing}; "
          f"{udid or 'the device'} was not seen Booted with its runtime available.")
    return f"the step's time ran out {doing}"


LIST_TRIES = 2  # a list that has not answered in this many tries says nothing about the device
LIST_TIMEOUT = setting("CI_SIMULATOR_LIST_TIMEOUT", "120")  # the offline test shortens it


def listing(what):
    """`simctl list <what> -j`, parsed, or None when it never answered in LIST_TRIES tries."""
    for n in range(1, LIST_TRIES + 1):
        try:
            out = subprocess.run(["xcrun", "simctl", "list", what, "-j"], capture_output=True, text=True,
                                 timeout=bounded(LIST_TIMEOUT))
            return json.loads(out.stdout)[what]
        except (OSError, subprocess.SubprocessError, ValueError, KeyError) as e:
            print(f"simctl list {what}, try {n} of {LIST_TRIES}: no answer ({e!r})")
    return None


def check(udid):
    """None when the device is ready, else why not. Only an answer can say a device is not ready: a list that
    times out after a clean boot is the machine being slow (run 42502520118 replaced a healthy iPad over one), so
    the device is kept, with a warning. When the step's time runs out it raises OutOfTime."""
    runtimes, devices = listing("runtimes"), listing("devices")
    if runtimes is None or devices is None:
        print(f"::warning title=Simulator check unanswered::simctl list did not answer in {LIST_TRIES} tries; "
              f"keeping {udid}, whose boot finished.")
        return None
    return unready(udid, runtimes, devices)


def export(udid):
    env = os.environ.get("GITHUB_ENV")
    if env:
        with open(env, "a") as f:
            f.write(f"UDID={udid}\nDESTINATION=platform=iOS Simulator,arch={platform.machine()},id={udid}\n")


# One full boot-sim.sh attempt, the slowest that passes: bootstatus 420 s in all (its slices, and its one early listing,
# count inside the 420) + the last slice's kill grace 5 + the listing 60 + its second ask 60 + the second bootstatus
# 90 + its grace 5 = 640 s, plus a second of $SECONDS rounding and up to 5 s of kill grace on each of the 4 bounded
# calls after the 420: about 664 s, rounded up to 680. A fresh device never starts
# with less (it would be killed mid-attempt). What must be left to try one at all: that, plus the two `quietly` calls
# (60 s each) and the runtime listing (120 s): 680 + 240 = 920 s. The offline test shortens both.
# They fit the workflow's budgets less the 30 s margin. The wait step (1740 s, so 1710): the boot is read at up to
# 1200 s and the check takes up to 2 listings x 2 tries x 120 s = 480 s, so a fresh device fits when the first boot
# and its check took up to 1710 - 920 = 790 s, as a typical 3 to 10 min boot does; past that it fails, out of time,
# with its own message. The erase (1800 s, so 1770): a typical erase and check (about 130 s), a fresh device (920 s)
# and its own erase and check (about 130 s) take about 1180 s; the worst case (1140 s of erase calls) fails the same way.
BOOT_ATTEMPT = setting("CI_SIMULATOR_BOOT_ATTEMPT", "680")
RETRY_RESERVE = setting("CI_SIMULATOR_RETRY_RESERVE", "920")


def quietly(*args):
    try:
        subprocess.run(["xcrun", "simctl", *args], capture_output=True, timeout=60)
    except (OSError, subprocess.SubprocessError):
        pass


def again(name, limit):
    """Run boot-sim.sh once more, in the foreground, for a fresh device. (udid, outcome)

    It picks the runtime afresh, so a runtime that has gone is passed over for the newest one still available. Its
    stderr goes to the log file, not a pipe: boot-sim.sh's watchdog `sleep` can outlive it holding stderr open, and
    reading a pipe would wait for that sleep."""
    d = state_dir()
    plan_file = d / f"{name}.plan"
    if not plan_file.exists():
        return "", "no record of what `start` booted"
    plan = json.loads(plan_file.read_text())
    kind, runtime = plan["kind"], plan["runtime"]
    try:
        listing = subprocess.run(["xcrun", "simctl", "list", "runtimes", "-j"], capture_output=True, text=True,
                                 timeout=bounded(120)).stdout
        runtime, kind = pick(json.loads(listing)["runtimes"], plan["prefix"], plan["sdk"])
    except (SystemExit, OSError, subprocess.SubprocessError, ValueError, KeyError) as e:
        print(f"Could not pick a runtime afresh ({e}); trying {runtime} again.")
    timeout = bounded(limit)
    if timeout < BOOT_ATTEMPT:
        return "", f"only {int(timeout)} s left, less than one boot attempt ({int(BOOT_ATTEMPT)} s), so no fresh device"
    print(f"Booting a fresh {kind} on {runtime}, within {int(timeout)} s")
    log = d / f"{name}-2.log"
    with open(log, "ab") as err:
        # Its own process group, so a timeout ends its bootstatus and watchdog too, not only its bash.
        # Never the warm device again: this is the fresh one (gatefold#533).
        env = {k: v for k, v in os.environ.items() if k != "BOOT_SIM_WARM_SET"}
        proc = subprocess.Popen([str(BOOT_SIM), f"{name}-2", kind, runtime], stdout=subprocess.PIPE, stderr=err,
                                stdin=subprocess.DEVNULL, start_new_session=True, env=env)
        try:
            stdout, _ = proc.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            for sig in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(proc.pid, sig)
                except ProcessLookupError:
                    break
                try:
                    proc.wait(timeout=5)
                    break
                except subprocess.TimeoutExpired:
                    pass
            print(log.read_text(errors="replace")[-4000:] if log.exists() else "")
            return "", f"the fresh device did not boot within {int(timeout)} s"
    print(log.read_text(errors="replace")[-4000:] if log.exists() else "")
    udid = stdout.decode(errors="replace").strip()
    return udid, outcome(proc.returncode, udid, int(timeout))


# Shutdown's bound is a setting so the offline test can make it hang. On a healthy runner an idle device shuts down in
# seconds; the one that hung past 120 s (job 129031300623) did so while `simctl list` hung too, so CoreSimulatorService
# was not answering: a longer bound or a second shutdown would only spend more of the step on the same stall.
QUIET_LABELS = Path(__file__).resolve().parent.parent / ".github" / "scripts" / "quiet-sim.labels"
# 42 removals at 3 to 9 s each, QUIET_PARALLEL at a time: about 40 to 100 s on a loaded runner, inside the limit.
QUIET_LIMIT = setting("CI_SIMULATOR_QUIET_LIMIT", "300")
QUIET_PARALLEL = int(setting("CI_SIMULATOR_QUIET_PARALLEL", "4"))
# The one bootout's bound, and the bounds of the two short asks around it (the runtime root, launchd's list).
QUIET_BATCH_CALL = setting("CI_SIMULATOR_QUIET_BATCH_CALL", "60")
QUIET_ASK_CALL = setting("CI_SIMULATOR_QUIET_ASK_CALL", "20")
# Each removal's own bound; a setting so the offline test can make one removal outlast it.
QUIET_CALL = setting("CI_SIMULATOR_QUIET_CALL", "20")
# A removal that got no answer in QUIET_CALL is tried once more, with this bound, after the others (see `quiet`).
QUIET_RETRY_CALL = setting("CI_SIMULATOR_QUIET_RETRY_CALL", "40")


def quiet_labels(labels=QUIET_LABELS):
    """The launchd labels in quiet-sim.labels, or [] when it can't be read."""
    try:
        return [l.split("#")[0].strip() for l in labels.read_text().splitlines() if l.split("#")[0].strip()]
    except OSError:
        return []


def labels_key(labels=QUIET_LABELS):
    """The warm key's part for quiet-sim.labels: a hash of the set of labels, so a change to their order (the order
    they are removed in) or to the comments keeps the warm devices; one more or one fewer is a new seed."""
    names = quiet_labels(labels)
    return hashlib.sha256("\n".join(sorted(set(names))).encode()).hexdigest()[:12] if names else "none"


def free_memory():
    """The host's free memory in percent (`kern.memorystatus_level`, what memory_pressure prints), or None."""
    try:
        p = subprocess.run(["sysctl", "-n", "kern.memorystatus_level"], capture_output=True, text=True, timeout=10)
        return int(p.stdout.strip())
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


# The erase's boot keeps the first-boot jobs from starting at all, as boot-sim.sh's does (gatefold#404).
ERASE_STEPS = [(("shutdown",), setting("CI_SIMULATOR_SHUTDOWN_TIMEOUT", "120")), (("erase",), 300),
               (("boot", *(f"--disabledJob={n}" for n in quiet_labels())), 300), (("bootstatus", "-b"), 420)]


def job_plists(root, names):
    """{label: plist path} for the labels in `names` whose plist is in the runtime root's LaunchDaemons or
    LaunchAgents. A file that isn't a readable plist is skipped."""
    found = {}
    for d in ("System/Library/LaunchDaemons", "System/Library/LaunchAgents"):
        for f in sorted(Path(root, d).glob("*.plist")):
            try:
                label = plistlib.loads(f.read_bytes()).get("Label")
            except Exception:
                continue
            if label in names and label not in found:
                found[label] = str(f)
    return found


def _ask(end, *args, bound):
    """`xcrun simctl <args>`, bounded by `bound` and by `end`: its result when it exits 0, else None."""
    bound = min(bound, end - time.time())
    if bound < 1:
        return None
    try:
        p = subprocess.run(["xcrun", "simctl", *args], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                           timeout=bound)
    except (OSError, subprocess.SubprocessError):
        return None
    return p if p.returncode == 0 else None


def runtime_plists(udid, names, end):
    """({label: plist path} for the jobs in `names` with a plist in the device's runtime, the seconds it took to ask
    for the runtime root, a note when there is none to boot out)."""
    began = time.time()
    p = _ask(end, "getenv", udid, "IPHONE_SIMULATOR_ROOT", bound=QUIET_ASK_CALL)
    took = int(time.time() - began)
    root = p.stdout.strip() if p else ""
    paths = job_plists(root, set(names)) if root else {}
    note = "" if paths else "no bootout: " + ("no plist found" if root else "no runtime root")
    return paths, took, note


def bootout(udid, names, paths, end):
    """Remove every job in `paths` ({label: plist}, never empty) with one `launchctl bootout`: one spawn, where a
    `launchctl remove` each took 3 to 9 s on a loaded runner (probe run 46802288400: 71 of 72 jobs in 10.8 s at load
    522). Returns (the jobs it removed, the jobs of `paths` still to remove one by one, in `names`' order, a note for
    the log). It never boots out with no paths, which would end every job in the domain.

    A bootout that exits 0 was given every path it is trusted for, so it is trusted with no `launchctl list` after it:
    in #899's canary (run 46806118534) that list got no answer and cost up to 20 s of a 53 s step. Only a bootout
    that failed or got no answer is checked against launchd's list; with the list unread too, every job in `paths`
    goes one by one, as before."""
    wanted = [n for n in names if n in paths]
    if not wanted:
        return [], [], "no bootout: no plist found"
    began = time.time()
    done = _ask(end, "spawn", udid, "launchctl", "bootout", "system", *[paths[n] for n in wanted], bound=QUIET_BATCH_CALL)
    took = int(time.time() - began)
    if done is not None:
        return wanted, [], f"bootout in {took} s; launchd's list not read"
    began = time.time()
    listed = _ask(end, "spawn", udid, "launchctl", "list", bound=QUIET_ASK_CALL)
    listing = int(time.time() - began)
    if listed is None:
        return [], wanted, f"the bootout got no answer in {took} s and launchd's list was unread"
    loaded = {line.split("\t")[-1].strip() for line in listed.stdout.splitlines()[1:]}
    gone = [n for n in wanted if n not in loaded]
    return gone, [n for n in wanted if n not in gone], f"the bootout got no answer in {took} s; launchd's list in {listing} s"


def quiet(udid, labels=QUIET_LABELS):
    """Remove the first-boot jobs in quiet-sim.labels from a device that has passed its check (gatefold#209), so its
    first-boot load ends in minutes, not about 15. Only after the check, and only on the step's time left: it never
    fails a device or takes the time a check or a retry needs. Each call bounded; QUIET_LIMIT in all. Logs to stderr
    (`erase` prints the UDID on stdout).

    One `launchctl bootout` for every job with a plist in the runtime (`bootout`), and meanwhile a `launchctl remove`
    for each job with none (PosterBoard): in #899's canary its removal waited for the bootout, then got no answer in
    20 s. Any job the bootout couldn't remove goes one by one after it. The log times each part, so a run shows where
    the step's seconds went.

    `simctl boot --disabledJob` does not keep these jobs from running: the removal is what stops them. On a loaded
    runner each removal took 3 to 9 s, so one at a time the old 120 s limit stopped after 13 to 41 of the 42. A job it
    never reached was then seen running through the tests in 88% of cases (1152 of 1308), against 0.2% when it got
    through them all, and those shards ran at a load over 400 in 45% of cases (iPad) against 10%, and failed 17.9%
    of the time against 6.4% (App runs 2026-11-27 16:00 to 11-28 01:00 UTC, 904 shards). So QUIET_PARALLEL removals
    run side by side, in the file's order (the jobs holding the most memory first), inside QUIET_LIMIT.

    A removal that gets no answer in QUIET_CALL goes to the back of the queue and is tried once more with
    QUIET_RETRY_CALL. Those were the most common failure: in gatefold#685's run 46174953335, 22 removals on 21 of 57
    devices got no answer in 20 s, mostly homed, managedassetsd and cloudphotod, and a job left loaded can run through
    the tests. Keeping them from starting instead doesn't hold: launchd keeps a `launchctl disable` on the device it
    was run on, but not on its clones (probe run 46200248156)."""
    names = quiet_labels(labels)
    if not names:
        print(f"no {labels}; {udid} not quieted", file=sys.stderr)
        return
    end = time.time() + min(QUIET_LIMIT, left() - 5)
    began, free_before = time.time(), free_memory()
    paths, root_took, plan_note = runtime_plists(udid, names, end)
    lock = threading.Lock()
    # The jobs with no plist start at once; the bootout's leftovers join the queue when it ends (`settled`).
    queue = [(name, QUIET_CALL) for name in names if name not in paths]
    settled = threading.Event()
    if not paths:
        settled.set()
    counts = {"removed": 0, "tried": 0, "stopped": False}
    took_each = {}  # job -> seconds its removals one by one took, tries added up
    failed = {}  # why -> the jobs whose removal failed that way
    retried = []  # the jobs that got no answer once and were tried again
    again = []  # those of them the second try removed
    gone = []  # those of them launchd no longer had on the second try: the unanswered first try removed them

    def worker():
        while True:
            with lock:
                rest = end - time.time()
                waiting = not queue and not settled.is_set()
                if not queue and not waiting:
                    return
            if waiting:
                if rest < 1:
                    return
                time.sleep(0.05)
                continue
            with lock:
                rest = end - time.time()
                if not queue:
                    continue
                if rest < 1:
                    counts["stopped"] = True
                    return
                name, limit = queue.pop(0)
                counts["tried"] += 1
            bound = min(limit, rest)
            tried_at = time.time()
            try:
                p = subprocess.run(["xcrun", "simctl", "spawn", udid, "launchctl", "remove", name],
                                   stdin=subprocess.DEVNULL, capture_output=True, timeout=bound)
                with lock:
                    took_each[name] = took_each.get(name, 0) + time.time() - tried_at
                said = (p.stderr or p.stdout).decode(errors="replace").strip().splitlines()
                why = None if p.returncode == 0 else f"exit {p.returncode}" + (f" ({said[0][:100]})" if said else "")
                # Exit 3 is launchd's "no such job". On a second try it means the first, unanswered one went through:
                # all 24 jobs #706's run 46222142166 counted as left (11 of 56 shards) were these.
                if p.returncode == 3 and name in retried:
                    with lock:
                        counts["removed"] += 1
                        gone.append(name)
                    continue
            except subprocess.TimeoutExpired:
                with lock:
                    took_each[name] = took_each.get(name, 0) + time.time() - tried_at
                if name not in retried:
                    with lock:
                        retried.append(name)
                        queue.append((name, QUIET_RETRY_CALL))
                    continue
                why = f"no answer in {int(QUIET_CALL)} s, then none in {int(bound)} s"
            except (OSError, subprocess.SubprocessError) as e:
                why = f"could not run ({type(e).__name__})"
            with lock:
                if why is None:
                    counts["removed"] += 1
                    if name in retried:
                        again.append(name)
                else:
                    failed.setdefault(why, []).append(name)

    threads = [threading.Thread(target=worker, daemon=True) for _ in range(max(1, QUIET_PARALLEL))]
    for t in threads:
        t.start()
    batched, batch_note = [], plan_note
    if paths:
        try:
            batched, leftover, batch_note = bootout(udid, names, paths, end)
        except Exception as e:  # never fail the job: the jobs it didn't remove go one by one
            batched, leftover, batch_note = [], [n for n in names if n in paths], f"no bootout ({type(e).__name__})"
        with lock:
            counts["removed"] += len(batched)
            counts["tried"] += len(batched)
            queue.extend((name, QUIET_CALL) for name in leftover)
        settled.set()
    for t in threads:
        t.join()
    if counts["stopped"]:
        print(f"quieting {udid} stopped at its limit after {counts['tried']} of {len(names)} jobs", file=sys.stderr)
    took, free_after = int(time.time() - began), free_memory()
    # The host's free memory either side, so a run's logs show what the removals gave back (probe 46210758525: about
    # 1.2 GB of the simulator's footprint, nearly all from the first four labels).
    memory = f"; free memory {free_before}% before, {free_after}% after" if None not in (free_before, free_after) else ""
    batch = (f"; {len(batched)} of them in one bootout" if batched else "") + f" (runtime root in {root_took} s; {batch_note})"
    if took_each:
        slowest = max(took_each, key=took_each.get)
        batch += f"; one by one: {len(took_each)}, the longest {int(took_each[slowest])} s ({slowest})"
    print(f"quieted {udid}: removed {counts['removed']} of {len(names)} first-boot jobs in {took} s{batch}{memory} "
          "(gatefold#209)", file=sys.stderr)
    if retried:
        print(f"retried on {udid} after no answer: {len(retried)}, removed {len(again)} ({', '.join(retried)})"
              + (f"; already gone {len(gone)} ({', '.join(gone)})" if gone else ""), file=sys.stderr)
    # Which removals failed and why, so a run's logs show whether those jobs were already gone or the simulator was
    # too slow to answer (#673's run: 22 of 56 shards lost 1 to 11 removals, and the log didn't say which).
    for why, jobs in sorted(failed.items()):
        print(f"not removed from {udid}, {why}: {len(jobs)} ({', '.join(jobs)})", file=sys.stderr)


def erase(udid, steps=ERASE_STEPS):
    """Shut down, erase, boot and wait for the device, each call bounded (a runtime that won't mount hangs bootstatus,
    #57), then check it. "ready", or why not. Any call that does not finish or fails fails the erase, with its reason:
    the cold test is only worth running on an erased device, and a shutdown that hung leaves the device Booted, so the
    erase after it fails (405) and the device was never erased (gatefold#137, job 129031300623)."""
    for args, limit in steps:
        cmd = (args[0], udid, *args[1:])
        timeout = bounded(limit)
        try:
            out = subprocess.run(["xcrun", "simctl", *cmd], capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            print(f"simctl {' '.join(cmd)} hung past {int(timeout)} s")
            return f"simctl {args[0]} hung past {int(timeout)} s"
        except OSError as e:
            return f"simctl could not run ({e!r})"
        said = (out.stdout + out.stderr).strip()
        print(f"simctl {' '.join(cmd)}: exit {out.returncode} {out.stderr.strip()[-300:]}")
        # A device that is already shut down is what the shutdown is for.
        if args[0] == "shutdown" and out.returncode != 0 and "current state: Shutdown" in said:
            continue
        if out.returncode != 0:
            return f"simctl {args[0]} exited {out.returncode}" + (" and said Failed" if "Failed" in said else "")
        # As boot-sim.sh: a boot whose bootstatus failed is a failed boot, even if the device is listed Booted.
        if args[0] == "bootstatus" and "Failed" in said:
            return "bootstatus said Failed"
    problem = check(udid)
    return "ready" if problem is None else problem


def main(argv):
    if argv == ["--selftest"]:
        return selftest()
    if len(argv) >= 3 and argv[0] == "start":
        try:
            start(argv[1], argv[2])
        except (SystemExit, OSError, subprocess.SubprocessError, ValueError, KeyError) as e:
            # The wait step reports it, with the log; the job goes on downloading meanwhile.
            d = state_dir()
            (d / f"{argv[1]}.log").open("a").write(f"ci-simulator start failed: {e!r}\n")
            (d / f"{argv[1]}.status").write_text("97\n")
        return 0
    if len(argv) == 2 and argv[0] == "key":
        # For $GITHUB_OUTPUT: the key, and the device type and runtime it names (app.yml's warm-sim boots those). A
        # failure prints nothing to it, and the job boots a new device as before.
        print(key_output(*key(argv[1])))
        return 0
    if len(argv) == 2 and argv[0] == "quiet":
        # A device booted elsewhere (Real unfold boots its own with boot-sim.sh): the same removal `wait` and `erase`
        # run once a device passes. It never fails the job; QUIET_LIMIT bounds it.
        quiet(argv[1])
        return 0
    if len(argv) in (2, 3) and argv[0] == "settle":
        return 0 if settle(argv[1], float(argv[2]) if len(argv) == 3 else None) is not None else 1
    if len(argv) == 3 and argv[0] == "erase":
        # The cold step: erase the booted device and boot it again, each simctl call bounded, then the same check.
        # If its runtime went (gatefold#71), one fresh device, erased the same way, so the test still runs on an
        # erased iPad (the bug showed after an erase, never on a new simulator). Prints the UDID; fails otherwise.
        name, udid = argv[1], argv[2]
        with redirect_stdout(sys.stderr):
            try:
                said = erase(udid)
                if said != "ready" and left() < RETRY_RESERVE:
                    said = out_of_time(udid, f"for a fresh device (after the erase, {said})")
                elif said != "ready":
                    print(f"::warning title=Infrastructure retry::After the erase, {said}. Erasing a fresh device.")
                    quietly("shutdown", udid)
                    quietly("delete", udid)
                    udid, said = again(name, BOOT_ATTEMPT)
                    if said == "booted":
                        said = erase(udid)
            except OutOfTime:
                said = out_of_time(udid, "during the erase")
        if said == "ready":
            quiet(udid)
            export(udid)
            print(udid)
            return 0
        print(f"::error title=Simulator did not boot::{said}. No app code ran.", file=sys.stderr)
        return 1
    if len(argv) >= 3 and argv[0] == "wait":
        name, limit = argv[1], int(argv[3]) if len(argv) > 3 else 1200
        code = wait_boot(name, limit)
        udid_file = state_dir() / f"{name}.udid"
        udid = udid_file.read_text().strip() if udid_file.exists() else ""
        said = outcome(code, udid, limit)
        log = state_dir() / f"{name}.log"
        print(log.read_text(errors="replace")[-4000:] if log.exists() else "(no boot-sim.sh log)")
        try:
            problem = check(udid) if said == "booted" else None
        except OutOfTime:
            said = out_of_time(udid, "while checking it")
        if said == "booted":
            if problem is None:
                quiet(udid)
                export(udid)
                print(f"{udid} booted, and its runtime is available")
                return 0
            if left() < RETRY_RESERVE:
                print(f"::error title=Simulator did not boot::"
                      f"{out_of_time(udid, f'for a fresh device (booted, but {problem})')}. No app code ran.")
                return 1
            # The machine, not the app: one fresh device, on whatever time is left (gatefold#71).
            print(f"::warning title=Infrastructure retry::Booted, but {problem}. Booting a fresh device.")
            quietly("shutdown", udid)
            quietly("delete", udid)
            started = state_dir() / f"{name}.started"
            boot_left = (float(started.read_text()) if started.exists() else time.time()) + limit - time.time()
            try:
                udid, said = again(name, max(boot_left, RETRY_RESERVE))
            except OutOfTime:
                udid, said = "", "the step's time ran out booting a fresh device"
            if said == "booted":
                try:
                    problem = check(udid)
                except OutOfTime:
                    problem = out_of_time(udid, "while checking the fresh device")
                if problem is None:
                    quiet(udid)
                    export(udid)
                    print(f"{udid} booted on the second try, and its runtime is available")
                    return 0
                said = f"booted again, but {problem}"
        title = "The runner, not the app" if code == UNSETTLED else "Simulator did not boot"
        print(f"::error title={title}::{said}. No app code ran.")
        return 1
    print(__doc__, file=sys.stderr)
    return 2


def selftest():
    ipad = {"name": "iPad Pro 13-inch (M5)", "identifier": "iPad-Pro-13-M5"}
    duo = {"name": "iPhone Duo", "identifier": "iPhone-Duo"}
    runtimes = [
        {"platform": "iOS", "isAvailable": True, "version": "27.0", "identifier": "iOS-27-0", "supportedDeviceTypes": [ipad]},
        {"platform": "iOS", "isAvailable": True, "version": "27.1", "identifier": "iOS-27-1", "supportedDeviceTypes": [ipad, duo]},
        {"platform": "iOS", "isAvailable": True, "version": "27.2", "identifier": "iOS-27-2", "supportedDeviceTypes": [ipad, duo]},
        {"platform": "iOS", "isAvailable": False, "version": "27.3", "identifier": "iOS-27-3", "supportedDeviceTypes": [duo]},
    ]
    assert pick(runtimes, "iPhone Duo", "27.1") == ("iOS-27-1", "iPhone-Duo"), "never newer than the SDK"
    assert pick(runtimes, "iPad Pro 13-inch", "27.2.1") == ("iOS-27-2", "iPad-Pro-13-M5")
    assert pick(runtimes, "iPhone Duo", "27.4") == ("iOS-27-2", "iPhone-Duo"), "only available runtimes"
    pro = {"name": "iPhone Duo Pro", "identifier": "iPhone-Duo-Pro"}
    sib = [dict(runtimes[1], supportedDeviceTypes=[duo, pro])]
    assert pick(sib, "iPhone Duo", "27.1") == ("iOS-27-1", "iPhone-Duo"), "a whole name never picks a sibling"
    try:
        pick(runtimes, "iPhone Duo", "27.0")
        raise AssertionError("no runtime offering the device must fail")
    except SystemExit:
        pass
    os.environ["RUNNER_TEMP"] = tempfile.mkdtemp()
    now = [0.0]
    clock, nap = (lambda: now[0]), (lambda s: now.__setitem__(0, now[0] + s))
    assert wait_boot("hung", 10, clock, nap) is None, "a hang times out"
    (state_dir() / "ok.status").write_text("0\n")
    assert wait_boot("ok", 10, clock, nap) == 0
    (state_dir() / "late.started").write_text("-100\n")
    now[0] = 0.0
    assert wait_boot("late", 50, clock, nap) is None, "the limit counts from start"
    assert now[0] == 0.0, "no waiting once the limit has passed"
    # #78: the unit job's Release build ran past the limit while the boot had long finished; a
    # finished boot is read even when the wait step starts after the limit.
    (state_dir() / "done-late.started").write_text("-2000\n")
    (state_dir() / "done-late.status").write_text("0\n")
    assert wait_boot("done-late", 1200, clock, nap) == 0, "a boot that finished is read after the limit"
    assert outcome(0, "ABC", 600) == "booted"
    assert outcome(0, "", 600) == "boot-sim.sh printed no UDID"
    assert outcome(1, "", 600) == "boot-sim.sh exited 1"
    assert outcome(None, "", 600) == "boot-sim.sh did not finish within 600 s"
    assert BOOT_SIM.exists(), "boot-sim.sh is where start runs it from"
    devs = {"iOS-27-2": [{"udid": "a", "state": "Booted"}, {"udid": "b", "state": "Shutdown"}]}
    rts = [{"identifier": "iOS-27-2", "isAvailable": True}]
    assert unready("a", rts, devs) is None
    assert unready("b", rts, devs) == "b is Shutdown, not Booted"
    assert unready("c", rts, devs) == "c is no longer listed"
    assert unready("a", [{"identifier": "iOS-27-2", "isAvailable": False}], devs) == \
        "its runtime iOS-27-2 is no longer available", "gatefold#71: booted, then the runtime went"
    assert unready("a", [], devs) == "its runtime iOS-27-2 is no longer available"
    gone = {"iOS-27-2": [{"udid": "a", "state": "Booted", "isAvailable": False, "availabilityError": "runtime profile not found"}]}
    assert unready("a", rts, gone) == "a is unavailable (runtime profile not found)"
    crypt = "/private/var/run/com.apple.security.cryptexd/mnt/com.apple.iPhoneOS.SimulatorRuntime-v24.1.434.0.EBNAho"
    ready = {"runtimeIdentifier": "iOS-27-0", "build": "24A434", "state": "Ready", "mountPath": crypt}
    copying = dict(ready, state="Copying", mountPath=None)
    standin = dict(ready, mountPath="/Library/Developer/CoreSimulator/Volumes/iOS_24A434")
    other = {"runtimeIdentifier": "watchOS-27-2", "build": "24S118", "state": "Copying"}
    assert pending({"a": ready, "w": other}, "iOS-27-0") is None, "another runtime's copy doesn't hold this one"
    assert pending({"a": ready, "b": copying}, "iOS-27-0") == "an image of iOS-27-0 (build 24A434) is Copying"
    assert pending({"a": ready, "b": dict(ready)}, "iOS-27-0") == "iOS-27-0 has 2 images of build 24A434"
    assert pending({"a": ready, "b": dict(ready, build="24A999")}, "iOS-27-0") is None, "two builds are two runtimes"
    assert pending({}, "iOS-27-0") is None, "a runtime with no image listed boots at once"
    assert pending({"a": standin}, "iOS-27-0") == ("iOS-27-0 is mounted from /Library/Developer/CoreSimulator/Volumes/"
                                                   "iOS_24A434, not its cryptex"), "a stand-in mount will move"
    assert pending({"a": dict(ready, mountPath=None)}, "iOS-27-0") == "iOS-27-0 is mounted from nowhere, not its cryptex"
    now[0] = 0.0
    # Job 134323696516's iOS 27.1: a Ready stand-in, then its cryptex copy, then the cryptex alone.
    seq = iter([{"a": standin}, {"a": standin, "b": copying}, {"b": ready}])
    with redirect_stdout(open(os.devnull, "w")):
        assert settle("iOS-27-0", 900, lambda: next(seq), clock, nap) == 20, "waits out the move, then boots"
        now[0] = 0.0
        assert settle("iOS-27-0", 30, lambda: {"a": standin}, clock, nap) is None, "fails at the limit"
        now[0] = 0.0
        assert settle("iOS-27-0", 30, lambda: None, clock, nap) == 0, "an unanswered listing never holds the boot"
    assert outcome(UNSETTLED, "", 1200).startswith("the runtime never settled"), "an unsettled runtime says so"
    builds = [dict(r, buildversion=f"24B{r['version']}") for r in runtimes]
    k = lambda rts, sdk="27.2", xcode="27B52", labels="abc", week="2026-W47": \
        warm_key(rts, "iPhone Duo", sdk, xcode, "arm64", labels, week)
    # warm-sim-2: the seed is saved once its first-boot work has quieted, not as soon as it booted (warm-sim.yml), so a
    # clone no longer repeats that work; a seed saved the old way is never restored under its key.
    assert k(builds) == ("warm-sim-2-arm64-iPhone-Duo-24B27.2-xcode-27B52-quiet-abc-2026-W47", "iPhone-Duo", "iOS-27-2"), \
        "the warm device is keyed by the seed's recipe, and the device and runtime start would boot"
    for other in (dict(sdk="27.1"), dict(xcode="27C10"), dict(labels="def"), dict(week="2026-W48")):
        assert k(builds, **other)[0] != k(builds)[0], f"{other} must change the key"
    # A miss on the exact key (a new labels file, a new week) falls back to the newest warm device of the same device
    # type, runtime, Xcode and CPU: 34 of the 88 shards GitHub cancelled from outside in their first 25 min,
    # 2026-11-23 to 11-30, booted a new device after such a miss, and only 2 of the 88 booted a warm one (gatefold#792).
    out = dict(line.split("=", 1) for line in key_output(*k(builds)).splitlines())
    assert out.get("restore") == "warm-sim-2-arm64-iPhone-Duo-24B27.2-xcode-27B52-quiet-", \
        f"the key's restore prefix lets only the labels and the week differ: {out}"
    for other in (dict(labels="def"), dict(week="2026-W48")):
        assert k(builds, **other)[0].startswith(out.get("restore", "-")), f"{other} still restores by the prefix"
    for other in (dict(sdk="27.1"), dict(xcode="27C10")):
        assert not k(builds, **other)[0].startswith(out.get("restore", "-")), f"{other} must not restore by the prefix"
    # Until warm-sim.yml has saved a seed the new way, which a pull request's and the merge queue's runs can't read
    # (only main's), a seed saved the old way is restored after every new one misses: a clone that repeats some of its
    # first boot still beats a first boot, which freezes the runner for 10 min and more (gatefold#404).
    assert out.get("restore_before") == "warm-sim-1-arm64-iPhone-Duo-24B27.2-xcode-27B52-quiet-", \
        f"a seed saved the old way, of the same device, runtime, Xcode and CPU, is the last resort: {out}"
    both = "restore-keys: |\n  ${{ steps.warm-key.outputs.restore }}\n  ${{ steps.warm-key.outputs.restore_before }}\n"
    assert warm_restore_problems(both) == [], "a fallback to the new recipe, then the old, passes"
    assert len(warm_restore_problems("restore-keys: ${{ steps.warm-key.outputs.restore }}\n")) == 1, \
        "a fallback with no old seed after it is found"
    assert len(warm_restore_problems("restore-keys: |\n  ${{ steps.warm-key.outputs.restore_before }}\n  ${{ steps.warm-key.outputs.restore }}\n")) == 1, \
        "an old seed tried before a new one is found"
    assert len(warm_restore_problems("key: x\nif: steps.warm.outputs.cache-hit == 'true'\n")) == 2, "both are found"
    assert not warm_restore_problems(UI_TESTS.read_text()), "ui-tests.yml: " + "; ".join(warm_restore_problems(UI_TESTS.read_text()))
    with tempfile.TemporaryDirectory() as d:
        def key_of(text):
            (Path(d) / "l").write_text(text)
            return labels_key(Path(d) / "l")
        base = key_of("# heavy first\ncom.apple.a\ncom.apple.b\n")
        assert key_of("# memory first\ncom.apple.b\n# note\ncom.apple.a\n") == base, \
            "a new order or new comments keep the warm devices"
        assert key_of("com.apple.a\ncom.apple.b\ncom.apple.c\n") != base, "one more label is a new seed"
        assert key_of("com.apple.a\n") != base, "one fewer label is a new seed"
        assert labels_key(Path(d) / "missing") == "none", "no labels file keys as none"
    for bad in ((runtimes, "27B52"), (builds, "")):
        try:
            k(bad[0], xcode=bad[1])
            raise AssertionError("no build to key by must fail, so the job boots a new device")
        except SystemExit:
            pass
    print("ci-simulator: selftest passed")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

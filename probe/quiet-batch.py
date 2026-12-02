#!/usr/bin/env python3
"""Probe: can one `launchctl bootout system <plist> <plist> ...` spawn remove many first-boot jobs from a booted
simulator, and how long does it take next to the per-label `launchctl remove`?

    python3 -I probe/quiet-batch.py <udid> <labels file> <extra labels file>
"""
import glob, os, plistlib, subprocess, sys, time

udid, files = sys.argv[1], sys.argv[2:]
labels = []
for f in files:
    labels += [l.split("#")[0].strip() for l in open(f) if l.split("#")[0].strip()]

def run(args, limit=120):
    t = time.time()
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=limit, stdin=subprocess.DEVNULL)
        return p.returncode, p.stdout, p.stderr, time.time() - t
    except subprocess.TimeoutExpired:
        return "timeout", "", "", time.time() - t

def spawn(*args, limit=120):
    return run(["xcrun", "simctl", "spawn", udid, *args], limit)

def loaded():
    code, out, err, took = spawn("launchctl", "list")
    have = {line.split("\t")[-1] for line in out.splitlines()[1:]}
    running = {line.split("\t")[-1] for line in out.splitlines()[1:] if line.split("\t")[0] not in ("-", "")}
    return have, running, took

code, root, _, _ = run(["xcrun", "simctl", "getenv", udid, "IPHONE_SIMULATOR_ROOT"])
root = root.strip()
paths = {}
for d in ("System/Library/LaunchDaemons", "System/Library/LaunchAgents"):
    for f in glob.glob(os.path.join(root, d, "*.plist")):
        try:
            lab = plistlib.load(open(f, "rb")).get("Label")
        except Exception:
            continue
        if lab in labels:
            paths[lab] = f
print(f"root {root}")
print(f"{len(labels)} labels, {len(paths)} with a plist; no plist: {sorted(set(labels) - set(paths))}")

have, running, took = loaded()
want = [l for l in labels if l in have]
print(f"before: {len(want)} of {len(labels)} loaded, {len([l for l in want if l in running])} running (list took {took:.1f} s)")

# 1. One spawn, every plist, host paths.
code, out, err, took = spawn("launchctl", "bootout", "system", *[paths[l] for l in want if l in paths], limit=180)
print(f"batch bootout (host paths): exit {code} in {took:.1f} s; stderr: {err.strip()[:600]!r}")
have, running, took = loaded()
left = [l for l in want if l in have]
print(f"after batch: {len(left)} of {len(want)} still loaded: {left}")

# 2. What's left, one more batch with the path the simulator's launchd may know (relative to the runtime root).
if left:
    rel = [paths[l][len(root):] for l in left if l in paths]
    code, out, err, took = spawn("launchctl", "bootout", "system", *rel, limit=180)
    print(f"batch bootout (runtime paths): exit {code} in {took:.1f} s; stderr: {err.strip()[:600]!r}")
    have, running, took = loaded()
    left = [l for l in left if l in have]
    print(f"after second batch: {len(left)} still loaded: {left}")

# 3. For comparison: the per-label remove the quiet step uses today, on what is left, timed one by one.
for l in left[:10]:
    code, out, err, took = spawn("launchctl", "remove", l, limit=60)
    print(f"remove {l}: exit {code} in {took:.1f} s")
have, running, took = loaded()
print(f"end: {len([l for l in want if l in have])} of {len(want)} still loaded")

# 4. Do removed jobs come back? Check again after 60 s.
time.sleep(60)
have, running, took = loaded()
print(f"60 s later: {len([l for l in want if l in have])} of {len(want)} loaded, running: {[l for l in want if l in running]}")

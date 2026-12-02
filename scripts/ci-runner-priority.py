#!/usr/bin/env python3
"""Keeps the runner's agent running while the simulator boots (gatefold#404).

    python3 -I scripts/ci-runner-priority.py [seconds]   # in the background of a job, from before its first boot
    python3 -I scripts/ci-runner-priority.py --selftest

A first boot of a simulator holds a 3-CPU runner's load at 500 to 760 with hundreds of runnable threads, and the
machine freezes: the load sampler on a shard that GitHub then cancelled from outside logged nothing for 10 min, and its
job ended within a minute of the load falling. The runner's agent (Runner.Listener and Runner.Worker) is starved too, so
GitHub loses it and cancels the job. This raises the agent's priority and lowers the simulator's own processes', once
each, as the simulator starts them. With no `seconds` it runs until the job ends and the runner stops it with the job's
other leftover processes: a freeze can come long after the boot (Real unfold 0.31 in run 46490993721 froze 462 s, 37 min
into its unfold, and GitHub cancelled it). Apps installed on the simulator (the app under test, its test runner) are
never lowered (job 143081356599: the app went unrun for 10.8 s at nice 10 behind the runner's own services). A renice that fails (no sudo, a process that just ended) is skipped; this
never fails the job.

Its selftest also reads every workflow and fails on a job that boots a simulator without starting this first, for the
whole job.
"""
import re
import subprocess
import sys
import time
from pathlib import Path

AGENT_NICE = -10
SIM_NICE = 10
POLL = 1.0
BOOT = 1500  # seconds: a first boot's budget


def parse(ps_output):
    """(pid, nice, command) for each line of `ps -axo pid=,nice=,command=`."""
    rows = []
    for line in ps_output.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].lstrip("-").isdigit():
            rows.append((int(parts[0]), int(parts[1]), parts[2]))
    return rows


def is_agent(command):
    return "/Runner.Listener" in command or "/Runner.Worker" in command


def is_simulator(command):
    """The simulator's own processes, not the apps installed on it: the app under test and its test runner keep their
    priority, or they would wait behind the runner's macOS services for the whole test phase (job 143081356599: the
    app went unrun for 10.8 s with 175 threads waiting on 3 CPUs)."""
    if "/data/Containers/Bundle/" in command:
        return False
    return "/RuntimeRoot/" in command or "/CoreSimulator/Devices/" in command


WORKFLOWS = Path(__file__).resolve().parent.parent / ".github" / "workflows"
BOOTS = re.compile(r"boot-sim\.sh|ci-simulator\.py (start|boot)\b|simctl boot\b")
GUARD = re.compile(r"ci-runner-priority\.py(?! --selftest)( +(\d+))?")


def jobs(text):
    """(name, text) for each job under a workflow's top-level `jobs:`."""
    out, name, lines, inside = [], None, [], False
    for line in text.splitlines():
        if re.match(r"^jobs:\s*$", line):
            inside = True
            continue
        if inside and re.match(r"^\S", line):
            inside = False
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line) if inside else None
        if m:
            if name:
                out.append((name, "\n".join(lines)))
            name, lines = m[1], []
        elif name and inside:
            lines.append(line)
    if name:
        out.append((name, "\n".join(lines)))
    return out


def unguarded(workflows):
    """Each job that boots a simulator without first starting this script for the rest of the job (no fixed seconds)."""
    bad = []
    for file, text in workflows.items():
        for name, body in jobs(text):
            body = "\n".join(line for line in body.splitlines() if not line.lstrip().startswith("#"))
            boot = BOOTS.search(body)
            if not boot:
                continue
            guard = GUARD.search(body[:boot.start()])
            if not guard:
                bad.append(f"{file}: {name} (no ci-runner-priority.py before its boot)")
            elif guard[2]:
                bad.append(f"{file}: {name} (ci-runner-priority.py stops after a fixed time, not at the job's end)")
    return bad


def plan(rows, done):
    """(agent pids to raise, simulator pids to lower) that aren't done yet and aren't at the wanted priority."""
    up = [p for p, n, c in rows if is_agent(c) and n > AGENT_NICE and p not in done]
    down = [p for p, n, c in rows if is_simulator(c) and n < SIM_NICE and p not in done]
    return up, down


def renice(nice, pids):
    if pids:
        subprocess.run(["sudo", "-n", "renice", "-n", str(nice), "-p", *map(str, pids)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)


def main(seconds=None):
    """Until `seconds` pass, or with none until the job ends (the runner stops its background processes with it)."""
    done, start = set(), time.time()
    while seconds is None or time.time() < start + seconds:
        out = subprocess.run(["ps", "-axo", "pid=,nice=,command="], capture_output=True, text=True, check=False).stdout
        up, down = plan(parse(out), done)
        renice(AGENT_NICE, up)
        renice(SIM_NICE, down)
        done.update(up, down)
        # Once a second through the boot, then every 5 s: a starved host's own `ps` costs it too.
        time.sleep(POLL if time.time() < start + BOOT else 5 * POLL)


def selftest():
    ps = "\n".join([
        "  101   0 /Users/runner/runners/2.330.0/bin/Runner.Listener run --startuptype service",
        "  102   0 /Users/runner/runners/2.330.0/bin/Runner.Worker spawnclient 123 456",
        "  103   0 /Library/Developer/CoreSimulator/Volumes/iOS_23A/RuntimeRoot/usr/libexec/assistantd",
        "  104   0 /Users/runner/Library/Developer/CoreSimulator/Devices/ABC/data/Containers/Bundle/App/Gatefold",
        "  105  10 /Library/Developer/CoreSimulator/Volumes/iOS_23A/RuntimeRoot/usr/libexec/searchd",
        "  106   0 /usr/bin/xcodebuild test-without-building",
        "  108   0 /Users/runner/Library/Developer/CoreSimulator/Devices/ABC/data/Containers/Bundle/Application/"
        "D1/GatefoldUITests-Runner.app/GatefoldUITests-Runner",
        "  107 -10 /Users/runner/runners/2.330.0/bin/Runner.Listener run",
        "garbage line",
    ])
    rows = parse(ps)
    assert len(rows) == 8, rows
    up, down = plan(rows, set())
    assert up == [101, 102], f"the agent not yet raised: {up}"
    assert down == [103], f"the simulator's own processes lowered, never the app under test or xcodebuild: {down}"
    assert plan(rows, {101, 103}) == ([102], []), "a pid done once is left alone"
    fake = "jobs:\n  a:\n    steps:\n      - run: .github/scripts/boot-sim.sh x\n  b:\n    steps:\n" \
           "      - run: nohup python3 -I scripts/ci-runner-priority.py > /dev/null 2>&1 &\n" \
           "      - run: python3 -I scripts/ci-simulator.py start s d\n" \
           "  c:\n    steps:\n      - run: nohup python3 -I scripts/ci-runner-priority.py 1500 > /dev/null 2>&1 &\n" \
           "      - run: xcrun simctl boot \"$udid\"\n"
    got = unguarded({"fake.yml": fake})
    assert got == ["fake.yml: a (no ci-runner-priority.py before its boot)",
                   "fake.yml: c (ci-runner-priority.py stops after a fixed time, not at the job's end)"], got
    workflows = {f.name: f.read_text() for f in sorted(WORKFLOWS.glob("*.yml"))}
    missing = unguarded(workflows)
    assert not missing, ("a job that boots a simulator must start ci-runner-priority.py, for the whole job, before the boot "
                         "(gatefold#404; Real unfold 0.31 in run 46490993721): " + "; ".join(missing))
    print("ci-runner-priority selftest: ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        selftest()
    else:
        main(float(sys.argv[1]) if len(sys.argv) > 1 else None)

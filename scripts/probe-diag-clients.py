#!/usr/bin/env python3
"""Probe only (not for main): names the clients of each diagnosticd on the runner, the host's and the simulator's.

    python3 -I scripts/probe-diag-clients.py <out file> [every seconds]   run in the background; stopped by pkill

In the log-stream A/B (run 47434591531, ipad-taps-rest), diagnosticd averaged 58% of a CPU with the app's
`log stream` attached and 60% without it, and no other script of ours attaches a log client. A diagnosticd works only
for its live clients, so this names them: every `every` seconds (default 300) it lists each diagnosticd (pid, CPU,
whose: the host's or the simulator's) and, from `lsof -U`, the process at the other end of each of its Unix sockets,
with how many sockets it holds there. Names, pids and counts only.
"""
import re
import subprocess
import sys
import time


def run(args):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=120).stdout
    except (OSError, subprocess.SubprocessError) as e:
        return f"!{e}"


def sample():
    lines = []
    ps = run(["ps", "-Ao", "pid=,ppid=,pcpu=,etime=,command="])
    procs = {}
    for row in ps.splitlines():
        parts = row.split(None, 4)
        if len(parts) == 5:
            procs[parts[0]] = parts
    diag = [p for p in procs.values() if p[4].split()[0].endswith("/diagnosticd")]
    # Every Unix socket on the machine: its own address (DEVICE) and, for a connected one, its peer's (NAME "->0x...").
    out = run(["sudo", "-n", "lsof", "-nP", "-U", "-F", "pcdn"])
    sock_owner, peers = {}, []
    pid = cmd = dev = None
    for row in out.splitlines():
        tag, value = row[:1], row[1:]
        if tag == "p":
            pid = value
        elif tag == "c":
            cmd = value
        elif tag == "f":
            dev = None
        elif tag == "d":
            dev = value
            sock_owner[dev] = (pid, cmd)
        elif tag == "n" and dev:
            m = re.search(r"->(0x[0-9a-f]+)", value)
            if m:
                peers.append((pid, cmd, dev, m.group(1)))
    lines.append(f"lsof: {len(sock_owner)} unix sockets, {len(peers)} connected" if sock_owner else f"lsof: nothing ({out[:200]!r})")
    for d in diag:
        where = "simulator" if re.search(r"RuntimeRoot/|CoreSimulator/", d[4]) else "host"
        clients = {}
        for p, _, _, peer in peers:
            if p != d[0]:
                continue
            other = sock_owner.get(peer)
            key = f"{other[1]} ({other[0]})" if other else f"unknown peer {peer}"
            clients[key] = clients.get(key, 0) + 1
        listed = ", ".join(f"{k} x{v}" for k, v in sorted(clients.items(), key=lambda kv: -kv[1])) or "none found"
        lines.append(f"diagnosticd {d[0]} ({where}, parent {d[1]}, up {d[3]}): {d[2]}% CPU; clients: {listed}")
    if not diag:
        lines.append("no diagnosticd running")
    # The log clients by name, wherever they run.
    for p in procs.values():
        if re.search(r"(^|/)log (stream|show|collect)|os_log|OSLogStore|xctest|XCTest|testmanagerd|xcodebuild", p[4]):
            lines.append(f"process {p[0]} (parent {p[1]}, {p[2]}% CPU): {p[4][:160]}")
    return lines


def main():
    out = sys.argv[1]
    every = int(sys.argv[2]) if len(sys.argv) > 2 else 300
    while True:
        stamp = time.strftime("%H:%M:%S", time.gmtime())
        with open(out, "a") as f:
            f.write(f"== {stamp}\n")
            for line in sample():
                f.write(line + "\n")
        time.sleep(every)


if __name__ == "__main__":
    main()

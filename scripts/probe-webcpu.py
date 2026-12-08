#!/usr/bin/env python3
"""Probe (not to merge): each page process's CPU after a warm tap, sampled every 200 ms.

  probe-webcpu.py sample <out> <stop-file>    samples every WebContent process's CPU time until <stop-file> exists
  probe-webcpu.py report <out> <reader.log>   for each launch after a tap: its process's CPU by the time it asked for
                                              its page, by the next launch and 10 s on

Answers whether a launch's CPU burst has passed by the time it asks for its page (when rest lets the next one go).
"""
import datetime
import os
import re
import subprocess
import sys
import time


def cpu_seconds(text):
    # ps's TIME: [[hh:]mm:]ss.cc
    parts = text.strip().split(":")
    total = 0.0
    for part in parts:
        total = total * 60 + float(part)
    return total


def sample(out, stop):
    with open(out, "a") as f:
        while not os.path.exists(stop):
            now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S.%f")[:-3]
            try:
                ps = subprocess.run(["ps", "-A", "-o", "pid=,time=,comm="], capture_output=True, text=True, timeout=5).stdout
            except Exception:
                ps = ""
            for line in ps.splitlines():
                if "WebContent" not in line:
                    continue
                fields = line.split(None, 2)
                if len(fields) < 2:
                    continue
                f.write(f"{now} {fields[0]} {cpu_seconds(fields[1]):.2f}\n")
            f.flush()
            time.sleep(0.2)


def at(stamp):
    return datetime.datetime.strptime(stamp[:23], "%Y-%m-%d %H:%M:%S.%f")


def report(out, log):
    samples = {}  # pid -> [(time, cpu)]
    for line in open(out, errors="replace"):
        parts = line.split()
        if len(parts) != 4:
            continue
        samples.setdefault(parts[2], []).append((at(parts[0] + " " + parts[1]), float(parts[3])))
    first_seen = sorted((v[0][0], pid) for pid, v in samples.items())

    def cpu(pid, when):
        best = None
        for t, c in samples[pid]:
            if t <= when:
                best = c
        return best

    go = re.compile(r"^(\S+ \S+) .*Gatefold\[(\d+):.*rest: launch (\d+) \(([^)]*)\) waited (\d+) ms for rest; goes (\d+) ms after his tap")
    end = re.compile(r"^(\S+ \S+) .*Gatefold\[(\d+):.*rest: launch (\d+) \(([^)]*)\) (over (\d+) ms on(?:, (.*))?|hadn't asked for its page)")
    launches = {}
    order = []
    for line in open(log, errors="replace"):
        m = go.search(line)
        if m:
            key = (m.group(2), int(m.group(3)))
            launches[key] = {"kind": m.group(4), "go": at(m.group(1)), "end": None, "how": None}
            order.append(key)
            continue
        m = end.search(line)
        if m:
            key = (m.group(2), int(m.group(3)))
            if key in launches and launches[key]["end"] is None:
                launches[key]["end"] = at(m.group(1))
                launches[key]["how"] = m.group(7) or "the bound"
    taken = set()
    for i, key in enumerate(order):
        launch = launches[key]
        nxt = next((launches[k]["go"] for k in order[i + 1:] if k[0] == key[0]), None)
        window = datetime.timedelta(seconds=4)
        pid = next((p for t, p in first_seen if p not in taken and launch["go"] - datetime.timedelta(milliseconds=300) <= t <= launch["go"] + window), None)
        head = f"WEBCPU app {key[0]} launch {key[1]} ({launch['kind']})"
        if pid is None:
            print(f"{head}: no new page process seen within 4 s (took the kept one, or the sample missed it)")
            continue
        taken.add(pid)
        ten = cpu(pid, launch["go"] + datetime.timedelta(seconds=10))

        def part(label, when):
            if when is None:
                return f"{label} -"
            c = cpu(pid, when)
            ms = int((when - launch["go"]).total_seconds() * 1000)
            share = f", {c / ten:.0%} of its first 10 s" if c is not None and ten else ""
            return f"{label} ({ms} ms) {c if c is not None else '?'} s{share}"

        print(f"{head}: process {pid}; CPU by its end [{launch['how']}] " + part("", launch["end"]).strip()
              + "; " + part("by the next launch", nxt) + f"; by 10 s {ten} s")


if __name__ == "__main__":
    if sys.argv[1] == "sample":
        sample(sys.argv[2], sys.argv[3])
    else:
        report(sys.argv[2], sys.argv[3])

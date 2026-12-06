#!/usr/bin/env python3
"""Probe only (gatefold#1063): summarizes a Time Profiler export (`xctrace export --xpath ...time-profile`) for one
process: its samples over time, by thread, and its heaviest functions, self and inclusive. Also the samples of every
process in the same window, to show whether the machine was short of CPU.
    probe-xctrace.py <time-profile.xml> <pid> [reader.log]
"""
import collections
import sys
import xml.etree.ElementTree as ET

path, want = sys.argv[1], sys.argv[2].strip()
ids = {}


def res(e):
    if e is None:
        return None
    r = e.get("ref")
    return ids.get(r, e) if r else e


def index(e):
    i = e.get("id")
    if i:
        ids[i] = e
    for c in e:
        index(c)


rows = []
for ev, e in ET.iterparse(path, events=("end",)):
    if e.tag == "row":
        index(e)
        rows.append(e)

proc_samples = collections.Counter()
proc_names = {}
mine = []
for row in rows:
    th = res(row.find("thread"))
    if th is None:
        continue
    pr = res(th.find("process"))
    pid = None
    if pr is not None:
        p = res(pr.find("pid"))
        pid = p.text if p is not None else None
        proc_names[pid] = pr.get("fmt", "?")
    t = res(row.find("sample-time"))
    w = res(row.find("weight"))
    ms = int(w.text) / 1e6 if w is not None and w.text else 1.0
    proc_samples[pid] += ms
    if pid == want:
        bt = res(row.find("tagged-backtrace"))
        if bt is None:
            bt = res(row.find("backtrace"))
        frames = []
        if bt is not None:
            for f in bt:
                f = res(f)
                if f.tag != "frame":
                    continue
                b = res(f.find("binary"))
                frames.append((f.get("name") or f.get("addr") or "?") + "  [" + (b.get("name") if b is not None else "?") + "]")
        state = res(row.find("thread-state"))
        mine.append((int(t.text) if t is not None else 0, th.get("fmt", "?"), state.text if state is not None else "", ms, frames))

print(f"rows {len(rows)}; process {want}: {len(mine)} samples, {sum(m[3] for m in mine):.0f} ms of CPU")
if mine:
    t0 = min(m[0] for m in mine)
    t1 = max(m[0] for m in mine)
    print(f"its samples from {t0/1e9:.3f} s to {t1/1e9:.3f} s of the trace")
    bins = collections.Counter()
    for m in mine:
        bins[int(m[0] / 250e6)] += m[3]
    print("its CPU ms per 250 ms of the trace:")
    for b in range(int(t0 / 250e6), int(t1 / 250e6) + 1):
        print(f"  {b*0.25:6.2f} s  {bins[b]:6.1f}")
    print("by thread:")
    byth = collections.Counter()
    for m in mine:
        byth[m[1]] += m[3]
    for th, ms in byth.most_common(10):
        print(f"  {ms:7.1f} ms  {th}")
    selfc = collections.Counter()
    incl = collections.Counter()
    bins_c = collections.Counter()
    for m in mine:
        if m[4]:
            selfc[m[4][0]] += m[3]
            for f in set(m[4]):
                incl[f] += m[3]
            bins_c[m[4][0].split("[")[-1].rstrip("]")] += m[3]
    total = sum(m[3] for m in mine) or 1
    print("self time by library:")
    for f, ms in bins_c.most_common(15):
        print(f"  {ms:7.1f} ms {100*ms/total:5.1f}%  {f}")
    print("self time, top 40:")
    for f, ms in selfc.most_common(40):
        print(f"  {ms:7.1f} ms {100*ms/total:5.1f}%  {f[:200]}")
    print("inclusive time, top 80:")
    for f, ms in incl.most_common(80):
        print(f"  {ms:7.1f} ms {100*ms/total:5.1f}%  {f[:200]}")
print("every process in the trace, CPU ms, top 25:")
for pid, ms in proc_samples.most_common(25):
    print(f"  {ms:8.1f} ms  {proc_names.get(pid, '?')}")

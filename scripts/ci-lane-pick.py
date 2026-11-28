#!/usr/bin/env python3
"""CI only: pick each UI shard's lane on a pull request, from the lanes that are free now (gatefold#286).

    python3 -I scripts/ci-lane-pick.py pick       # GH_TOKEN, GH_REPO, RUN_ID, FULL, FIRED set; writes lanes= to $GITHUB_OUTPUT
    python3 -I scripts/ci-lane-pick.py --selftest

A pull request's shards wait in POOL shared lanes (ui-tests.yml's `gatefold-macos-pr-lane-shard-<n>`, `queue: max`),
which every open pull request draws on and which cap gatefold's pull requests at POOL Macs for shards. A lane fixed in
app.yml's matrix made a pull request queue behind a busy lane while others sat empty: from 2026-11-27 17:30 to 11-28
18:02, 40,082 job-minutes of waiting happened with 10 or more Macs free, every one of them with a lane empty, and at
17:30 about 35 shards waited in two lanes while the other 34 were idle. So `changes` runs this before any shard is
created: it reads the shards still waiting or running in the other pull requests' App runs (each run's picks are on
its `What this change touches` job, as the annotation `Lanes picked`), counts each lane's expected minutes (half a
shard's `timeout`, which is twice its measured time plus margins; less what a running one has already spent), and
gives this run's shards that will run, longest first, each to the lane with the fewest minutes ahead of it.

Anything it can't read (the API, a run without the annotation, which came before this) counts as nothing in the
lanes, and if it fails outright each shard keeps its `lane` from app.yml's matrix, 1 to 18 (the callers fall back to
`matrix.lane`): fewer lanes, never more Macs. Main pushes and dispatch runs don't use it; their shards wait in lanes of
their own (see "macOS lanes" in app.yml).
"""
import datetime as dt
import importlib.util
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, "..", ".github", "workflows", "app.yml")
# Shared lanes for pull requests' shards: 36, as when odd and even pull requests each had 18 (scripts/ci-lanes.py's
# SHARD_POOL, which checks that the group and BUDGET agree).
POOL = 36
TITLE = "Lanes picked"
CHANGES = "What this change touches"
SHARD_JOB = re.compile(r"^(?:.+ shard|Retry) \((?P<shard>[^)]+)\) / Tests$")
WAITING = ("queued", "in_progress", "waiting", "pending", "requested")


def _shards():
    spec = importlib.util.spec_from_file_location("ci_shards", os.path.join(HERE, "ci-shards.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def entries(text):
    """[{shard, timeout, lane, pr_tests, pr_when}] for every first-try shard in app.yml."""
    out = []
    for job, _device, e in _shards().shards(text):
        if job.startswith("retry"):
            continue
        out.append({"shard": e["shard"], "timeout": int(e["timeout"]), "lane": int(e["lane"]),
                    "pr_tests": e.get("pr_tests", ""), "pr_when": e.get("pr_when", "")})
    return out


def runs_here(entry, full, fired):
    """ui-tests.yml's `run` job condition on a pull request (its `passed` input is the merge queue's only)."""
    return full != "false" or (entry["pr_tests"] != "none"
                               and f" {entry['pr_when']} " in f" {fired} ")


def expected(timeout):
    return timeout / 2


def remaining(job, now):
    """Minutes a laned job still holds its lane: all of them while it waits, less what it has run."""
    minutes = expected(job["timeout"])
    if job.get("started_at") and job.get("status") == "in_progress":
        started = dt.datetime.fromisoformat(job["started_at"].replace("Z", "+00:00"))
        minutes -= (now - started).total_seconds() / 60
    return max(minutes, 1.0)


def pick(shards, inflight, now, full, fired, pool=POOL):
    """{shard: lane} and {lane: minutes} after picking. inflight: the other runs' unfinished laned jobs, {shard, lane,
    status, started_at, timeout}. A shard that won't run keeps its matrix lane: it never enters one."""
    load = {n: 0.0 for n in range(1, pool + 1)}
    for job in inflight:
        if job["lane"] in load:
            load[job["lane"]] += remaining(job, now)
    lanes = {e["shard"]: e["lane"] for e in shards}
    for e in sorted((e for e in shards if runs_here(e, full, fired)), key=lambda e: (-e["timeout"], e["shard"])):
        n = min(load, key=lambda k: (load[k], k))
        lanes[e["shard"]] = n
        load[n] += expected(e["timeout"])
    return lanes, load


def picks_of(annotations):
    """The {shard: lane} a run's `changes` job recorded, or None."""
    for a in annotations:
        if a.get("title") == TITLE:
            try:
                got = json.loads(a.get("message") or "")
            except ValueError:
                return None
            if isinstance(got, dict) and all(isinstance(v, int) for v in got.values()):
                return got
    return None


def inflight(api, run_id, timeouts):
    """The other pull requests' App runs' unfinished laned shard jobs, with the lanes those runs picked."""
    out, seen = [], set()
    for status in WAITING:
        for run in api(f"actions/workflows/app.yml/runs?event=pull_request&status={status}&per_page=100", "workflow_runs"):
            if run["id"] in seen or str(run["id"]) == str(run_id):
                continue
            seen.add(run["id"])
            jobs = api(f"actions/runs/{run['id']}/jobs?filter=latest&per_page=100", "jobs")
            changes = next((j for j in jobs if j["name"] == CHANGES), None)
            picks = picks_of(api(f"check-runs/{changes['id']}/annotations?per_page=100", None)) if changes else None
            if not picks:
                continue
            for j in jobs:
                m = SHARD_JOB.match(j["name"])
                if not m or j["status"] == "completed" or m.group("shard") not in picks:
                    continue
                out.append({"shard": m.group("shard"), "lane": picks[m.group("shard")], "status": j["status"],
                            "started_at": j.get("started_at"), "timeout": timeouts.get(m.group("shard"), 60)})
    return out


def gh_api(path, key):
    """Every item of a paginated GitHub API list (key: the list's field, None for a bare list)."""
    jq = f".{key}[]|tojson" if key else ".[]|tojson"
    out = subprocess.run(["gh", "api", "--paginate", f"repos/{os.environ['GH_REPO']}/{path}", "--jq", jq],
                         check=True, capture_output=True, text=True, timeout=60).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip()]


def run_pick(text, api, env, now, out):
    shards = entries(text)
    full, fired = env.get("FULL", ""), env.get("FIRED", "")
    try:
        others = inflight(api, env.get("RUN_ID", ""), {e["shard"]: e["timeout"] for e in shards})
    except Exception as err:  # noqa: BLE001 - any trouble reading GitHub: pick from empty lanes, still within POOL
        out(f"::warning::Could not read the other pull requests' lanes ({type(err).__name__}); picking as if they were empty.")
        others = []
    lanes, load = pick(shards, others, now, full, fired)
    running = sorted(e["shard"] for e in shards if runs_here(e, full, fired))
    out(f"{len(others)} shard(s) of other pull requests wait or run in the lanes; this run's {len(running)} shard(s):")
    for s in running:
        out(f"  {s}: lane {lanes[s]}")
    out("Minutes ahead in each lane after picking: " + ", ".join(f"{n}={m:.0f}" for n, m in load.items()))
    picked = json.dumps({s: lanes[s] for s in running}, separators=(",", ":"), sort_keys=True)
    out(f"::notice title={TITLE}::{picked}")
    return json.dumps(lanes, separators=(",", ":"), sort_keys=True)


def emit(value):
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a") as f:
            f.write(f"lanes={value}\n")


def selftest():
    failed = 0

    def check(ok, what):
        nonlocal failed
        print(("ok   " if ok else "FAIL ") + what)
        failed += not ok

    now = dt.datetime(2026, 11, 28, 18, 0, tzinfo=dt.timezone.utc)
    s = lambda name, timeout, lane=1, pr_tests="none", pr_when="": {
        "shard": name, "timeout": timeout, "lane": lane, "pr_tests": pr_tests, "pr_when": pr_when}
    six = [s(f"x{i}", 60, lane=2) for i in range(6)]

    # 2026-11-28 17:30: six shards fixed to lane 2 queued behind each other while the other lanes sat empty.
    lanes, _ = pick(six, [], now, "true", "")
    check(len(set(lanes.values())) == 6, f"a full run's shards spread over empty lanes, not one lane: {lanes}")
    check(all(1 <= n <= POOL for n in lanes.values()), "every lane is within the pool")

    busy = [{"shard": "o", "lane": n, "status": "pending", "started_at": None, "timeout": 60} for n in range(1, 35)]
    lanes, _ = pick([s("a", 60), s("b", 60)], busy, now, "true", "")
    check(sorted(lanes.values()) == [35, 36], f"shards go to the lanes nobody waits in: {lanes}")

    almost = [{"shard": "o", "lane": n, "status": "pending", "started_at": None, "timeout": 60} for n in range(2, POOL + 1)]
    almost.append({"shard": "o", "lane": 1, "status": "in_progress", "started_at": "2026-11-28T17:35:00Z", "timeout": 60})
    lanes, _ = pick([s("a", 60)], almost, now, "true", "")
    check(lanes["a"] == 1, f"a lane whose shard is nearly done beats one whose shard hasn't started: {lanes}")

    lanes, load = pick([s("long", 120), s("short", 20), s("mid", 60)], [], now, "true", "", pool=2)
    check(lanes["long"] == 1 and lanes["mid"] == 2 and lanes["short"] == 2, f"longest first, each to the lightest lane: {lanes}")
    check(load == {1: 60.0, 2: 40.0}, f"the lanes' minutes add up: {load}")

    some = [s("fires", 60, lane=7, pr_tests="ReaderUITests", pr_when="reader"), s("idle", 60, lane=9)]
    lanes, load = pick(some, [], now, "false", "reader")
    check(lanes == {"fires": 1, "idle": 9} and sum(load.values()) == 30, f"only shards that run take lane minutes: {lanes} {load}")
    lanes, _ = pick(some, [], now, "false", "")
    check(lanes == {"fires": 7, "idle": 9}, f"nothing fired, nothing picked: {lanes}")
    check(not runs_here(s("a", 60, pr_tests="T", pr_when=""), "false", "reader"), "an empty pr_when never fires")

    check(picks_of([{"title": "x", "message": "{}"}, {"title": TITLE, "message": '{"a":3}'}]) == {"a": 3}, "a run's picks are read back")
    check(picks_of([{"title": TITLE, "message": "not json"}]) is None, "a garbled annotation counts as no picks")

    def fake(runs, jobs, notes):
        def api(path, key):
            if path.startswith("actions/workflows/app.yml/runs"):
                return runs if "status=queued" in path else []
            m = re.match(r"actions/runs/(\d+)/jobs", path)
            if m:
                return jobs[int(m.group(1))]
            m = re.match(r"check-runs/(\d+)/annotations", path)
            return notes.get(int(m.group(1)), [])
        return api

    jobs = {
        1: [{"id": 11, "name": CHANGES, "status": "completed"},
            {"id": 12, "name": "iPad taps shard (a) / Tests", "status": "in_progress", "started_at": "2026-11-28T17:50:00Z"},
            {"id": 13, "name": "Retry (b) / Tests", "status": "queued"},
            {"id": 14, "name": "iPad taps shard (c) / Tests", "status": "completed"},
            {"id": 15, "name": "Build for testing", "status": "in_progress"}],
        2: [{"id": 21, "name": CHANGES, "status": "completed"},
            {"id": 22, "name": "Duo shard (a) / Tests", "status": "pending"}],
        3: [{"id": 31, "name": "iPad taps shard (a) / Tests", "status": "pending"}],
    }
    notes = {11: [{"title": TITLE, "message": '{"a":4,"b":5,"c":6}'}], 21: []}
    got = inflight(fake([{"id": 1}, {"id": 2}, {"id": 3}, {"id": 9}], {**jobs, 9: []}, notes), 9, {"a": 80, "b": 40})
    check([(j["shard"], j["lane"], j["timeout"]) for j in got] == [("a", 4, 80), ("b", 5, 40)],
          f"only unfinished shard jobs of runs that recorded picks count, this run left out: {got}")

    text = open(APP, encoding="utf-8").read()
    shards = entries(text)
    check(len(shards) > 40 and all(1 <= e["lane"] <= 18 for e in shards), f"app.yml's {len(shards)} shards each have a matrix lane")
    lines = []
    value = run_pick(text, lambda *_: (_ for _ in ()).throw(subprocess.CalledProcessError(1, "gh")), {"FULL": "true"}, now, lines.append)
    picked = json.loads(value)
    check(set(picked) == {e["shard"] for e in shards} and all(1 <= n <= POOL for n in picked.values()),
          "with GitHub unreadable every shard still gets a lane in the pool")
    check(any(l.startswith("::warning::") for l in lines) and any(l.startswith(f"::notice title={TITLE}::") for l in lines),
          "it warns, and records its picks for the next run")
    worst = max(sum(e["timeout"] / 2 for e in shards if picked[e["shard"]] == n) for n in range(1, POOL + 1))
    check(worst <= max(e["timeout"] for e in shards), f"a lone full run's busiest lane holds about one shard ({worst:.0f} min)")
    print(f"{failed} failed")
    return 1 if failed else 0


def main(argv):
    if argv[1:] == ["--selftest"]:
        return selftest()
    if argv[1:] == ["pick"]:
        text = open(APP, encoding="utf-8").read()
        value = run_pick(text, gh_api, os.environ, dt.datetime.now(dt.timezone.utc), print)
        emit(value)
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))

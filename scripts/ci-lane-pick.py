#!/usr/bin/env python3
"""CI only: pick each UI shard's lane, from the lanes that are free now (gatefold#286).

    python3 -I scripts/ci-lane-pick.py pick       # GH_TOKEN, GH_REPO, RUN_ID, EVENT, FULL, FIRED, CI_ONLY set; writes lanes= to $GITHUB_OUTPUT
    python3 -I scripts/ci-lane-pick.py --selftest

A pull request's shards wait in POOL shared lanes (ui-tests.yml's `gatefold-macos-pr-lane-shard-<n>`, `queue: max`),
which every open pull request draws on and which cap gatefold's pull requests at POOL Macs for shards. A main push's
shards wait in MAIN_POOL lanes of main's own (`gatefold-macos-main-lane-shard-<n>`), which no pull request uses: main's
App runs share one group, so one runs at a time, and its shards are laid out over empty lanes, longest first by each
one's median time over main's last full runs (`history`; half its limit without one), reading no pull request's run. A
lane fixed in
app.yml's matrix made a pull request queue behind a busy lane while others sat empty: from 2026-11-27 17:30 to 11-28
18:02, 40,082 job-minutes of waiting happened with 10 or more Macs free, every one of them with a lane empty, and at
17:30 about 35 shards waited in two lanes while the other 34 were idle. So `changes` runs this before any shard is
created: it reads the shards still waiting or running in the other pull requests' App runs (each run's picks are on
its `What this change touches` job, as the annotation `Lanes picked`), counts each lane's expected minutes (half a
shard's limit, which ci-shards.py `timeouts` derives as twice its measured time plus margins; less what a running one
has already spent), and gives this run's shards that will run, longest first, each to the lane with the fewest
minutes ahead of it.

Anything it can't read (the API, a run without the annotation, which came before this) counts as nothing in the
lanes, and if it fails outright each shard keeps its `lane` from app.yml's matrix, 1 to 15 (the callers fall back to
`matrix.lane`): fewer lanes, never more Macs. Dispatch and merge-queue runs don't use it; their shards wait in groups of
their own (see "macOS lanes" in app.yml).
"""
import datetime as dt
import importlib.util
import json
import os
import re
import statistics
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, "..", ".github", "workflows", "app.yml")
# Shared lanes for pull requests' shards, and main's own for its pushes' shards (scripts/ci-lanes.py's SHARD_POOL and
# MAIN_SHARD_POOL, which check that the groups and the budgets agree). Main gets Macs first: 21 lanes in all for main,
# 25 for pull requests and 4 for everything else, 50 slots (see BUDGET there). Main's shards had 19 lanes and pull
# requests' 16 until main gave 3 up (scripts/ci-lanes.py, PICK_LANES, says why).
# A pull request's shard retry (app.yml's retry-<group>) waits in the one lane after POOL, of its own: in its first try's
# lane it queued behind every shard other pull requests had put there since its run began (#632's run 46579994536,
# duo-place-finetune's retry from 07:27, behind runs from 06:55). The picker never gives it out.
POOL = 18
RETRY_LANE = 19
MAIN_POOL = 16
TITLE = "Lanes picked"
CHANGES = "What this change touches"
SHARD_JOB = re.compile(r"^(?:.+ shard|Retry) \((?P<shard>[^)]+)\) / Tests$")
WAITING = ("queued", "in_progress", "waiting", "pending", "requested")
# Seconds to read the other runs before picking from what it has: well inside the step's 3-minute timeout, so the
# picks are always written and recorded.
READ_FOR = 90


def _shards():
    spec = importlib.util.spec_from_file_location("ci_shards", os.path.join(HERE, "ci-shards.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def repo_limits():
    """{shard: job limit in minutes}, as `changes` derives them from scripts/ci-shards/ (ci-shards.py `timeouts`)."""
    return {s: v[0] for s, v in _shards().timeouts().items()}


def entries(text, limits):
    """[{shard, timeout, lane, pr_tests, pr_when}] for every first-try shard in app.yml, `timeout` its limit."""
    out = []
    for job, _device, e in _shards().shards(text):
        if job.startswith("retry"):
            continue
        out.append({"shard": e["shard"], "timeout": limits[e["shard"]], "lane": int(e["lane"]),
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


# A CI-only pull request's full suite (a change to how a shard runs, `changes` output `ci-only` and `full`) waits in the
# pool's last CI_LANES lanes, never the rest. Product pull requests and CI canaries pick from every lane, so they pick
# first: on 2026-12-02 at 12:03 five CI pull requests' full suites held 89 of the 95 shard jobs in the 16 lanes, with
# 204 to 311 min ahead in each, and product pull requests queued behind them.
CI_LANES = 4


def pick(shards, inflight, now, full, fired, pool=POOL, turn=0, lanes_from=1, weights=None):
    """{shard: lane} and {lane: minutes} after picking. inflight: the other runs' unfinished laned jobs, {shard, lane,
    status, started_at, timeout}. A shard that won't run keeps its matrix lane: it never enters one. Ties go to the
    lane `turn` (this run's id) points at first, so two runs that start together, neither seeing the other, don't
    stack the same shards in the same lanes. Shards go only to lanes `lanes_from` to `pool` (a CI-only full suite's).
    `weights`: {shard: minutes} a shard is expected to hold its lane (main's medians, `history`); a shard without one
    weighs half its limit (`expected`)."""
    weights = weights or {}
    weight = lambda e: weights.get(e["shard"]) or expected(e["timeout"])
    load = {n: 0.0 for n in range(1, pool + 1)}
    order = lambda k: (load[k], (k - 1 - turn) % pool)
    for job in inflight:
        if job["lane"] in load:
            load[job["lane"]] += remaining(job, now)
    lanes = {e["shard"]: e["lane"] for e in shards}
    for e in sorted((e for e in shards if runs_here(e, full, fired)), key=lambda e: (-weight(e), e["shard"])):
        n = min((k for k in load if k >= lanes_from), key=order)
        lanes[e["shard"]] = n
        load[n] += weight(e)
    return lanes, load


# Main's layout weighs each shard by its median real time (start to end of its Tests job) over main's last HISTORY full
# runs: a push that ran at least FULL_RUN shards, so a proven push (no shards, or Real unfold's alone) doesn't count.
# A limit is twice a shard's slowest passes plus margins, so it ranks shards by their worst runs, not their usual
# ones: on main run 46820264138 (2026-12-02) a shard ranked short ran long and landed behind another long one, and a
# replay of that run over 16 lanes added 18 min. A shard with no passing time in them weighs half its limit.
HISTORY = 5
FULL_RUN = 20


def history(api, deadline=None, warn=print):
    """({shard: median minutes}, [run ids used]) over main's last HISTORY full push runs of App: each shard's passing
    Tests jobs, a retry's too. A run it can't read is skipped; past `deadline` (a time.monotonic()) it stops."""
    times, used = {}, []
    for run in api("actions/workflows/app.yml/runs?branch=main&event=push&status=completed&per_page=30", "workflow_runs"):
        if len(used) == HISTORY or (deadline is not None and time.monotonic() > deadline):
            break
        try:
            jobs = api(f"actions/runs/{run['id']}/jobs?filter=latest&per_page=50", "jobs")
        except Exception as err:  # noqa: BLE001 - one unreadable run is skipped, not the history
            warn(f"::warning::Could not read main run {run['id']}'s shard times ({type(err).__name__}); skipped.")
            continue
        ran = [(m.group("shard"), j) for j in jobs or [] for m in [SHARD_JOB.match(j.get("name", ""))]
               if m and j.get("started_at") and j.get("completed_at") and j.get("conclusion") in ("success", "failure", "cancelled")]
        if len(ran) < FULL_RUN:
            continue
        used.append(run["id"])
        for shard, j in ran:
            if j["conclusion"] == "success":
                start, end = (dt.datetime.fromisoformat(j[k].replace("Z", "+00:00")) for k in ("started_at", "completed_at"))
                times.setdefault(shard, []).append((end - start).total_seconds() / 60)
    return {s: statistics.median(t) for s, t in times.items()}, used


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


def inflight(api, run_id, timeouts, warn=print, deadline=None):
    """The other pull requests' App runs' unfinished laned shard jobs, with the lanes those runs picked. A run it can't
    read counts as nothing, and so do the runs left when `deadline` (a time.monotonic()) passes."""
    out, seen = [], set()
    for status in WAITING:
        for run in api(f"actions/workflows/app.yml/runs?event=pull_request&status={status}&per_page=100", "workflow_runs"):
            if run["id"] in seen or str(run["id"]) == str(run_id):
                continue
            seen.add(run["id"])
            if deadline is not None and time.monotonic() > deadline:
                warn(f"::warning::Out of time reading the other runs' lanes; run {run['id']} and any after it count as nothing.")
                return out
            try:
                out += run_jobs(api, run["id"], timeouts)
            except Exception as err:  # noqa: BLE001 - one unreadable run counts as nothing, not every run
                warn(f"::warning::Could not read run {run['id']}'s lanes ({type(err).__name__}); it counts as nothing.")
    return out


def run_picks(api, run, jobs):
    """The picks `run`'s `changes` recorded (or None), and the attempt that recorded them. A rerun's latest attempt carries a copy of `changes` with a new id
    and no annotations, so they are read back from each earlier attempt, newest first: uncounted, a rerun's shards made
    their lanes look empty (run 46802792614's attempt 3 ran duo-reviewer-reopen in lane 16 while #919's run 46877150526
    picked lane 16 as the emptiest, 2026-12-02)."""
    changes = next((j for j in jobs if j["name"] == CHANGES), None)
    attempt = (changes or {}).get("run_attempt") or 1
    picks = picks_of(api(f"check-runs/{changes['id']}/annotations?per_page=100", None)) if changes else None
    while not picks and changes and attempt > 1:
        attempt -= 1
        earlier = api(f"actions/runs/{run}/attempts/{attempt}/jobs?per_page=100", "jobs")
        changes = next((j for j in earlier if j["name"] == CHANGES), None)
        picks = picks_of(api(f"check-runs/{changes['id']}/annotations?per_page=100", None)) if changes else None
    return picks, attempt


def run_jobs(api, run, timeouts):
    jobs = api(f"actions/runs/{run}/jobs?filter=latest&per_page=100", "jobs")
    picks, picked = run_picks(api, run, jobs)
    if not picks:
        return []
    shard_jobs = [(SHARD_JOB.match(j["name"]), j) for j in jobs]
    shard_jobs = [(m.group("shard"), j) for m, j in shard_jobs if m]
    if not shard_jobs:
        # Picked, but its shard jobs don't exist yet (they appear a few seconds after `changes` ends): all waiting.
        shard_jobs = [(s, {"status": "pending"}) for s in picks]
    # A retry waits in RETRY_LANE, not the lane its first try was picked; so does a shard rerun by hand in a later
    # attempt than the one that picked (app.yml's shard callers, `changes` output `attempt`).
    def retried(j):
        return j.get("name", "").startswith("Retry (") or (j.get("run_attempt") or 0) > picked
    return [{"shard": s, "lane": RETRY_LANE if retried(j) else picks[s],
             "status": j["status"], "started_at": j.get("started_at"),
             "timeout": timeouts.get(s, 60)} for s, j in shard_jobs if j["status"] != "completed" and s in picks]


def gh_api(path, key):
    """Every item of a paginated GitHub API list (key: the list's field, None for a bare list)."""
    jq = f".{key}[]|tojson" if key else ".[]|tojson"
    out = subprocess.run(["gh", "api", "--paginate", f"repos/{os.environ['GH_REPO']}/{path}", "--jq", jq],
                         check=True, capture_output=True, text=True, timeout=30).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip()]


def env_limits(env):
    """The limits `changes` derived for this run (TIMEOUTS, step `timeouts`), or None."""
    try:
        got = json.loads(env.get("TIMEOUTS") or "")
    except ValueError:
        return None
    return got if isinstance(got, dict) and all(isinstance(v, int) for v in got.values()) else None


def run_pick(text, api, env, now, out, limits=None):
    limits = limits or env_limits(env) or repo_limits()
    shards = entries(text, limits)
    full, fired = env.get("FULL", ""), env.get("FIRED", "")
    run_id = env.get("RUN_ID", "")
    main = env.get("EVENT") == "push"
    weights, used = {}, []
    if main:
        # Main's lanes are its own and its runs go one at a time: nothing else is in them. Every shard runs on main.
        others, full = [], "true"
        try:
            weights, used = history(api, time.monotonic() + READ_FOR, out)
        except Exception as err:  # noqa: BLE001 - main's history unreadable: lay out by limits, as before
            out(f"::warning::Could not read main's shard times ({type(err).__name__}); laying out by each shard's limit.")
    else:
        try:
            others = inflight(api, run_id, {e["shard"]: e["timeout"] for e in shards}, out, time.monotonic() + READ_FOR)
        except Exception as err:  # noqa: BLE001 - the run list unreadable: pick from empty lanes, still within POOL
            out(f"::warning::Could not read the other pull requests' lanes ({type(err).__name__}); picking as if they were empty.")
            others = []
    ci_suite = not main and env.get("CI_ONLY") == "true" and full == "true"
    lanes, load = pick(shards, others, now, full, fired, pool=MAIN_POOL if main else POOL,
                       turn=0 if main else int(run_id) if run_id.isdigit() else 0,
                       lanes_from=POOL - CI_LANES + 1 if ci_suite else 1, weights=weights)
    running = sorted(e["shard"] for e in shards if runs_here(e, full, fired))
    if ci_suite:
        out(f"A CI-only full suite: lanes {POOL - CI_LANES + 1} to {POOL} only, so product pull requests keep the rest.")
    if main:
        known = sum(1 for e in shards if weights.get(e["shard"]))
        out(f"Main's layout: {known} of {len(shards)} shards by their median time over main's last {len(used)} full runs "
            f"({', '.join(map(str, used)) or 'none read'}), the rest by half their limit.")
    out(("A main push: main's own lanes, empty when its run begins" if main else
         f"{len(others)} shard(s) of other pull requests wait or run in the lanes") + f"; this run's {len(running)} shard(s):")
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

    busy = [{"shard": "o", "lane": n, "status": "pending", "started_at": None, "timeout": 60} for n in range(1, POOL - 1)]
    lanes, _ = pick([s("a", 60), s("b", 60)], busy, now, "true", "")
    check(sorted(lanes.values()) == [POOL - 1, POOL], f"shards go to the lanes nobody waits in: {lanes}")

    almost = [{"shard": "o", "lane": n, "status": "pending", "started_at": None, "timeout": 60} for n in range(2, POOL + 1)]
    almost.append({"shard": "o", "lane": 1, "status": "in_progress", "started_at": "2026-11-28T17:35:00Z", "timeout": 60})
    lanes, _ = pick([s("a", 60)], almost, now, "true", "")
    check(lanes["a"] == 1, f"a lane whose shard is nearly done beats one whose shard hasn't started: {lanes}")

    one, _ = pick(six, [], now, "true", "", turn=1)
    other, _ = pick(six, [], now, "true", "", turn=2)
    check(all(one[k] != other[k] for k in one), f"two runs that start together don't pick the same lanes: {one} {other}")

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

    def fake(runs, jobs, notes, attempts=None):
        def api(path, key):
            if path.startswith("actions/workflows/app.yml/runs"):
                return runs if "status=queued" in path else []
            m = re.match(r"actions/runs/(\d+)/attempts/(\d+)/jobs", path)
            if m:
                return (attempts or {})[(int(m.group(1)), int(m.group(2)))]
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
        4: [{"id": 41, "name": CHANGES, "status": "completed"}],
    }
    notes = {11: [{"title": TITLE, "message": '{"a":4,"b":5,"c":6}'}], 21: []}
    got = inflight(fake([{"id": 1}, {"id": 2}, {"id": 3}, {"id": 9}], {**jobs, 9: []}, notes), 9, {"a": 80, "b": 40})
    check([(j["shard"], j["lane"], j["timeout"]) for j in got] == [("a", 4, 80), ("b", RETRY_LANE, 40)],
          f"only unfinished shard jobs of runs that recorded picks count, this run left out, a retry in the retries' lane: {got}")
    lanes, load = pick([{"shard": "x", "timeout": 60, "lane": 1, "pr_tests": "", "pr_when": ""}], got, now, "true", "")
    check(RETRY_LANE not in load and lanes == {"x": 1} and max(load) == POOL < RETRY_LANE,
          f"a retry's lane is never picked and weighs no picked lane: {lanes} {load}")
    got = inflight(fake([{"id": 4}], jobs, {41: [{"title": TITLE, "message": '{"a":7,"b":8}'}]}), 9, {})
    check(sorted((j["shard"], j["lane"], j["status"]) for j in got) == [("a", 7, "pending"), ("b", 8, "pending")],
          f"a run that picked before its shard jobs exist counts all its picks as waiting: {got}")

    # A rerun's latest attempt carries a copy of `changes` with a new id and no annotations: run 46802792614's attempt 3
    # ran duo-reviewer-reopen in lane 16 while the picker counted nothing there, and #919's run 46877150526 picked lane
    # 16 as the emptiest (2026-12-02 12:03). Its picks are read from the attempt that recorded them.
    rerun = {5: [{"id": 51, "name": CHANGES, "status": "completed", "run_attempt": 3},
                 {"id": 54, "name": "Duo shard (r) / Tests", "status": "in_progress", "started_at": "2026-11-28T17:50:00Z"}]}
    earlier = {(5, 2): [{"id": 52, "name": CHANGES, "status": "completed", "run_attempt": 2}],
               (5, 1): [{"id": 53, "name": CHANGES, "status": "completed", "run_attempt": 1}]}
    got = inflight(fake([{"id": 5}], rerun, {53: [{"title": TITLE, "message": '{"r":16}'}]}, earlier), 9, {"r": 60})
    check([(j["shard"], j["lane"], j["status"]) for j in got] == [("r", 16, "in_progress")],
          f"a rerun's shards count in the lanes its first attempt picked: {got}")
    got = inflight(fake([{"id": 5}], rerun, {}, earlier), 9, {})
    check(got == [], f"a rerun no attempt of which recorded picks counts as nothing: {got}")

    # A shard rerun by hand ("Re-run failed jobs") reuses attempt 1's `changes` and its picks, so app.yml sends it to the
    # retries' lane: in its first try's lane it waited behind every shard queued there since (#932's run 46916889141,
    # ipad-reviewer-controls in lane 15 from 20:52 behind #795's 56 shards from 18:35). It counts there. "Re-run all
    # jobs" runs `changes` again, which picks afresh, and its shards count in those picks.
    later = {6: [{"id": 61, "name": CHANGES, "status": "completed", "run_attempt": 2},
                 {"id": 62, "name": "iPad reviewer shard (s) / Tests", "status": "pending", "run_attempt": 2},
                 {"id": 63, "name": "Duo shard (t) / Tests", "status": "in_progress", "run_attempt": 1,
                  "started_at": "2026-11-28T17:50:00Z"}]}
    first = {(6, 1): [{"id": 64, "name": CHANGES, "status": "completed", "run_attempt": 1}]}
    got = inflight(fake([{"id": 6}], later, {64: [{"title": TITLE, "message": '{"s":15,"t":3}'}]}, first), 9,
                   {"s": 20, "t": 30})
    check(sorted((j["shard"], j["lane"]) for j in got) == [("s", RETRY_LANE), ("t", 3)],
          f"a shard rerun by hand counts in the retries' lane, one still in its first attempt in its pick: {got}")
    again = {7: [{"id": 71, "name": CHANGES, "status": "completed", "run_attempt": 2},
                 {"id": 72, "name": "Duo shard (u) / Tests", "status": "pending", "run_attempt": 2}]}
    got = inflight(fake([{"id": 7}], again, {71: [{"title": TITLE, "message": '{"u":5}'}]}), 9, {"u": 20})
    check([(j["shard"], j["lane"]) for j in got] == [("u", 5)],
          f"a run rerun whole counts its shards in the lanes its new `changes` picked: {got}")

    def flaky(path, key):
        if path.startswith("check-runs/21/"):
            raise subprocess.CalledProcessError(1, "gh")
        return fake([{"id": 2}, {"id": 1}], jobs, {**notes, 21: None})(path, key)
    warned = []
    got = inflight(flaky, 9, {}, warned.append)
    check([j["shard"] for j in got] == ["a", "b"] and len(warned) == 1, f"one unreadable run counts as nothing, the rest still count: {got} {warned}")
    warned = []
    got = inflight(fake([{"id": 1}, {"id": 2}], jobs, notes), 9, {}, warned.append, deadline=time.monotonic() - 1)
    check(got == [] and "Out of time" in warned[0], f"past its deadline it stops reading and picks from what it has: {warned}")

    text = open(APP, encoding="utf-8").read()
    shards = entries(text, repo_limits())
    check(len(shards) > 40 and all(1 <= e["lane"] <= 18 for e in shards), f"app.yml's {len(shards)} shards each have a matrix lane")
    check(all(e["timeout"] >= 30 for e in shards), "each weighs its limit, derived from scripts/ci-shards/")
    check(env_limits({"TIMEOUTS": '{"a":150}'}) == {"a": 150} and env_limits({}) is None
          and env_limits({"TIMEOUTS": "[1]"}) is None, "it weighs this run's own limits when changes passes them")
    lines = []
    value = run_pick(text, lambda *_: (_ for _ in ()).throw(subprocess.CalledProcessError(1, "gh")), {"FULL": "true"}, now, lines.append)
    picked = json.loads(value)
    check(set(picked) == {e["shard"] for e in shards} and all(1 <= n <= POOL for n in picked.values()),
          "with GitHub unreadable every shard still gets a lane in the pool")
    check(any(l.startswith("::warning::") for l in lines) and any(l.startswith(f"::notice title={TITLE}::") for l in lines),
          "it warns, and records its picks for the next run")
    worst = max(sum(e["timeout"] / 2 for e in shards if picked[e["shard"]] == n) for n in range(1, POOL + 1))
    mean = sum(e["timeout"] / 2 for e in shards) / POOL
    check(worst <= 1.3 * mean, f"a lone full run's busiest lane is near the mean ({worst:.0f} against {mean:.0f} min)")
    check(all(1 <= e["lane"] <= POOL for e in shards), "every matrix lane (the fallback) is within the pull requests' pool")

    # A CI-only pull request's full suite waits in CI_LANES of the pool, the last ones, never the rest: on 2026-12-02 at
    # 12:03 five CI pull requests' full suites held 89 of the 95 shard jobs in the 16 lanes, 204 to 311 min ahead in
    # each, and product pull requests queued behind them. Product pull requests and canaries still pick from all 16.
    ci = [s(f"c{i}", 60) for i in range(10)]
    lanes, load = pick(ci, [], now, "true", "", lanes_from=POOL - CI_LANES + 1)
    check(set(lanes.values()) == set(range(POOL - CI_LANES + 1, POOL + 1)),
          f"a CI-only full suite spreads over its {CI_LANES} lanes and no others: {sorted(set(lanes.values()))}")
    check(CI_LANES == 4 and POOL - CI_LANES >= 8, f"CI-only full suites get {CI_LANES} of {POOL} lanes")
    product, _ = pick(ci, [{"shard": "o", "lane": n, "status": "pending", "started_at": None, "timeout": 60}
                           for n in range(1, POOL - CI_LANES + 1)], now, "true", "")
    check(set(product.values()) <= set(range(1, POOL + 1)) and len(set(product.values())) > CI_LANES,
          f"a product pull request still picks from every lane: {sorted(set(product.values()))}")
    texts = []
    picked = json.loads(run_pick(text, lambda *_: [], {"EVENT": "pull_request", "FULL": "true", "CI_ONLY": "true", "RUN_ID": "8"},
                                 now, texts.append))
    check(set(picked.values()) == set(range(POOL - CI_LANES + 1, POOL + 1)),
          f"run_pick keeps a CI-only full suite in its lanes: {sorted(set(picked.values()))}")
    check(any(f"CI-only full suite: lanes {POOL - CI_LANES + 1} to {POOL}" in t for t in texts), "and says so")
    picked = json.loads(run_pick(text, lambda *_: [], {"EVENT": "pull_request", "FULL": "true", "RUN_ID": "8"}, now, texts.append))
    check(len(set(picked.values())) == POOL, "a product pull request's full suite uses all the lanes")
    picked = json.loads(run_pick(text, lambda *_: [], {"EVENT": "pull_request", "FULL": "false", "FIRED": "smoke", "CI_ONLY": "true",
                                                       "RUN_ID": "8"}, now, texts.append))
    check(all(n <= POOL for n in picked.values()), "a CI canary picks as a product pull request does")

    # Main's layout packs by each shard's median real time over main's last full runs (`history`), and by half its
    # limit (`expected`, as today) when it has none: a limit ranks a shard by its slowest passes, so on main run
    # 46820264138 a shard ranked short ran long, landed behind another long one, and a replay at 16 lanes added 18 min.
    lanes, load = pick([s("long", 120), s("short", 20), s("mid", 60)], [], now, "true", "", pool=2, weights={"short": 90})
    check(lanes == {"short": 1, "long": 2, "mid": 2} and load == {1: 90.0, 2: 90.0},
          f"a median outranks a limit, and a shard with no history packs by half its limit: {lanes} {load}")
    lanes, _ = pick([s("a", 60, lane=3)], [], now, "false", "", weights={"a": 500})
    check(lanes == {"a": 3}, f"a shard that won't run keeps its lane, whatever its median: {lanes}")

    stamp = lambda m: f"2026-12-02T{10 + m // 60:02d}:{m % 60:02d}:00Z"
    J = lambda name, minutes, c="success": {"name": name, "status": "completed", "conclusion": c,
                                            "started_at": stamp(0), "completed_at": stamp(minutes)}
    full = lambda *extra: [J(f"Duo shard (f{i}) / Tests", 1) for i in range(FULL_RUN)] + list(extra)
    hist_runs = [{"id": i} for i in range(1, 9)]
    hist_jobs = {1: full(J("Duo shard (a) / Tests", 10)), 2: full(J("Duo shard (a) / Tests", 20)),
                 3: full(J("Duo shard (a) / Tests", 30), J("Duo shard (b) / Tests", 50, "failure")),
                 4: [J("Duo shard (a) / Tests", 59)],  # a proven push runs a few shards: not a full run
                 5: full(J("Retry (a) / Tests", 40), J("Duo shard (c) / Tests", 7, "cancelled")),
                 6: full(J("Duo shard (a) / Tests", 50), J("iPad place shard (d) / Main only", 3)),
                 7: full(J("Duo shard (a) / Tests", 59)), 8: full(J("Duo shard (a) / Tests", 59))}

    def hist_api(path, key):
        if path.startswith("actions/workflows/app.yml/runs?branch=main&event=push&status=completed"):
            return hist_runs
        m = re.match(r"actions/runs/(\d+)/jobs", path)
        if m:
            return hist_jobs[int(m.group(1))]
        raise AssertionError(f"a main push read {path}")
    medians, used = history(hist_api)
    check(used == [1, 2, 3, 5, 6], f"the history is main's last {HISTORY} full runs, a proven push skipped: {used}")
    check(medians.get("a") == 30 and medians.get("f0") == 1, f"each shard's median over them, a retry's pass too: {medians}")
    check("b" not in medians and "c" not in medians and "d" not in medians,
          f"a failed or cancelled try, or a job that isn't the tests, isn't a time: {sorted(medians)}")
    hist_jobs[2] = None
    warned = []  # its warning kept, not printed: that would be a real annotation on every run (ci-quiet-selftests.py)
    medians, used = history(lambda p, k: (_ for _ in ()).throw(RuntimeError("502")) if p == "actions/runs/2/jobs?filter=latest&per_page=50" else hist_api(p, k), warn=warned.append)
    check(used == [1, 3, 5, 6, 7], f"a run it can't read is skipped, not the history: {used}")
    check(warned == ["::warning::Could not read main run 2's shard times (RuntimeError); skipped."], f"and says so: {warned}")

    # A main push reads main's own history, never a pull request's run, and fills main's own pool.
    def no_reads(path, key):
        if path.startswith("actions/workflows/app.yml/runs?branch=main&event=push&status=completed"):
            return []
        raise AssertionError(f"a main push read {path}")
    lines = []
    picked = json.loads(run_pick(text, no_reads, {"EVENT": "push", "FULL": "true", "RUN_ID": "7"}, now, lines.append))
    used = set(picked.values())
    check(set(picked) == {e["shard"] for e in shards} and used == set(range(1, MAIN_POOL + 1)),
          f"a main push spreads all {len(picked)} shards over main's {MAIN_POOL} lanes: {sorted(used)}")
    check(not any(l.startswith("::warning::") for l in lines), "a main push reads nothing, so it warns of nothing")
    worst = max(sum(e["timeout"] / 2 for e in shards if picked[e["shard"]] == n) for n in used)
    mean = sum(e["timeout"] / 2 for e in shards) / MAIN_POOL
    check(worst <= 1.3 * mean, f"main's busiest lane is near the mean ({worst:.0f} against {mean:.0f} min)")
    picked = json.loads(run_pick(text, no_reads, {"EVENT": "push", "FULL": "false", "FIRED": ""}, now, lines.append))
    check(len(set(picked.values())) == MAIN_POOL, "on main every shard runs, whatever FULL says")
    check(any(f"0 of {len(shards)} shards by their median time" in l for l in lines), f"with no history it says so: {lines[-3:]}")
    longest = max(shards, key=lambda e: e["timeout"])["shard"]
    shortest = min(shards, key=lambda e: e["timeout"])["shard"]
    hist_jobs.update({n: full(J(f"Duo shard ({shortest}) / Tests", 400), J(f"Duo shard ({longest}) / Tests", 2)) for n in hist_jobs})
    lines = []
    picked = json.loads(run_pick(text, hist_api, {"EVENT": "push", "FULL": "true", "RUN_ID": "7"}, now, lines.append))
    alone = [s_ for s_, n in picked.items() if n == picked[shortest]]
    check(alone == [shortest], f"main packs by medians: the shard whose median is longest gets a lane to itself: {alone}")
    check(any(f"2 of {len(shards)} shards by their median time over main's last {HISTORY} full runs" in l for l in lines),
          f"and says how many it packed by their median: {[l for l in lines if 'median' in l]}")
    lines = []

    def broken(path, key):
        raise RuntimeError("HTTP 502")
    picked = json.loads(run_pick(text, broken, {"EVENT": "push", "FULL": "true", "RUN_ID": "7"}, now, lines.append))
    check(set(picked.values()) == set(range(1, MAIN_POOL + 1)) and any(l.startswith("::warning::") and "limit" in l for l in lines),
          f"main's history unreadable: a warning, and the layout by limits, as before: {[l for l in lines if 'warning' in l]}")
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

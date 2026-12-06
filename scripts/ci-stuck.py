#!/usr/bin/env python3
"""Cancel a workflow run whose job has outlived its own timeout: GitHub lost the runner and never will.

Merge-group run 44213268613's "Unfold with a book open" sat in_progress for 78 min past its 75-min timeout; the runner
was gone, so GitHub never ended the job, a plain cancel did nothing, and the merge queue stalled for about 2 h until
`POST .../actions/runs/<id>/force-cancel`. This finds such runs, cancels them, and force-cancels any still running
after a wait.

    python3 -I scripts/ci-stuck.py check [--act]   # GITHUB_REPOSITORY, GITHUB_TOKEN; --act cancels, else it only says
    python3 -I scripts/ci-stuck.py --selftest

A job's limit is its workflow's: the largest `timeout-minutes:` (and matrix `timeout:`, for a reusable workflow's
callers) in that workflow file, or GitHub's default 360 min when a job there sets none; App's UI shard jobs count
the longest limit scripts/ci-shards.py derives from scripts/ci-shards/ for them. An App shard past that runs to its
own limit, the one its run's `changes` job recorded (annotation "Shard limits"): a pull request's smoke shard counts
the UI test classes it edits, and can run well past the usual longest. Never a guess: a job of
a Real unfold place (app.yml's `unfold`, timeout 77) counts App's limit, its slowest shard's 118. A job is stuck when
it has been in_progress for that limit plus GRACE minutes, counted from its own `started_at` (a job waiting in a
lane is queued, not in_progress, so its wait never counts). Merge-group runs go first, then pull requests, then the
rest. A run younger than its workflow's limit plus GRACE can't have a stuck job, so its jobs are never read. HTTP 403 or 429 stops it at once, with a warning, and it acts no further.

It also cancels a ghost (#971): a run GitHub left `queued` with no job in its latest attempt, which no job timeout
can catch. App run 46915450757, a push to main, ran its first attempt; a rerun asked for at 17:07:08Z never got its
attempt, and the run sat queued for about 20 h while later App runs on main ran. A run counts as a ghost once it has
been queued GHOST_AFTER (60) min since it was last asked for (created, or rerun) with no job in its latest attempt,
while a run of its workflow and branch created since has run;
it is cancelled, force-cancelled after the same wait if it is still open, and listed in the step summary. A queued
run with a job is waiting for a runner, and a `pending` run is held by its concurrency group: neither counts. A quiet
tick reads two pages of runs, the in-progress ones and the queued ones.
"""
import contextlib
import datetime
import importlib.util
import io
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

GRACE = 5  # minutes past the limit before a job counts as stuck
DEFAULT = 360  # GitHub's job timeout when a job sets none
FORCE_AFTER = 120  # seconds between the cancel and the force-cancel
GHOST_AFTER = 60  # minutes a run may sit queued with no job before it can count as a ghost (#971)
STARTED = {"success", "failure", "timed_out", "neutral"}  # conclusions only a run that started can reach
DERIVED = "fromJSON(needs.changes.outputs.timeouts)[matrix.shard]"  # what App's shard jobs pass as `timeout`
LIMITS_TITLE = "Shard limits"  # the annotation App's `changes` job records each shard's limit in, for this run
CHANGES = "What this change touches"  # that job's name
APP_PATH = ".github/workflows/app.yml"
SHARD_JOB = re.compile(r"^(?:.+ shard|Retry) \((?P<shard>[^)]+)\) / ")
ORDER = {"merge_group": 0, "pull_request": 1}
# No App shard's limit is shorter: 30 of setup, 5 for ci-within to stop the tests, 12 for the logs, plus twice its tests'
# time (scripts/ci-shards.py `timeouts`; the selftest checks every shard's against it). An App run younger than this
# plus GRACE has no shard past its own limit, so its jobs aren't read.
SHARD_FLOOR = 47
WORKFLOWS = Path(__file__).resolve().parent.parent / ".github" / "workflows"


class Stop(Exception):
    """GitHub said 403 or 429: stop calling it."""


def choice(value):
    """The largest minutes an expression of the form `${{ cond && 12 || 35 }}` can give, or None. Each `||` branch
    but the last must end `&& <literal>` and the last must be a literal; anything else (an input, fromJSON, a `||`
    inside a condition) can't be read here, so it is None."""
    m = re.fullmatch(r"\$\{\{(.*)\}\}", value.strip())
    if not m:
        return None
    *picks, last = m.group(1).split("||")
    got = [re.fullmatch(r".*&&\s*(\d+)\s*", p, re.S) for p in picks] + [re.fullmatch(r"\s*(\d+)\s*", last)]
    return max(int(g.group(1)) for g in got) if picks and all(got) else None


def limit(text, derived=None):
    """A workflow file's longest job timeout in minutes: the largest literal `timeout-minutes:` or matrix `timeout:`
    (or the larger literal of a job's `cond && N || M`), or DEFAULT when a job that runs on a runner sets none (any
    other expression counts as none: it can't be read here). App's UI shard jobs pass the limits `changes` derives from
    scripts/ci-shards/ (DERIVED), so a file that passes them counts `derived`, the longest of those, or DEFAULT when
    that can't be read."""
    nums = [int(n) for n in re.findall(r"^\s*(?:-\s+)?timeout(?:-minutes)?:\s*(\d+)\s*(?:#.*)?$", text, re.M)]
    if DERIVED in text:
        if derived is None:
            return DEFAULT
        nums.append(derived)
    body = text.split("\njobs:\n", 1)[1] if "\njobs:\n" in text else ""
    for block in re.split(r"\n(?=  [A-Za-z0-9_-]+:[ \t]*\n)", "\n" + body):
        if not re.search(r"^    runs-on:", block, re.M):
            continue
        own = re.search(r"^    timeout-minutes:[ \t]*(.*?)[ \t]*(?:#.*)?$", block, re.M)
        value = own.group(1) if own else ""
        if value.isdigit():
            continue
        picked = choice(value)
        if picked is None:
            return DEFAULT
        nums.append(picked)
    return max(nums) if nums else DEFAULT


def minutes(since, now):
    began = datetime.datetime.fromisoformat(since.replace("Z", "+00:00"))
    return (now - began).total_seconds() / 60


def stuck(runs, limits, jobs_of, now, recorded=lambda run, jobs: None):
    """[(run, job, minutes in progress, limit)] for each in-progress run with a job past its limit + GRACE, merge
    groups first. `limits` maps a workflow path to its limit; `jobs_of(run id)` reads a run's jobs. An App UI shard
    runs to its own limit, the one its run recorded (`recorded(run, jobs)`, {shard: minutes} or None), shorter or
    longer than App's longest (#1076): a 58-min shard's lost runner is caught near its 58, not App's 254. So an App
    run's jobs are read once it is SHARD_FLOOR + GRACE old, and its record only once a shard is that far in."""
    found = []
    for run in sorted(runs, key=lambda r: (ORDER.get(r.get("event"), 2), r["id"])):
        if run.get("status") != "in_progress":
            continue
        path = run.get("path", "").split("@")[0]
        lim = limits.get(path, DEFAULT)
        soonest = min(lim, SHARD_FLOOR) if path == APP_PATH else lim
        if minutes(run.get("run_started_at") or run["created_at"], now) < soonest + GRACE:
            continue  # no job of it can be over yet: don't read its jobs
        jobs = jobs_of(run["id"])
        going = [(j, minutes(j["started_at"], now)) for j in jobs
                 if j.get("status") == "in_progress" and j.get("started_at")]
        shard = lambda j: path == APP_PATH and SHARD_JOB.match(j.get("name", ""))
        own = None
        if any(shard(j) and m >= SHARD_FLOOR + GRACE for j, m in going):
            own = recorded(run, jobs)
        late = [(j, m, shard_limit(j, own, run, lim) if shard(j) else lim) for j, m in going]
        late = [(j, m, o) for j, m, o in late if m >= o + GRACE]
        if late:
            j, m, own = max(late, key=lambda x: x[1])
            found.append((run, j, m, own))
    return found


def shard_limit(job, own, run, lim):
    """An App shard job's limit: its shard's as its run recorded it, shorter or longer than the workflow's (#1076); the
    workflow's for a job that's no shard or that the record doesn't name. With no record, a pull request's shard counts
    DEFAULT (its smoke shard may run past `lim`, and a lost runner is still caught then), and any other run's `lim`
    (nothing there sizes a shard past it)."""
    m = SHARD_JOB.match(job.get("name", ""))
    if not m:
        return lim
    if own is None:
        return DEFAULT if run.get("event") == "pull_request" else lim
    return own.get(m.group("shard"), lim)


def ran(run):
    """True for a run that got past GitHub's queue: in progress, or ended with its jobs' own conclusion. A run that
    was replaced while pending, or skipped, ends cancelled or skipped without ever starting, so it shows nothing."""
    return run.get("status") == "in_progress" or run.get("conclusion") in STARTED


def asked(run):
    """When a run was last asked for: its `run_started_at`, which a rerun resets, or its `created_at`."""
    return run.get("run_started_at") or run["created_at"]


def ghosts(queued, now, job_count, newer):
    """[(ghost run, the later run that shows GitHub moved past it)], merge groups first (#971). A ghost is a run
    still `queued` GHOST_AFTER minutes after it was last asked for (`asked`: created, or rerun), whose latest attempt
    has no job at all, while a run of its workflow and branch created since has run (`ran`). A queued run that has a
    job is waiting for a runner, and one that is `pending` is held by its concurrency group: neither is a ghost.
    `job_count(run id)` reads how many jobs the run's latest attempt has; `newer(run)` lists recent runs of its
    workflow and branch. Neither is read for a run asked for under GHOST_AFTER ago."""
    found = []
    for run in sorted(queued, key=lambda r: (ORDER.get(r.get("event"), 2), r["id"])):
        if run.get("status") != "queued" or minutes(asked(run), now) < GHOST_AFTER:
            continue
        if job_count(run["id"]):
            continue
        since = datetime.datetime.fromisoformat(asked(run).replace("Z", "+00:00"))
        later = [r for r in newer(run) if r["id"] != run["id"] and ran(r)
                 and r.get("workflow_id") == run.get("workflow_id") and r.get("head_branch") == run.get("head_branch")
                 and datetime.datetime.fromisoformat(r["created_at"].replace("Z", "+00:00")) > since]
        if later:
            found.append((run, max(later, key=lambda r: r["id"])))
    return found

def recorded_limits(annotations):
    """The {shard: minutes} a run's `changes` job recorded (annotation LIMITS_TITLE), or None."""
    for a in annotations or []:
        if a.get("title") == LIMITS_TITLE:
            try:
                got = json.loads(a.get("message") or "")
            except ValueError:
                return None
            if isinstance(got, dict) and all(isinstance(v, int) for v in got.values()):
                return got
    return None


def queue_pr(run):
    """The pull request a merge-group run tests, from its branch gh-readonly-queue/main/pr-<n>-<sha>, or None."""
    m = re.search(r"/pr-(\d+)-[0-9a-f]+$", run.get("head_branch") or "")
    return int(m.group(1)) if m else None


class Api:
    def __init__(self, repo, token):
        self.repo, self.token = repo, token

    def call(self, path, method="GET", body=None):
        req = urllib.request.Request(f"https://api.github.com/repos/{self.repo}/{path}", method=method,
                                     data=json.dumps(body).encode() if body is not None else None, headers={
                                         "Authorization": f"Bearer {self.token}",
                                         "Accept": "application/vnd.github+json",
                                         "X-GitHub-Api-Version": "2022-11-28"})
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            if e.code in (403, 429):
                raise Stop(f"HTTP {e.code} on {method} {path}")
            if e.code == 409 and method == "POST" and "cancel" in path:
                return {}  # the run is already ending (another tick, or GitHub): nothing to do
            raise

    def runs(self):
        return self.call("actions/runs?status=in_progress&per_page=100").get("workflow_runs", [])

    def queued(self):
        return self.call("actions/runs?status=queued&per_page=100").get("workflow_runs", [])

    def job_count(self, run_id):
        return self.call(f"actions/runs/{run_id}/jobs?filter=latest&per_page=1").get("total_count", 0)

    def newer(self, run):
        branch = urllib.parse.quote(run.get("head_branch") or "", safe="")
        return self.call(f"actions/workflows/{run['workflow_id']}/runs?branch={branch}&per_page=50").get(
            "workflow_runs", [])

    def run(self, run_id):
        return self.call(f"actions/runs/{run_id}")

    def recorded(self, run, jobs):
        """The shard limits `changes` recorded for this run, or None when it has none or they can't be read."""
        changes = next((j for j in jobs if j.get("name") == CHANGES), None)
        if not changes:
            return None
        try:
            return recorded_limits(self.call(f"check-runs/{changes['id']}/annotations?per_page=100"))
        except (urllib.error.URLError, OSError, ValueError):
            return None

    def jobs(self, run_id):
        out, page = [], 1
        while True:
            body = self.call(f"actions/runs/{run_id}/jobs?filter=latest&per_page=100&page={page}")
            out += body.get("jobs", [])
            if len(out) >= body.get("total_count", 0) or not body.get("jobs"):
                return out
            page += 1


def shards_module():
    spec = importlib.util.spec_from_file_location("ci_shards", Path(__file__).resolve().parent / "ci-shards.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def derived_here():
    """The longest UI shard limit scripts/ci-shards.py derives from scripts/ci-shards/, or None if it can't."""
    try:
        return max(v[0] for v in shards_module().timeouts().values())
    except (OSError, ValueError, SystemExit) as err:
        print(f"::warning::Could not derive the UI shards' limits ({type(err).__name__}: {err}); App counts {DEFAULT} min")
        return None


def limits_here():
    derived = derived_here()
    return {f".github/workflows/{p.name}": limit(p.read_text(), derived) for p in sorted(WORKFLOWS.glob("*.y*ml"))}


def summary(line):
    print(line, flush=True)
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as f:
            f.write(line + "\n")


def check(api, act, now=None, wait=time.sleep):
    now = now or datetime.datetime.now(datetime.timezone.utc)
    found = stuck(api.runs(), limits_here(), api.jobs, now, api.recorded)
    lost = ghosts(api.queued(), now, api.job_count, api.newer)
    what = "cancel" if act else "would cancel (dry run)"
    if not found:
        summary("No run has a job past its timeout.")
    else:
        summary("| Run | Event | Job | In progress | Its limit + grace | Action |\n|---|---|---|---|---|---|")
    for run, job, m, lim in found:
        summary(f"| [{run['id']}]({run.get('html_url', '')}) {run.get('name', '')} | {run.get('event')} | "
                f"{job.get('name')} | {int(m)} min | {lim} + {GRACE} min | {what} |")
        if act:
            api.call(f"actions/runs/{run['id']}/cancel", "POST")
    if not lost:
        summary(f"No run is a ghost (queued with no job for {GHOST_AFTER} min while a later run of its workflow "
                "and branch ran).")
    else:
        summary("| Ghost run | Event | Branch | Queued since | Later run that ran | Action |\n|---|---|---|---|---|---|")
    for run, later in lost:
        summary(f"| [{run['id']}]({run.get('html_url', '')}) {run.get('name', '')} | {run.get('event')} | "
                f"{run.get('head_branch')} | {asked(run)}, no job, {int(minutes(asked(run), now))} "
                f"min | [{later['id']}]({later.get('html_url', '')}) | {what} |")
        if act:
            api.call(f"actions/runs/{run['id']}/cancel", "POST")
    if not act or not (found or lost):
        return found + lost
    wait(FORCE_AFTER)
    for run, *_ in lost:
        status = api.run(run["id"]).get("status")
        if status != "completed":
            api.call(f"actions/runs/{run['id']}/force-cancel", "POST")
            summary(f"Ghost run {run['id']} was still {status} {FORCE_AFTER} s after the cancel: force-cancelled.")
    for run, job, m, lim in found:
        if api.run(run["id"]).get("status") != "completed":
            api.call(f"actions/runs/{run['id']}/force-cancel", "POST")
            summary(f"Run {run['id']} was still running {FORCE_AFTER} s after the cancel: force-cancelled.")
        pr = queue_pr(run) if run.get("event") == "merge_group" else None
        if pr:
            api.call(f"issues/{pr}/comments", "POST", {"body": (
                f"The merge queue's run [{run['id']}]({run.get('html_url', '')}) had a job, \"{job.get('name')}\", "
                f"in progress for {int(m)} min, past its {lim}-min timeout: its runner was lost and "
                f"GitHub never ended it. The stuck-run watchdog cancelled the run (scripts/ci-stuck.py). "
                "Requeue this pull request to test it again.")})
    return found + lost

class Fake:
    def __init__(self, runs, jobs, notes=None):
        self.runs_, self.jobs_, self.notes, self.read = runs, jobs, notes or {}, []

    def jobs(self, run_id):
        self.read.append(run_id)
        return self.jobs_.get(run_id, [])

    def recorded(self, run, jobs):
        got = self.notes.get(run["id"])
        return got if not isinstance(got, Exception) else None


def selftest():
    now = datetime.datetime(2026, 11, 18, 12, 0, tzinfo=datetime.timezone.utc)
    ago = lambda m: (now - datetime.timedelta(minutes=m)).isoformat().replace("+00:00", "Z")
    RU, APP = ".github/workflows/real-unfold.yml", ".github/workflows/app.yml"
    limits = {RU: 75, APP: 118}

    def run(i, path=RU, event="merge_group", age=90, status="in_progress"):
        return {"id": i, "path": path, "event": event, "status": status, "run_started_at": ago(age),
                "head_branch": "gh-readonly-queue/main/pr-469-" + "a" * 40}

    def job(age, status="in_progress", name="Unfold with a book open"):
        return {"name": name, "status": status, "started_at": ago(age)}

    cases = [
        ("run 44213268613: a job 78 min into a 75-min limit is within the grace", [run(1)], {1: [job(78)]}, []),
        ("past the limit plus the grace, it is stuck", [run(2)], {2: [job(81)]}, [2]),
        ("a finished job is never stuck, however long ago it began", [run(3)], {3: [job(200, "completed")]}, []),
        ("a queued job (waiting in a lane) is never stuck", [run(4)], {4: [job(200, "queued")]}, []),
        ("an App shard at 100 min is within its workflow's 118", [run(5, APP, age=130)], {5: [job(100)]}, []),
        ("a run younger than its limit + grace: its jobs aren't read", [run(6, age=60)], {6: [job(81)]}, []),
        ("a completed run is left alone", [run(7, status="completed")], {7: [job(81)]}, []),
        ("an unknown workflow gets GitHub's 360-min default", [run(8, ".github/workflows/x.yml", age=400)],
         {8: [job(300)]}, []),
        ("merge groups first, then pull requests, then the rest",
         [run(9, event="push"), run(10, event="pull_request"), run(11)],
         {9: [job(90)], 10: [job(90)], 11: [job(90)]}, [11, 10, 9]),
    ]
    for name, runs, jobs, want in cases:
        api = Fake(runs, jobs)
        got = [r["id"] for r, *_ in stuck(runs, limits, api.jobs, now)]
        assert got == want, f"{name}: got {got}, want {want}"
        if "aren't read" in name:
            assert api.read == [], f"{name}: read jobs of {api.read}"
    # App's shards each run to the limit `changes` recorded for that run ("Shard limits"). A pull request that edits
    # UI test classes runs them in its smoke shard, whose limit then counts them: past App's longest usual limit.
    smoke, other = "iPad reviewer shard (ipad-reviewer-smoke) / Tests", "iPad place shard (ipad-place-late) / Tests"
    recorded = {"ipad-reviewer-smoke": 271, "ipad-place-late": 77}
    for name, event, jobs, notes, want in (
            ("a big UI-class edit: its smoke shard at 140 min is within the 271 its run recorded", "pull_request",
             [job(140, name=smoke)], recorded, []),
            ("past its own recorded limit plus the grace, that smoke shard is stuck", "pull_request",
             [job(277, name=smoke)], recorded, [(21, 271)]),
            ("another shard of that run runs to its own 77, not the smoke shard's or the workflow's (#1076)",
             "pull_request", [job(140, name=smoke), job(125, name=other)], recorded, [(21, 77)]),
            ("#1076: a 77-min shard whose runner was lost is stuck at 83 min, not App's 118 + 5", "push",
             [job(83, name=other)], recorded, [(21, 77)]),
            ("#1076: that shard at 81 min is within its 77 + 5", "push", [job(81, name=other)], recorded, []),
            ("run 47587909332: a 254-min shard 123 min in is within its own limit, past App's 118", "push",
             [job(123, name="iPad taps shard (ipad-taps-rest) / Tests")], {"ipad-taps-rest": 254}, []),
            ("#1076: a retry of a shard runs to that shard's limit", "push",
             [job(83, name="Retry (ipad-place-late) / Tests")], recorded, [(21, 77)]),
            ("#1076: a job that's no shard keeps App's limit, however short its own", "push",
             [job(100, name="Build for testing")], recorded, []),
            ("a shard the record doesn't name, or a job that's no shard, keeps the workflow's limit", "pull_request",
             [job(125, name="Build for testing")], recorded, [(21, 118)]),
            ("a pull request's run whose record can't be read: a shard counts GitHub's 360, never a guess shorter",
             "pull_request", [job(140, name=smoke)], OSError("annotations unreadable"), []),
            ("in the merge queue nothing edits a smoke shard's limit: unread, the workflow's limit holds", "merge_group",
             [job(140, name=smoke)], OSError("annotations unreadable"), [(21, 118)])):
        runs = [run(21, APP, event=event, age=300)]
        api = Fake(runs, {21: jobs}, {21: notes})
        got = [(r["id"], lim) for r, _j, _m, lim in stuck(runs, limits, api.jobs, now, api.recorded)]
        assert got == want, f"{name}: got {got}, want {want}"
    for name, age, jobs, read, noted in (
            ("an App run younger than SHARD_FLOOR + GRACE: its jobs aren't read", SHARD_FLOOR + GRACE - 1,
             [job(SHARD_FLOOR + GRACE - 1, name=other)], [], False),
            ("past it with no shard that far in: its jobs are read, its record isn't", 60,
             [job(30, name=other), job(60, name="Build for testing")], [23], False),
            ("a shard past SHARD_FLOOR + GRACE: its record is read", 60, [job(SHARD_FLOOR + GRACE, name=other)],
             [23], True)):
        runs = [run(23, APP, event="push", age=age)]
        api = Fake(runs, {23: jobs}, {23: recorded})
        asked_for = []
        stuck(runs, limits, api.jobs, now, lambda r, j: asked_for.append(r["id"]) or api.recorded(r, j))
        assert api.read == read and bool(asked_for) == noted, f"{name}: read {api.read}, record read {asked_for}"
    assert recorded_limits([{"title": LIMITS_TITLE, "message": '{"a":271}'}]) == {"a": 271}
    assert recorded_limits([{"title": "Lanes picked", "message": '{"a":3}'}]) is None
    assert recorded_limits([{"title": LIMITS_TITLE, "message": "not json"}]) is None
    assert queue_pr(run(1)) == 469 and queue_pr({"head_branch": "fix/x"}) is None
    wf = "on: push\njobs:\n  a:\n    runs-on: x\n    timeout-minutes: 75 # c\n    steps:\n      - run: y\n        timeout-minutes: 23\n"
    assert limit(wf) == 75, "the largest literal timeout"
    assert limit(wf + "  b:\n    runs-on: x\n    steps: []\n") == DEFAULT, "a job without one gets 360"
    assert limit(wf + "  c:\n    uses: ./w.yml\n    strategy:\n      matrix:\n        include:\n"
                      "          - timeout: 118 # 30 + 2 x 35.2\n") == 118, "a reusable caller's matrix timeout"
    assert limit(wf + "  d:\n    runs-on: x\n    timeout-minutes: ${{ inputs.t }}\n") == DEFAULT, "an expression"
    pick = "  e:\n    runs-on: x\n    timeout-minutes: ${{ needs.changes.outputs.native == 'false' && 12 || %s }}\n"
    assert limit(wf + pick % 35) == 75, "#580's build job: a choice between literals is its larger literal"
    assert limit(wf + pick % 90) == 90, "a choice's larger literal can be the workflow's limit"
    assert limit(wf + pick % "inputs.t") == DEFAULT, "a choice with a branch that isn't a literal"
    assert limit(wf + "  f:\n    runs-on: x\n    timeout-minutes: ${{ (a || b) && 12 || 35 }}\n") == DEFAULT, \
        "an expression it can't split safely"
    caller = ("  g:\n    uses: ./.github/workflows/ui-tests.yml\n    with:\n"
              "      timeout: ${{ " + DERIVED + " }}\n")
    assert limit(wf + caller, 112) == 112, "a shard job's limit is the longest one the store gives"
    assert limit(wf + caller, 40) == 75, "a longer literal still counts"
    assert limit(wf + caller) == DEFAULT, "derived limits it can't read: the default, never a shorter guess"
    here = limits_here()
    # The same, end to end on this repository: a pull request editing the UI test classes that take longest on the
    # iPad gets a smoke limit past App's usual longest from scripts/ci-shards.py, and the watchdog leaves it running.
    shards = shards_module()
    assert shards.LIMITS_TITLE == LIMITS_TITLE and shards.DERIVED == DERIVED, "ci-shards.py records what this reads"
    ipad = "iPad Pro 13-inch"
    times = shards.read_store()[0]
    tests = shards.read_tests(shards.SOURCES)
    heavy = sorted(tests, key=lambda c: -sum(times.get(f"{ipad}|{c}/{m}", 0) for m in tests[c]))
    edited, got = [], {}
    for c in heavy:
        edited.append(c)
        got = {s: v[0] for s, v in shards.timeouts(edited={ipad: edited}).items()}
        if got["ipad-reviewer-smoke"] > here[APP] + GRACE + 10:
            break
    floor = {s: v[0] for s, v in shards.timeouts().items()}
    assert min(floor.values()) >= SHARD_FLOOR, f"a shard's limit under SHARD_FLOOR ({SHARD_FLOOR}): {floor}"
    big = got["ipad-reviewer-smoke"]
    assert big > here[APP] + GRACE + 10, f"editing {edited} sizes the smoke shard at {big}, not past {here[APP]}"
    runs = [run(22, APP, event="pull_request", age=big)]
    api = Fake(runs, {22: [job(here[APP] + GRACE + 5, name=smoke)]}, {22: got})
    assert stuck(runs, here, api.jobs, now, api.recorded) == [], f"a {big}-min smoke shard at {here[APP] + GRACE + 5} min"
    api = Fake(runs, {22: [job(big + GRACE, name=smoke)]}, {22: got})
    assert [lim for *_, lim in stuck(runs, here, api.jobs, now, api.recorded)] == [big], "past its own limit, it is"
    # Read, not pinned: a pinned 75 failed every watchdog run once #463 set 77, and a floor of 118 for App failed
    # them again when a shard's limit fell to 107. Each must be a literal the parser found (30 or more), below the
    # 360-minute default it falls back to.
    # Real unfold's places are App's jobs (`unfold`, 77 min each), so App's limit covers them.
    assert 30 <= here[APP] < DEFAULT and here[APP] >= 77, f"this repository's limits: {here}"
    assert RU not in here, f"real-unfold.yml is folded into App: {here}"
    # A ghost (#971): App run 46915450757, a push to main created at 15:30:36Z, ran its first attempt (206 jobs, failed
    # at 17:02). A rerun asked for at 17:07:08Z never got its attempt: the run sat queued with no job in its latest
    # attempt for about 20 h while later runs of App on main ran. Nothing above saw it: it has no job in progress.
    t = lambda s: datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    later = t("2026-12-03T13:30:00Z")
    APP_ID, OTHER_ID = 403147850, 1

    def queued(i, created="2026-12-02T15:30:36Z", asked="2026-12-02T17:07:08Z", branch="main", wf=APP_ID,
               event="push", status="queued"):
        return {"id": i, "status": status, "conclusion": None, "event": event, "head_branch": branch,
                "workflow_id": wf, "path": APP, "created_at": created, "run_started_at": asked, "updated_at": asked,
                "name": "App"}

    def other(i, status="completed", conclusion="success", branch="main", wf=APP_ID, created="2026-12-03T12:50:08Z"):
        return {"id": i, "status": status, "conclusion": conclusion, "head_branch": branch, "workflow_id": wf,
                "created_at": created}

    ghost = queued(46915450757)
    ran = [other(47109518841, conclusion="failure"), other(47069939603), other(47117135267, conclusion="cancelled")]
    ghost_cases = [
        ("run 46915450757: queued with 0 jobs for 22 h while later App runs on main ran", [ghost], {}, ran,
         [(46915450757, 47109518841)]),
        ("a queued run with a job is waiting for a runner, not a ghost", [ghost], {46915450757: 1}, ran, []),
        ("59 min after it was created, it may still get its jobs",
         [queued(2, created="2026-12-03T12:31:00Z", asked="2026-12-03T12:31:00Z")], {}, [other(3)], []),
        # Its first attempt ran 206 jobs and failed at 17:02; a rerun asked for at 17:07:08Z (its `run_started_at`)
        # never got its attempt. Its latest attempt's jobs are what count, and its age runs from that ask.
        ("59 min after a rerun of a day-old run was asked for, the rerun may still get its jobs",
         [queued(6, asked="2026-12-03T12:31:00Z")], {}, ran, []),
        ("a later run created before the rerun was asked for shows nothing about it", [ghost], {},
         [other(46920000000, created="2026-12-02T16:00:00Z")], []),
        ("with no later run of its workflow and branch, nothing shows GitHub moved past it", [ghost], {}, [], []),
        ("later runs replaced while pending never started: they show nothing", [ghost], {},
         [other(47117135267, conclusion="cancelled"), other(47117135268, conclusion="skipped")], []),
        ("a later run that is in progress has started", [ghost], {}, [other(47122028682, "in_progress", None)],
         [(46915450757, 47122028682)]),
        ("an earlier run that ran shows nothing about a later ghost", [ghost], {},
         [other(46900000000, created="2026-12-02T15:00:00Z")], []),
        ("a later run of another branch or workflow shows nothing", [ghost], {},
         [other(47109518841, branch="fix/x"), other(47109518842, wf=OTHER_ID)], []),
        ("a run that is pending (held by its concurrency group) isn't queued", [queued(4, status="pending")], {},
         [other(5)], []),
    ]
    for name, runs, counts, newer_runs, want in ghost_cases:
        read = []
        def count(i, counts=counts):
            read.append(i)
            return counts.get(i, 0)
        got = [(r["id"], n["id"]) for r, n in ghosts(runs, later, count, lambda run, n=newer_runs: n)]
        assert got == want, f"{name}: got {got}, want {want}"
        if name.startswith(("59 min", "a run that is pending")):
            assert read == [], f"{name}: read jobs of {read}"

    class Live:
        """check() end to end: the ghost is cancelled, still queued 2 min later, so force-cancelled."""
        def __init__(self):
            self.posts, self.lines = [], []
        def runs(self): return []
        def queued(self): return [ghost]
        def job_count(self, i): return 0
        def newer(self, run): return ran
        def jobs(self, i): return []
        def recorded(self, run, jobs): return None
        def run(self, i): return {"status": "queued"}
        def call(self, path, method="GET", body=None):
            self.posts.append(path)
            return {}
    step_summary = os.environ.pop("GITHUB_STEP_SUMMARY", None)  # the selftest's rows stay out of a real summary
    live, waited, out = Live(), [], io.StringIO()
    with contextlib.redirect_stdout(out):
        check(live, True, later, waited.append)
    assert live.posts == ["actions/runs/46915450757/cancel", "actions/runs/46915450757/force-cancel"], live.posts
    assert waited == [FORCE_AFTER], f"waits {waited}"
    assert "| [46915450757]() App | push | main | 2026-12-02T17:07:08Z, no job, 1222 min | [47109518841]() | cancel |" \
        in out.getvalue() and "force-cancelled" in out.getvalue(), out.getvalue()
    live, out = Live(), io.StringIO()
    with contextlib.redirect_stdout(out):
        check(live, False, later, waited.append)
    assert live.posts == [] and "would cancel (dry run)" in out.getvalue(), f"a dry run cancels nothing: {live.posts}"
    if step_summary is not None:
        os.environ["GITHUB_STEP_SUMMARY"] = step_summary
    print(f"ci-stuck selftest: {len(cases) + len(ghost_cases) + 31} cases pass")


def main(argv):
    if "--selftest" in argv:
        selftest()
        return 0
    if not argv or argv[0] != "check":
        print(__doc__, file=sys.stderr)
        return 2
    repo, token = os.environ.get("GITHUB_REPOSITORY", ""), os.environ.get("GITHUB_TOKEN", "")
    if not (repo and token):
        print("ci-stuck: needs GITHUB_REPOSITORY and GITHUB_TOKEN", file=sys.stderr)
        return 2
    try:
        check(Api(repo, token), "--act" in argv)
    except Stop as e:
        summary(f"::warning title=Stuck-run watchdog stopped::{e}; it acts no further this tick.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

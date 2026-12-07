#!/usr/bin/env python3
"""CI only: wait for this run's `Build for testing` to upload this commit's build (.github/actions/await-build).

    python3 -I scripts/ci-await-build.py <artifact name>    # GH_TOKEN, GITHUB_REPOSITORY, GITHUB_RUN_ID set
    python3 -I scripts/ci-await-build.py --selftest

A simulator job boots alongside the build instead of after it (gatefold#39), so it waits here. It passes once the build
has passed and its artifact is listed. It fails when the build ends red or cancelled, or passes with another Xcode's
name: never a skip, which would count as a pass.

It also fails once the build has run past its own limits. The runner enforces a step's `timeout-minutes`, and GitHub
enforces the job's only with a delay. In #1114's run 47726318492, the build's runner stopped answering 1 min into the
build step. The step's 25-min limit never fired, and GitHub cancelled the job 40 min in, under a 35-min cap. Every test
job waited on it until its own 36-min wait limit, about 6 Macs for 36 min each. Past the build step's limit or the
job's cap, plus GRACE for the API to catch up, the build is not coming, so the wait ends then. Both limits are read
from app.yml's `build` job (`caps`), so they never drift from what the build itself is given.
"""
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone

BUILD_JOB = "Build for testing"
BUILD_STEP = "Build the app and its tests for the simulator, once"
# Past a limit, this long for the jobs API to show the job ended, if it did: its listing lags a few seconds.
GRACE = 60
# One API call each 15 s while the build runs (about 27 jobs poll at once), the artifact list only once it ends.
POLL = 15


def caps(text):
    """(job cap, build step's limit), in seconds, from a workflow's `build` job (`app.yml`). The job's cap is the larger
    of an expression's two values (`native == 'false' && 12 || 35`). None for a limit the job doesn't set."""
    start = re.search(r"^  build:\n", text, re.M)
    if not start:
        return None, None
    rest = text[start.end():]
    end = re.search(r"^  [\w-]+:\n", rest, re.M)
    job = rest[:end.start()] if end else rest
    head = job.split("\n    steps:\n", 1)[0]
    cap = re.search(r"^    timeout-minutes: (.*)$", head, re.M)
    job_cap = max(int(n) for n in re.findall(r"\d+", cap.group(1))) * 60 if cap else None
    step_cap = None
    for step in re.split(r"\n      - ", job)[1:]:
        if re.match(r"name: " + re.escape(BUILD_STEP) + r"\s*$", step.split("\n", 1)[0]):
            m = re.search(r"^        timeout-minutes: (\d+)\s*$", step, re.M)
            step_cap = int(m.group(1)) * 60 if m else None
    return job_cap, step_cap


def seconds(stamp):
    return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()


def verdict(job, now, job_cap, step_cap):
    """`job`: the build's job from the jobs API, or None when it isn't listed yet. Returns ("passed" | "failed" | "wait",
    why)."""
    if not job:
        return "wait", "not listed yet"
    if job.get("status") == "completed":
        if job.get("conclusion") == "success":
            return "passed", "passed"
        return "failed", f"{BUILD_JOB} ended {job.get('conclusion')}, so there is nothing to test"
    if job.get("status") != "in_progress" or not job.get("started_at"):
        return "wait", job.get("status") or "unknown"
    step = next((s for s in job.get("steps") or [] if s.get("name") == BUILD_STEP), None)
    if step_cap and step and step.get("status") == "in_progress" and step.get("started_at"):
        ran = now - seconds(step["started_at"])
        if ran > step_cap + GRACE:
            return "failed", (f"{BUILD_JOB}'s step \"{BUILD_STEP}\" has run {ran:.0f} s, past its {step_cap // 60}-min "
                              "limit, which its runner enforces: the runner has stopped answering, so there is nothing "
                              "to test")
    ran = now - seconds(job["started_at"])
    if job_cap and ran > job_cap + GRACE:
        return "failed", (f"{BUILD_JOB} has run {ran:.0f} s, past its {job_cap // 60}-min cap: its runner has stopped "
                          "answering, so there is nothing to test")
    return "wait", f"in_progress for {ran:.0f} s"


def gh(path, jq):
    got = subprocess.run(["gh", "api", path, "--jq", jq], capture_output=True, text=True)
    return got.stdout if got.returncode == 0 else None


def build_job(api):
    """The build's latest job. filter=latest: on "Re-run failed jobs" the build keeps its earlier, passing attempt.
    App's run has about 130 jobs, and on a rerun the build is listed on the second page of 100 (run 44429770198,
    attempt 2: three shards read "null null" for 36 min and timed out), so later pages are read when the first lacks it."""
    for page in (1, 2, 3):
        out = gh(f"{api}/jobs?filter=latest&per_page=100&page={page}",
                 f'[.jobs[] | select(.name == "{BUILD_JOB}")][0] | {{status, conclusion, started_at, steps}}')
        if out is None:
            return None
        job = json.loads(out)
        if job.get("status"):
            return job
    return None


def main(want):
    api = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    job_cap, step_cap = caps(open(os.environ.get("AWAIT_BUILD_CAPS_FROM", ".github/workflows/app.yml")).read())
    print(f"{time.strftime('%H:%M:%S', time.gmtime())} waiting for {BUILD_JOB} ({want}); it is given "
          f"{job_cap and job_cap // 60} min, its build step {step_cap and step_cap // 60}", flush=True)
    started = time.time()
    while True:
        state, why = verdict(build_job(api), time.time(), job_cap, step_cap)
        if state == "passed":
            break
        if state == "failed":
            print(f"::error::{why}", flush=True)
            return 1
        # A line a minute: every job GitHub cancelled from outside had sat 10 to 15 min in a silent loop (gatefold#404).
        waited = int(time.time() - started)
        if waited >= 60 and waited % 60 < POLL:
            print(f"{time.strftime('%H:%M:%S', time.gmtime())} {BUILD_JOB} is {why} after {waited} s", flush=True)
        time.sleep(POLL)
    # An artifact is listed a moment after its upload ends; if it is still missing a minute on, it is another Xcode's.
    for _ in range(7):
        n = gh(f"{api}/artifacts?name={want}", ".total_count")
        if n and n.strip().isdigit() and int(n) >= 1:
            print(f"{time.strftime('%H:%M:%S', time.gmtime())} {want} is up after {int(time.time() - started)} s")
            return 0
        time.sleep(10)
    print(f"::error::{BUILD_JOB} passed but uploaded no {want}: it used another Xcode than this job")
    return 1


def selftest():
    bad = []

    def check(ok, what):
        if not ok:
            bad.append(what)

    here = os.path.dirname(os.path.abspath(__file__))
    app = open(os.path.join(here, "..", ".github", "workflows", "app.yml")).read()
    job_cap, step_cap = caps(app)
    check(job_cap and step_cap and step_cap < job_cap, f"app.yml's build gives its job {job_cap} s and its step {step_cap} s")
    check(caps("jobs:\n  build:\n    timeout-minutes: ${{ a == 'false' && 12 || 35 }}\n    steps:\n"
               f"      - name: {BUILD_STEP}\n        timeout-minutes: 25\n        run: x\n  other:\n"
               "    timeout-minutes: 99\n") == (35 * 60, 25 * 60), "the larger of an expression's caps, and the step's")
    check(caps("jobs:\n  core:\n    timeout-minutes: 5\n") == (None, None), "no build job: no limits")

    # Run 47726318492's build (job 146325537887): started 01:02:51, its build step at 01:03:13, and never another word
    # until GitHub cancelled it at 01:42:51. Under a 15-min step limit and a 17-min cap, the wait ends at the step's.
    stuck = {"status": "in_progress", "conclusion": None, "started_at": "2026-12-07T01:02:51Z",
             "steps": [{"name": BUILD_STEP, "status": "in_progress", "started_at": "2026-12-07T01:03:13Z"}]}
    at = seconds("2026-12-07T01:03:13Z")
    check(verdict(stuck, at + 15 * 60 + GRACE, 17 * 60, 15 * 60)[0] == "wait", "within its step's limit and the grace: waits")
    state, why = verdict(stuck, at + 15 * 60 + GRACE + 1, 17 * 60, 15 * 60)
    check(state == "failed" and "stopped answering" in why and "15-min" in why, f"past its step's limit: {state} ({why})")
    # A step not yet begun (checkout, the Metal toolchain): the job's cap bounds it.
    early = {**stuck, "steps": [{"name": BUILD_STEP, "status": "queued", "started_at": None}]}
    job_start = seconds("2026-12-07T01:02:51Z")
    check(verdict(early, job_start + 17 * 60 + GRACE, 17 * 60, 15 * 60)[0] == "wait", "within its cap: waits")
    state, why = verdict(early, job_start + 17 * 60 + GRACE + 1, 17 * 60, 15 * 60)
    check(state == "failed" and "17-min cap" in why, f"past its cap: {state} ({why})")
    # Over before either limit: as the build ended.
    check(verdict({**stuck, "status": "completed", "conclusion": "success"}, at + 99 * 60, 17 * 60, 15 * 60)[0] == "passed",
          "a passed build passes")
    state, why = verdict({**stuck, "status": "completed", "conclusion": "cancelled"}, at, 17 * 60, 15 * 60)
    check(state == "failed" and "ended cancelled" in why, f"a cancelled build fails it: {why}")
    # Not started, or not listed yet: no limit runs, it waits as before.
    check(verdict({"status": "queued", "started_at": None}, at + 99 * 60, 17 * 60, 15 * 60)[0] == "wait", "queued: waits")
    check(verdict(None, at, 17 * 60, 15 * 60)[0] == "wait", "not listed: waits")
    # No limits read: waits on the build alone, as before.
    check(verdict(stuck, at + 99 * 60, None, None)[0] == "wait", "no limits: waits")
    print("ci-await-build: selftest " + ("passed" if not bad else "FAILED: " + "; ".join(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    elif len(sys.argv) == 2:
        sys.exit(main(sys.argv[1]))
    else:
        sys.exit(__doc__)

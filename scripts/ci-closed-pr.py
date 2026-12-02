#!/usr/bin/env python3
"""CI only: cancel a closed pull request's runs still waiting or running (.github/workflows/pr-closed.yml).

    python3 -I scripts/ci-closed-pr.py cancel     # GH_TOKEN, GH_REPO, PR, HEAD_SHA, BRANCH, RUN_ID set
    python3 -I scripts/ci-closed-pr.py --selftest

A pull request closed or merged leaves its runs going: on 2026-12-02 #840, closed at 11:16, still had a shard retry
(run 46802702312) waiting in one of the 16 pull-request lanes 63 min later, ahead of open pull requests' shards. A newer
push already cancels an older run of the same pull request (App's run-level concurrency); a close cancels nothing. On
`closed`, this cancels every pull_request run of that pull request that hasn't finished: a run whose head is the pull
request's last head, or that names the pull request. A run of another pull request from the same branch, a push, merge
queue or dispatch run, and this run itself are left alone.
"""
import json
import os
import subprocess
import sys

UNFINISHED = ("queued", "in_progress", "waiting", "pending", "requested")


def to_cancel(runs, pr, head_sha, own_run):
    """The runs to cancel, from the branch's pull_request runs: unfinished, this pull request's, not this run."""
    out = []
    for run in runs:
        mine = run.get("head_sha") == head_sha or any(p.get("number") == pr for p in run.get("pull_requests") or [])
        others = [p.get("number") for p in run.get("pull_requests") or [] if p.get("number") != pr]
        if (run.get("event") == "pull_request" and run.get("status") in UNFINISHED and str(run.get("id")) != str(own_run)
                and mine and not (others and run.get("head_sha") != head_sha)):
            out.append(run)
    return out


def gh_runs(repo, branch):
    """The branch's unfinished pull_request runs, every workflow."""
    runs, seen = [], set()
    for status in UNFINISHED:
        got = subprocess.run(["gh", "api", "--paginate",
                              f"repos/{repo}/actions/runs?event=pull_request&branch={branch}&status={status}&per_page=100",
                              "--jq", ".workflow_runs[]|tojson"], capture_output=True, text=True, check=True).stdout
        for line in got.splitlines():
            run = json.loads(line)
            if run["id"] not in seen:
                seen.add(run["id"])
                runs.append(run)
    return runs


def cancel(env, runs_of=gh_runs, post=None, out=print):
    repo, pr = env["GH_REPO"], int(env["PR"])
    post = post or (lambda run: subprocess.run(["gh", "api", "-X", "POST", f"repos/{repo}/actions/runs/{run['id']}/cancel"],
                                               capture_output=True, text=True).returncode == 0)
    runs = to_cancel(runs_of(repo, env["BRANCH"]), pr, env["HEAD_SHA"], env.get("RUN_ID", ""))
    if not runs:
        out(f"#{pr} closed with no run of its own waiting or running.")
        return 0
    failed = 0
    for run in runs:
        ok = post(run)
        failed += not ok
        out(f"{'Cancelled' if ok else '::warning::Could not cancel'} {run.get('name')} run {run['id']} "
            f"({run.get('status')}, head {run.get('head_sha', '')[:8]}): #{pr} is closed.")
    out(f"#{pr} closed: {len(runs) - failed} of its runs cancelled.")
    return 0


def selftest():
    failed = 0

    def check(ok, what):
        nonlocal failed
        print(("ok   " if ok else "FAIL ") + what)
        failed += not ok

    run = lambda i, **kw: {"id": i, "name": "App", "event": "pull_request", "status": "queued", "head_sha": "aaa",
                           "pull_requests": [{"number": 840}], **kw}
    runs = [run(1), run(2, status="in_progress"), run(3, status="completed"), run(4, event="push"),
            run(5, head_sha="old", pull_requests=[{"number": 840}]), run(6, head_sha="bbb", pull_requests=[{"number": 901}]),
            run(7, pull_requests=[]), run(8, status="pending", name="Actions"), run(9)]
    got = [r["id"] for r in to_cancel(runs, 840, "aaa", 9)]
    check(got == [1, 2, 5, 7, 8], f"its unfinished pull_request runs, every workflow, an older head too, not itself: {got}")
    check(6 not in got, "another pull request's run from the same branch is left alone")
    check(4 not in got and 3 not in got, "a push run and a finished run are left alone")

    lines, posted = [], []
    env = {"GH_REPO": "o/r", "PR": "840", "HEAD_SHA": "aaa", "BRANCH": "b", "RUN_ID": "9"}
    code = cancel(env, lambda *_: runs, lambda r: posted.append(r["id"]) or r["id"] != 2, lines.append)
    check(code == 0 and posted == [1, 2, 5, 7, 8], f"each is cancelled: {posted}")
    check(any("Could not cancel App run 2" in l and l.startswith("::warning::") for l in lines),
          "one it can't cancel is a warning, not a failure")
    check(lines[-1] == "#840 closed: 4 of its runs cancelled.", f"and it says how many: {lines[-1]}")
    lines = []
    cancel(env, lambda *_: [run(3, status="completed")], lambda r: True, lines.append)
    check(lines == ["#840 closed with no run of its own waiting or running."], f"nothing left to cancel says so: {lines}")

    wf = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".github", "workflows", "pr-closed.yml"),
              encoding="utf-8").read()
    check("types: [closed]" in wf and "schedule" not in wf, "it runs on a pull request's close, not on a schedule")
    check("python3 -I scripts/ci-closed-pr.py cancel" in wf and "actions: write" in wf, "the workflow runs this with the right to cancel")
    print(f"{failed} failed")
    return 1 if failed else 0


def main(argv):
    if argv[1:] == ["--selftest"]:
        return selftest()
    if argv[1:] == ["cancel"]:
        return cancel(os.environ)
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))

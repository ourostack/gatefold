#!/usr/bin/env python3
"""CI only: cancel a rerun of a pull request's App run that tests a commit a newer push replaced
(.github/workflows/stale-rerun.yml, on App's `workflow_run` `requested`).

    python3 -I scripts/ci-stale-rerun.py stop        # GH_TOKEN, GH_REPO, RUN_ID set
    python3 -I scripts/ci-stale-rerun.py workflows   # stale-rerun.yml listens for App's reruns and runs `stop`
    python3 -I scripts/ci-stale-rerun.py --selftest

On 2026-12-02 at 23:32:55Z an agent ran `gh run rerun 46903976244 --failed`: #928's run for ad25e21b, which 6c13adb8
had replaced. It cancelled #928's current run 46995324466 (gatefold#951 stops that: a rerun no longer cancels in
progress) and put an old commit's shards on Macs. Nothing inside the run can stop such a rerun before its Mac jobs
start: a `--failed` rerun copies every job upstream of the ones it runs again (scripts/ci-retry.py; #951's live check,
run 47009105860). So this runs outside it, when GitHub reports the rerun requested, and cancels it when:

- it's a pull request's run, on its second attempt or later, and
- no open pull request of its branch has the run's commit as its head: a newer push replaced it, or the pull request
  is closed.

A rerun waiting behind the pull request's current run (the run-level group) is cancelled before it starts, so no Mac
starts. One that starts at once may put its Mac jobs on runners before this cancels it, some seconds in.

It never cancels a first attempt, a rerun of the commit that is the pull request's head, a run that has ended, or a
run whose pull request it can't find or read: then it says why it left the run alone.
"""
import json
import os
import re
import subprocess
import sys

WORKFLOWS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), ".github", "workflows")
STOP = "python3 -I scripts/ci-stale-rerun.py stop"
JOB_IF = "github.event.workflow_run.event == 'pull_request' && github.event.workflow_run.run_attempt > 1"


def decide(run, prs):
    """`run`: the App run as the API gives it; `prs`: its branch's pull requests as the API gives them, or [] when
    none was found. Returns (cancel?, line)."""
    sha, attempt = run.get("head_sha") or "", int(run.get("run_attempt") or 1)
    if run.get("event") != "pull_request":
        return False, f"Left alone: run {run.get('id')} is a {run.get('event')} run, not a pull request's."
    if attempt < 2:
        return False, f"Left alone: run {run.get('id')} is a first attempt; a newer push cancels those itself."
    if run.get("status") == "completed":
        return False, f"Left alone: run {run.get('id')}'s attempt {attempt} has already ended."
    if not prs:
        return False, (f"Left alone: no pull request found for run {run.get('id')}'s branch "
                       f"{run.get('head_branch')}, so it can't tell whether {sha[:8]} is still the head.")
    open_prs = [p for p in prs if p.get("state") == "open"]
    for p in open_prs:
        if ((p.get("head") or {}).get("sha") or "").lower() == sha.lower():
            return False, f"Left alone: run {run.get('id')}'s attempt {attempt} tests #{p.get('number')}'s head, {sha[:8]}."
    if open_prs:
        p = open_prs[0]
        return True, (f"Cancelled run {run.get('id')}'s attempt {attempt}: it tests {sha[:8]}, but pull request "
                      f"#{p.get('number')}'s head is now {(p.get('head') or {}).get('sha', '')[:8]}. A newer push "
                      "replaced that commit, so a rerun of it tests nothing that can merge.")
    numbers = ", ".join(f"#{p.get('number')}" for p in prs)
    return True, (f"Cancelled run {run.get('id')}'s attempt {attempt}: it tests {sha[:8]}, and pull request {numbers} "
                  "is closed, so a rerun of it tests nothing that can merge.")


def gh(*args):
    got = subprocess.run(["gh", "api", *args], capture_output=True, text=True, timeout=60)
    if got.returncode:
        text = (got.stderr or got.stdout).strip()
        raise RuntimeError(text.splitlines()[-1] if text else f"gh exited {got.returncode}")
    return got.stdout


def api(path):
    return json.loads(gh(path))


def pulls_of(repo, run, get=api):
    """The run's pull requests: those GitHub lists on it, else every pull request from its branch."""
    numbers = [p["number"] for p in run.get("pull_requests") or [] if p.get("number")]
    if numbers:
        return [get(f"repos/{repo}/pulls/{n}") for n in numbers]
    owner = ((run.get("head_repository") or {}).get("owner") or {}).get("login") or repo.split("/")[0]
    return get(f"repos/{repo}/pulls?head={owner}:{run.get('head_branch')}&state=all&per_page=10")


def stop(env, get=api, cancel=None, out=print):
    repo, run_id = env["GH_REPO"], env["RUN_ID"]
    cancel = cancel or (lambda: gh("-X", "POST", f"repos/{repo}/actions/runs/{run_id}/cancel"))
    try:
        run = get(f"repos/{repo}/actions/runs/{run_id}")
        prs = pulls_of(repo, run, get) if run.get("event") == "pull_request" and int(run.get("run_attempt") or 1) > 1 else []
    except Exception as e:  # noqa: BLE001 - what it can't read, it leaves alone
        out(f"::warning title=Rerun left alone::Couldn't read run {run_id} or its pull request ({e}), so it's left alone.")
        return 0
    yes, line = decide(run, prs)
    if not yes:
        out(line)
        return 0
    try:
        cancel()
    except Exception as e:  # noqa: BLE001
        out(f"::error title=Couldn't cancel a stale rerun::{line.replace('Cancelled', 'Tried to cancel', 1)} The cancel "
            f"failed: {e}")
        return 1
    out(f"::notice title=Cancelled a rerun of a replaced commit::{line}")
    return 0


def job_if(block):
    m = re.search(r"^    if: *(>-\n((?:      .*\n?)+)|.*)", block, re.M)
    if not m:
        return ""
    raw = " ".join(line.strip() for line in m.group(2).splitlines()) if m.group(2) else m.group(1)
    return re.sub(r"^\$\{\{\s*|\s*\}\}$", "", raw.strip())


def workflow_errors(files):
    """`files`: {workflow file name: text}."""
    errors = []
    if not re.search(r"^name: App\s*$", files.get("app.yml", ""), re.M):
        errors.append("app.yml: its name must be App, the workflow stale-rerun.yml listens for")
    text = files.get("stale-rerun.yml")
    if text is None:
        return errors + ["stale-rerun.yml is missing: a rerun of a replaced pull request commit runs on Macs"]
    on = re.search(r"^on:\n((?:  .*\n)+)", text, re.M)
    on = on.group(1) if on else ""
    if not re.search(r"^  workflow_run:\n    workflows: \[App\]\n    types: \[requested\]\s*$", on, re.M) or \
            re.search(r"^  (?!workflow_run:)\S", on, re.M):
        errors.append("stale-rerun.yml: must run on App's workflow_run `requested` alone, when a rerun is asked for")
    jobs = re.findall(r"^  ([\w-]+):\n((?:(?:    .*)?\n)+)", text.split("\njobs:\n", 1)[-1] + "\n", re.M)
    if len(jobs) != 1:
        errors.append("stale-rerun.yml: must have one job")
    for name, block in jobs:
        if job_if(block) != JOB_IF:
            errors.append(f"stale-rerun.yml: {name}: its `if` must be {JOB_IF}, so it never touches a first attempt "
                          "or a run that isn't a pull request's")
        if STOP not in block:
            errors.append(f"stale-rerun.yml: {name}: must run `{STOP}`")
        if re.search(r"^\s+ref:", block, re.M):
            errors.append(f"stale-rerun.yml: {name}: must check out the default branch, never the run's code")
    return errors


def selftest():
    bad = 0
    old, new = "ad25e21b" + "0" * 32, "6c13adb8" + "1" * 32

    def run(attempt=2, sha=old, event="pull_request", status="queued", prs=(928,)):
        return {"id": 46903976244, "run_attempt": attempt, "head_sha": sha, "event": event, "status": status,
                "head_branch": "ci/x", "pull_requests": [{"number": n} for n in prs],
                "head_repository": {"owner": {"login": "ourostack"}}}

    def pr(n=928, state="open", sha=new):
        return {"number": n, "state": state, "head": {"sha": sha}}

    # #928 on 2026-12-02: 46903976244 tested ad25e21b after 6c13adb8 replaced it.
    for name, (r, prs, want, text) in {
        "a rerun of a replaced commit is cancelled": (run(), [pr()], True, "#928's head is now 6c13adb8"),
        "a third attempt of one too": (run(3), [pr()], True, "attempt 3"),
        "a rerun of a closed pull request's commit": (run(), [pr(state="closed", sha=old)], True, "#928 is closed"),
        "a rerun of the head is left alone": (run(), [pr(sha=old)], False, "tests #928's head"),
        "the head in capitals too": (run(), [pr(sha=old.upper())], False, "tests #928's head"),
        "a first attempt is never cancelled": (run(1), [pr()], False, "first attempt"),
        "a main push's rerun is left alone": (run(event="push"), [], False, "not a pull request's"),
        "a merge-queue rerun is left alone": (run(event="merge_group"), [pr()], False, "not a pull request's"),
        "an ended rerun is left alone": (run(status="completed"), [pr()], False, "already ended"),
        "no pull request found": (run(), [], False, "no pull request found"),
        "another open pull request of the branch has it as its head": (
            run(), [pr(927, "closed", old), pr(), pr(930, sha=old)], False, "tests #930's head"),
    }.items():
        got, line = decide(r, prs)
        if got != want or text not in line:
            bad += 1
            print(f"FAIL: {name}: {got}, {line!r}")

    env = {"GH_REPO": "o/r", "RUN_ID": "46903976244"}

    def fake(r, pulls):
        def get(path):
            if path.endswith("/actions/runs/46903976244"):
                return r
            if "/pulls/" in path:
                return pulls[int(path.rsplit("/", 1)[1])]
            if "/pulls?head=ourostack:ci/x" in path:
                return list(pulls.values())
            raise AssertionError(path)
        return get

    def broken(path):
        raise RuntimeError("HTTP 502")

    def refused():
        raise RuntimeError("HTTP 409: Cannot cancel a workflow run that is completed.")

    for name, (get, cancel_fails, want_code, want_cancelled, text) in {
        "stale: cancelled, with the cause line": (fake(run(), {928: pr()}), False, 0, True,
                                                  "::notice title=Cancelled a rerun of a replaced commit::"),
        "the head: left alone": (fake(run(), {928: pr(sha=old)}), False, 0, False, "Left alone"),
        "a first attempt: no pull request is read": (fake(run(1), {}), False, 0, False, "first attempt"),
        "no pull request listed: found by its branch": (fake(run(prs=()), {928: pr()}), False, 0, True, "#928's head"),
        "an unreadable API: left alone": (broken, False, 0, False, "::warning title=Rerun left alone::"),
        "a refused cancel: red, saying so": (fake(run(), {928: pr()}), True, 1, True,
                                             "::error title=Couldn't cancel a stale rerun::Tried to cancel"),
    }.items():
        lines, calls = [], []

        def cancel():
            calls.append(1)
            if cancel_fails:
                refused()
        code = stop(env, get=get, cancel=cancel, out=lines.append)
        if code != want_code or bool(calls) != want_cancelled or not any(text in line for line in lines):
            bad += 1
            print(f"FAIL: {name}: {code}, cancelled {bool(calls)}, {lines}")

    good = {
        "app.yml": "name: App\non:\n  pull_request:\n",
        "stale-rerun.yml": (
            "name: Stop a rerun of a replaced commit\n"
            "on:\n  workflow_run:\n    workflows: [App]\n    types: [requested]\n\n"
            "permissions:\n  actions: write\n\n"
            "jobs:\n  stop:\n    name: Stop it\n"
            f"    if: ${{{{ {JOB_IF} }}}}\n"
            "    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n"
            f"      - run: {STOP}\n"),
    }
    wf = good["stale-rerun.yml"]
    for name, (files, want) in {
        "listens for App's reruns": (good, None),
        "no workflow": ({"app.yml": good["app.yml"]}, "stale-rerun.yml is missing"),
        "App renamed": ({**good, "app.yml": "name: Apps\n"}, "its name must be App"),
        "on completed": ({**good, "stale-rerun.yml": wf.replace("[requested]", "[completed]")}, "`requested` alone"),
        "on another workflow": ({**good, "stale-rerun.yml": wf.replace("[App]", "[Real unfold]")}, "`requested` alone"),
        "on a push too": ({**good, "stale-rerun.yml": wf.replace("on:\n", "on:\n  push:\n")}, "`requested` alone"),
        "on first attempts": ({**good, "stale-rerun.yml": wf.replace(" && github.event.workflow_run.run_attempt > 1", "")},
                              "never touches a first attempt"),
        "on main's runs": ({**good, "stale-rerun.yml": wf.replace("github.event.workflow_run.event == 'pull_request' && ", "")},
                           "never touches a first attempt"),
        "doesn't stop anything": ({**good, "stale-rerun.yml": wf.replace(STOP, "true")}, "must run `"),
        "checks out the run's code": ({**good, "stale-rerun.yml": wf.replace(
            "      - uses: actions/checkout@v4\n",
            "      - uses: actions/checkout@v4\n        with:\n          ref: ${{ github.event.workflow_run.head_sha }}\n")},
            "never the run's code"),
    }.items():
        errors = workflow_errors(files)
        if (want is None and errors) or (want is not None and not any(want in e for e in errors)):
            bad += 1
            print(f"FAIL: {name}: {errors}")
    print(f"ci-stale-rerun selftest: {'FAIL' if bad else 'ok'} ({bad} failing)")
    return 1 if bad else 0


def main(argv):
    if argv[1:] == ["--selftest"]:
        return selftest()
    if argv[1:] == ["stop"]:
        return stop(os.environ)
    if argv[1:] == ["workflows"]:
        files = {}
        for name in ("app.yml", "stale-rerun.yml"):
            path = os.path.join(WORKFLOWS, name)
            if os.path.exists(path):
                with open(path) as f:
                    files[name] = f.read()
        errors = workflow_errors(files)
        for e in errors:
            print(f"::error::{e}")
        print(f"{len(errors)} errors" if errors else "stale-rerun.yml cancels App's reruns of replaced pull request commits.")
        return 1 if errors else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))

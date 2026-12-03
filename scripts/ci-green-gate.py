#!/usr/bin/env python3
"""Is this main commit green? TestFlight publishes only a commit whose required checks all passed.

Reads the commit's check runs from the GitHub API and judges the required ones, listed in
.github/required-checks.txt (the branch protection's names, which never change). For each name the newest
run counts, so a rerun that turned green counts as green.

    python3 -I scripts/ci-green-gate.py --sha <sha>      # prints the state, writes state= to $GITHUB_OUTPUT
    python3 -I scripts/ci-green-gate.py --sha <sha> --newer   # also covered_by=<the newest green commit after it>
    python3 -I scripts/ci-green-gate.py --selftest

States:
  green       every required check concluded success, skipped or neutral
  pending     a required check has not reported or has not finished; a later completion asks again
  superseded  none failed, but one was cancelled (stopped; before 2026-11-23 also a run a newer push to main replaced)
  red         a required check failed, timed out or could not start
It exits 0 for every state; the workflow decides what each one means. It exits 2 when it cannot ask GitHub.
"""
import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.request

PASS = {"success", "skipped", "neutral"}
CANCELLED = {"cancelled"}
REQUIRED_FILE = pathlib.Path(__file__).resolve().parent.parent / ".github" / "required-checks.txt"


def required_names(path=REQUIRED_FILE):
    names = [ln.strip() for ln in pathlib.Path(path).read_text().splitlines()]
    return [n for n in names if n and not n.startswith("#")]


def judge(required, runs):
    """required: names; runs: check-run dicts (name, status, conclusion, id). Returns (state, lines)."""
    newest = {}
    for run in runs:
        name = run.get("name")
        if name in required and (name not in newest or run.get("id", 0) > newest[name].get("id", 0)):
            newest[name] = run
    lines, states = [], []
    for name in required:
        run = newest.get(name)
        if run is None:
            states.append("pending")
            lines.append(f"{name}: not reported yet")
        elif run.get("status") != "completed":
            states.append("pending")
            lines.append(f"{name}: {run.get('status')}")
        elif run.get("conclusion") in PASS:
            states.append("green")
            lines.append(f"{name}: {run.get('conclusion')}")
        elif run.get("conclusion") in CANCELLED:
            states.append("superseded")
            lines.append(f"{name}: cancelled")
        else:
            states.append("red")
            lines.append(f"{name}: {run.get('conclusion')}")
    for state in ("red", "pending", "superseded"):
        if state in states:
            return state, lines
    return "green", lines


def from_push(runs, suites):
    """Only the check runs of this commit's own push runs on main. A pull request's or the merge queue's run on the same
    commit (a PR head pushed to main as it is, or the queue's commit) can carry a required name with another meaning: on
    a pull request a check that doesn't apply reports success without running. Main's verdict is main's runs'."""
    return [r for r in runs if (r.get("check_suite") or {}).get("id") in suites]


def push_suites(repo, sha, token):
    body = get(f"https://api.github.com/repos/{repo}/actions/runs?head_sha={sha}&event=push&per_page=100", token)
    return {r["check_suite_id"] for r in body.get("workflow_runs", []) if r.get("head_branch") == "main"}


def get(url, token):
    req = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    })
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def main_runs(repo, sha, token):
    return from_push(fetch_runs(repo, sha, token), push_suites(repo, sha, token))


def fetch_runs(repo, sha, token):
    runs, page = [], 1
    while True:
        url = f"https://api.github.com/repos/{repo}/commits/{sha}/check-runs?per_page=100&page={page}"
        req = urllib.request.Request(url, headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        })
        with urllib.request.urlopen(req, timeout=30) as resp:
            body = json.load(resp)
        batch = body.get("check_runs", [])
        runs.extend(batch)
        if len(runs) >= body.get("total_count", 0) or not batch:
            return runs
        page += 1


def newer_green(sha, repo, token, limit=20):
    """The newest commit on main's first-parent line after sha that is green, or "".

    A publish queue holds one waiting job, and the last to turn green takes the place. An older commit that turns
    green after a newer one must not take it: the newer one carries its changes.
    """
    revs = subprocess.run(["git", "rev-list", "--first-parent", "-n", str(limit), f"{sha}..origin/main"],
                          check=True, capture_output=True, text=True).stdout.split()
    required = required_names()
    for rev in revs:  # newest first
        if judge(required, main_runs(repo, rev, token))[0] == "green":
            return rev
    return ""


WORKFLOWS = pathlib.Path(__file__).resolve().parent.parent / ".github" / "workflows"


def push_producers(files, required):
    """For each workflow that runs on pushes to main: (does its run-level group make main's pushes share one group, the
    required check names its jobs can report). A group that main's pushes share lets a newer push replace the run still
    waiting, so two such workflows can each drop a different commit, and no commit then has both verdicts."""
    out = {}
    for name, text in files.items():
        on = re.search(r"^on:\n((?:[ #].*\n|\n)*)", text, re.M)
        if not on or not re.search(r"^  push:", on.group(1), re.M):
            continue
        top = re.search(r"^concurrency:\n((?:  .*\n)+)", text, re.M)
        shared = bool(top and "github.event_name == 'push' && 'main'" in top.group(1))
        names = set()
        for line in re.findall(r"^    name: (.+)$", text, re.M):
            names |= {n for n in required if line.strip() == n or f"'{n}'" in line}
        out[name] = (shared, names)
    return out


def one_run_per_commit(files, required):
    """[] when every required check a main push needs comes from one run per commit; else what is wrong."""
    prod = push_producers(files, required)
    problems = []
    queued = {w: names for w, (shared, names) in prod.items() if shared and names}
    if len(queued) > 1:
        problems.append(f"required checks come from {len(queued)} workflows whose main pushes each share one group "
                        f"({', '.join(f'{w}: {sorted(n)}' for w, n in sorted(queued.items()))}): each can drop a "
                        "different waiting commit, so no commit gets every verdict and TestFlight never publishes")
    made = set().union(*(names for _, names in prod.values())) if prod else set()
    for n in required:
        if n not in made:
            problems.append(f"no workflow that runs on pushes to main reports the required check {n!r}")
    return problems


def evaluate(expr, ctx):
    """A GitHub Actions expression of the kind app.yml's run-level group uses: string literals, context names such as
    github.event_name, ==, !=, !, &&, ||, parentheses and format(). && and || return an operand, as in Actions; a string
    compares to another without case, and a context value that's a number (github.run_attempt) as its digits."""
    tokens = re.findall(r"'(?:[^']|'')*'|&&|\|\||==|!=|!|\(|\)|,|[A-Za-z_][\w.-]*|\d+", expr)
    pos = [0]

    def peek():
        return tokens[pos[0]] if pos[0] < len(tokens) else None

    def take(want=None):
        tok = peek()
        if want is not None and tok != want:
            raise ValueError(f"expected {want!r} at {tok!r} in {expr!r}")
        pos[0] += 1
        return tok

    def text(v):
        return "" if v is None else str(v).lower() if isinstance(v, str) else str(v)

    def primary():
        tok = take()
        if tok == "(":
            v = either()
            take(")")
            return v
        if tok == "!":
            return not primary()
        if tok.startswith("'"):
            return tok[1:-1].replace("''", "'")
        if tok.isdigit():
            return tok
        if tok in ("endsWith", "startsWith"):
            take("(")
            whole = either()
            take(",")
            part = either()
            take(")")
            whole, part = text(whole), text(part)
            return whole.endswith(part) if tok == "endsWith" else whole.startswith(part)
        if tok == "format":
            take("(")
            args = [either()]
            while peek() == ",":
                take(",")
                args.append(either())
            take(")")
            return re.sub(r"\{(\d+)\}", lambda m: str(args[1 + int(m.group(1))]), args[0])
        if tok in ("true", "false"):
            return tok == "true"
        return ctx.get(tok)

    def compare():
        v = primary()
        while peek() in ("==", "!="):
            op, w = take(), primary()
            v = (text(v) == text(w)) == (op == "==")
        return v

    def both():
        v = compare()
        while peek() == "&&":
            take()
            w = compare()
            v = w if v else v
        return v

    def either():
        v = both()
        while peek() == "||":
            take()
            w = both()
            v = v if v else w
        return v

    out = either()
    if pos[0] != len(tokens):
        raise ValueError(f"left over {tokens[pos[0]:]!r} in {expr!r}")
    return out


def run_group(text, ctx):
    """The run-level concurrency group a workflow's text gives a run with context ctx: its `group:` value, a literal
    with ${{ }} expressions in it, folded as YAML's >- does."""
    top = re.search(r"^concurrency:\n((?:  .*\n)+)", text, re.M)
    group = re.search(r"^  group: *(>-)?\n?((?:    .*\n)+|.*\n)", top.group(1), re.M)
    raw = " ".join(line.strip() for line in group.group(2).splitlines()) if group.group(1) else group.group(2).strip()
    return re.sub(r"\$\{\{(.*?)\}\}", lambda m: str(evaluate(m.group(1), ctx)), raw)


def selftest():
    req = ["A", "B"]
    ok = lambda n, i=1: {"name": n, "status": "completed", "conclusion": "success", "id": i}
    cases = [
        ([ok("A"), ok("B")], "green"),
        ([ok("A")], "pending"),
        ([ok("A"), {"name": "B", "status": "in_progress", "conclusion": None, "id": 2}], "pending"),
        ([ok("A"), {"name": "B", "status": "completed", "conclusion": "failure", "id": 2}], "red"),
        ([ok("A"), {"name": "B", "status": "completed", "conclusion": "cancelled", "id": 2}], "superseded"),
        # A rerun that went green counts; an older failed run of the same name does not.
        ([ok("A"), {"name": "B", "status": "completed", "conclusion": "failure", "id": 2}, ok("B", 3)], "green"),
        # A rerun that went red after a green one counts as red.
        ([ok("A"), ok("B", 2), {"name": "B", "status": "completed", "conclusion": "failure", "id": 3}], "red"),
        # Red outranks pending, pending outranks superseded.
        ([{"name": "A", "status": "completed", "conclusion": "timed_out", "id": 1}], "red"),
        ([{"name": "A", "status": "completed", "conclusion": "cancelled", "id": 1}], "pending"),
        ([ok("A"), {"name": "B", "status": "completed", "conclusion": "skipped", "id": 2}], "green"),
        # Checks outside the list don't matter.
        ([ok("A"), ok("B"), {"name": "Duo tour", "status": "completed", "conclusion": "failure", "id": 9}], "green"),
    ]
    for i, (runs, want) in enumerate(cases):
        got, _ = judge(req, runs)
        assert got == want, f"case {i}: got {got}, want {want}"
    # Only main's own push runs count: a pull request's skipped-as-success check on the same commit is not main's.
    pr_run = {"name": "B", "status": "completed", "conclusion": "success", "id": 5, "check_suite": {"id": 99}}
    push_a = {**ok("A"), "check_suite": {"id": 1}}
    assert judge(req, from_push([push_a, pr_run], {1}))[0] == "pending"
    assert judge(req, from_push([push_a, {**pr_run, "check_suite": {"id": 1}}], {1}))[0] == "green"
    assert judge(req, from_push([push_a, pr_run], set()))[0] == "pending"
    # Main's App runs share one group, so a newer push replaces the run waiting in it. A rerun of a main run goes back
    # into that group too, and while merges kept coming none could ever run: c402c9b5's rerun of its runner-cause
    # failures (run 46580762257, attempt 2) waited 2 min and was replaced by 4aceee9d's push, and build 78 could not
    # publish. So a rerun (run_attempt above 1) waits in a group of its own run; a first attempt keeps main's.
    app = (WORKFLOWS / "app.yml").read_text()
    base = {"github.ref": "refs/pull/7/merge", "github.sha": "abc123", "github.run_id": "46580762257"}
    group = lambda event, attempt: run_group(app, {**base, "github.event_name": event, "github.run_attempt": attempt})
    assert group("push", "1") == "app-main", group("push", "1")
    assert group("push", "2") == "app-main-rerun-46580762257", group("push", "2")
    assert group("push", "3") == "app-main-rerun-46580762257", group("push", "3")
    assert group("pull_request", "1") == group("pull_request", "2") == "app-refs/pull/7/merge", group("pull_request", "2")
    assert group("merge_group", "1") == group("workflow_dispatch", "2") == "app-abc123", group("workflow_dispatch", "2")
    # A verify run: dispatched on main with the red commit as `sha` (ourostack/.github#540). Each commit's verify run waits
    # in a group of its own, so a second red commit's verify run can't replace the first one's while it waits.
    verify = lambda sha: run_group(app, {**base, "github.event_name": "workflow_dispatch", "github.run_attempt": "1",
                                         "github.event.inputs.sha": sha})
    assert verify("7875d29c91b3") == "app-verify-7875d29c91b3", verify("7875d29c91b3")
    assert verify("") == "app-abc123", verify("")
    assert evaluate("github.a == 'X' && 'y' || format('z-{0}', github.b)", {"github.a": "x", "github.b": 5}) == "y"
    assert evaluate("!(github.a != '1') && 'one' || 'other'", {"github.a": "2"}) == "other"
    assert evaluate("endsWith(format('{0}', github.n), '3') && 'odd' || 'even'", {"github.n": 873}) == "odd"
    assert evaluate("endsWith(format('{0}', github.n), '3') && 'odd' || 'even'", {"github.n": 872}) == "even"
    assert evaluate("startsWith(github.ref, 'refs/PULL') && 'pr' || 'no'", {"github.ref": "refs/pull/7"}) == "pr"
    names = required_names()
    assert "Build and unit-test the app" in names and "Real unfold" in names, names
    # The real case (2026-11-29): main's App run 46288899312 passed every App check on 32ca994a, but Real unfold's run
    # for it, 46288899319, waited in its own main group and a newer push replaced it before it started a job. The only
    # "Real unfold" on the commit was the merge queue's, which isn't main's, so the gate said "pending" for ever and
    # TestFlight could never publish it (TestFlight run 46300590255). App suite 125213914766, Ouro actions 125213914549.
    real = [
        {"name": n, "status": "completed", "conclusion": "success", "id": i, "check_suite": {"id": 125213914766}}
        for i, n in enumerate(["GatefoldCore tests", "Build and unit-test the app", "iPad (taps)", "iPad (place)",
                               "iPad (reviewer)", "iPad (undo)", "Duo (the reviewers' checks)"], 141440018822)
    ] + [{"name": "Ouro actions and X-ray", "status": "completed", "conclusion": "success", "id": 141427748856,
          "check_suite": {"id": 125213914549}},
         {"name": "Real unfold", "status": "completed", "conclusion": "success", "id": 141425808150,
          "check_suite": {"id": 125212212083}}]  # the merge queue's
    push = {125213914766, 125213914549, 125213914795}  # App, Ouro actions, and Real unfold's cancelled run (no jobs)
    state, lines = judge(names, from_push(real, push))
    assert state == "pending" and "Real unfold: not reported yet" in lines, (state, lines)
    # So the workflows must make that case impossible: every required check a main push needs comes from runs that main's
    # pushes can't drop separately. App's run reports Real unfold too (its `unfold` jobs; real-unfold.yml is gone), and
    # Ouro actions and X-ray's workflow has no group to wait in.
    files = {p.name: p.read_text() for p in sorted(WORKFLOWS.glob("*.yml"))}
    problems = one_run_per_commit(files, names)
    assert not problems, "\n".join(problems)
    split = {"app.yml": "on:\n  push:\nconcurrency:\n  group: >-\n    app-${{ github.event_name == 'push' && 'main' || github.sha }}\njobs:\n  a:\n    name: A\n",
             "real-unfold.yml": "on:\n  pull_request:\n  push:\n    branches: [main]\nconcurrency:\n  group: >-\n    r-${{ github.event_name == 'push' && 'main' || github.sha }}\njobs:\n  b:\n    name: B\n"}
    assert one_run_per_commit(split, ["A", "B"]), "two workflows that main's pushes each queue separately are caught"
    one = {"app.yml": split["app.yml"] + "  b:\n    name: B\n",
           "real-unfold.yml": split["real-unfold.yml"].replace("  push:\n    branches: [main]\n", "")}
    assert not one_run_per_commit(one, ["A", "B"]), one_run_per_commit(one, ["A", "B"])
    assert one_run_per_commit({"app.yml": split["app.yml"]}, ["A", "B"]), "a required check no main push reports is caught"
    print(f"ci-green-gate selftest: {len(cases) + 12} cases pass; {len(names)} required checks listed")


def main(argv):
    if "--selftest" in argv:
        selftest()
        return 0
    sha = argv[argv.index("--sha") + 1] if "--sha" in argv else os.environ.get("GATE_SHA", "")
    repo, token = os.environ.get("GITHUB_REPOSITORY", ""), os.environ.get("GITHUB_TOKEN", "")
    if not (sha and repo and token):
        print("ci-green-gate: needs --sha, GITHUB_REPOSITORY and GITHUB_TOKEN", file=sys.stderr)
        return 2
    try:
        runs = main_runs(repo, sha, token)
    except Exception as exc:  # network or API trouble: say so, never guess green
        print(f"ci-green-gate: could not read check runs for {sha}: {exc}", file=sys.stderr)
        return 2
    state, lines = judge(required_names(), runs)
    print(f"{sha[:7]} is {state}")
    for line in lines:
        print(f"  {line}")
    covered = ""
    if state == "green" and "--newer" in argv:
        try:
            covered = newer_green(sha, repo, token)
        except Exception as exc:
            print(f"ci-green-gate: could not judge the commits after {sha}: {exc}", file=sys.stderr)
            return 2
        if covered:
            print(f"  a newer commit on main, {covered[:7]}, is green too and carries this one")
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a") as fh:
            fh.write(f"state={state}\ncovered_by={covered}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

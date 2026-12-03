#!/usr/bin/env python3
"""CI only: a rerun of a pull request's App run that a newer push replaced stops before any Mac starts (app.yml's
job `current`).

    python3 -I scripts/ci-stale-run.py check       # GH_TOKEN, GH_REPO, PR, HEAD set; app.yml's job `current`
    python3 -I scripts/ci-stale-run.py workflows   # every macOS job in app.yml waits for `current`
    python3 -I scripts/ci-stale-run.py --selftest

On 2026-12-02 at 23:32:55Z an agent ran `gh run rerun 46903976244 --failed`: #928's run for ad25e21b, which 6c13adb8
had replaced. The rerun joined the pull request's run-level group, which cancelled in progress, and at 23:37:11Z it
cancelled #928's current run 46995324466 and started an old commit's shard on a Mac. App's run-level group now cancels
in progress on a first attempt only, so no rerun replaces a run. And this job, `current`, is skipped on a first attempt
and runs on every rerun: GitHub reruns each job that failed or was skipped (131 of the 208 in 46903976244's second
attempt; only the 77 that passed carried over). When the pull request's head is no longer this run's commit, or the
pull request is closed, it fails with a line that says so, and every macOS job, which needs it, is skipped.

A pull request it can't read lets the rerun go: a stale rerun can no longer cancel anything, so letting one through
costs Macs, not a verdict. A third attempt after a second that passed here carries that pass, as GitHub keeps a passed
job, so it isn't checked again.
"""
import json
import os
import re
import subprocess
import sys

APP = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), ".github", "workflows", "app.yml")
GUARD = "current"
# Skipped on a first attempt, so every rerun runs it again; never on main, the merge queue or a dispatch.
GUARD_IF = "github.event_name == 'pull_request' && github.run_attempt != '1'"
PASSES = f"needs.{GUARD}.result != 'failure'"
MAC_CALLEE = re.compile(r"^    uses: \./\.github/workflows/(ui-tests|real-unfold-place)\.yml\s*$", re.M)
MAC_RUNNER = re.compile(r"^    runs-on: .*\b(xcode|macos)", re.M)


def verdict(pr, head):
    """`pr`: the pull request as the API gives it; `head`: the commit this run tests. Returns (go on?, line)."""
    number, now = pr.get("number"), (pr.get("head") or {}).get("sha") or ""
    if pr.get("state") != "open":
        return False, (f"::error title=Pull request closed::This rerun tests {head[:8]}, but pull request #{number} is "
                       "closed, so it stops before any Mac starts.")
    if now.lower() != head.lower():
        return False, (f"::error title=Replaced by a newer push::This rerun tests {head[:8]}, but pull request "
                       f"#{number}'s head is now {now[:8]}: a newer push replaced it, so it stops before any Mac starts.")
    return True, f"This rerun tests pull request #{number}'s head, {head[:8]}, so it goes on."


def gh_pull(repo, number):
    got = subprocess.run(["gh", "api", f"repos/{repo}/pulls/{number}"], capture_output=True, text=True, timeout=60)
    if got.returncode:
        raise RuntimeError((got.stderr or got.stdout).strip().splitlines()[-1] if (got.stderr or got.stdout).strip()
                           else f"gh exited {got.returncode}")
    return json.loads(got.stdout)


def check(env, pull=gh_pull, out=print):
    number, head = env["PR"], env["HEAD"]
    try:
        pr = pull(env["GH_REPO"], number)
    except Exception as e:  # noqa: BLE001 - an unreadable pull request lets the rerun go
        out(f"::warning title=Pull request unread::Couldn't read pull request #{number} ({e}), so this rerun of "
            f"{head[:8]} goes on.")
        return 0
    ok, line = verdict(pr, head)
    out(line)
    return 0 if ok else 1


def jobs(text):
    """[(name, block)] for each job under `jobs:`."""
    out, name, block, inside = [], None, [], False
    for line in text.splitlines():
        if re.match(r"^jobs:\s*$", line):
            inside = True
            continue
        if inside and re.match(r"^\S", line):
            inside = False
        if not inside:
            continue
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if m:
            if name:
                out.append((name, "\n".join(block)))
            name, block = m.group(1), []
        elif name:
            block.append(line)
    if name:
        out.append((name, "\n".join(block)))
    return out


def needs(block):
    m = re.search(r"^    needs: *(\[[^\]]*\]|\S+)", block, re.M)
    return [] if not m else [n.strip() for n in m.group(1).strip("[]").split(",") if n.strip()]


def condition(block):
    """The job's `if:`, one line or folded, without ${{ }}."""
    m = re.search(r"^    if: *(>-\n((?:      .*\n?)+)|.*)", block, re.M)
    if not m:
        return ""
    raw = " ".join(line.strip() for line in m.group(2).splitlines()) if m.group(2) else m.group(1)
    return re.sub(r"^\$\{\{\s*|\s*\}\}$", "", raw.strip())


def workflow_errors(text):
    found = dict(jobs(text))
    errors = []
    guard = found.get(GUARD)
    if guard is None:
        errors.append(f"app.yml: no job `{GUARD}`: a rerun of a run a newer push replaced would start its Macs")
    else:
        if condition(guard) != GUARD_IF:
            errors.append(f"app.yml: {GUARD}: its `if` must be {GUARD_IF}, so it's skipped on a first attempt and runs "
                          "again on every rerun")
        if "scripts/ci-stale-run.py check" not in guard:
            errors.append(f"app.yml: {GUARD}: must run `python3 -I scripts/ci-stale-run.py check`")
        if MAC_RUNNER.search(guard):
            errors.append(f"app.yml: {GUARD}: must run on Linux, before any Mac starts")
    for name, block in found.items():
        if name == GUARD or not (MAC_RUNNER.search(block) or MAC_CALLEE.search(block)):
            continue
        if GUARD not in needs(block):
            errors.append(f"app.yml: {name}: starts a Mac, so it must need `{GUARD}`")
        if not re.search(r"(^|\s|\()" + re.escape(PASSES) + r"(\s|\)|$)", condition(block)) or \
                "!cancelled()" not in condition(block):
            errors.append(f"app.yml: {name}: its `if` must have !cancelled() and {PASSES}, so it runs when "
                          f"`{GUARD}` is skipped and not when it failed")
    return errors


def selftest():
    bad = 0
    head, newer = "ad25e21b" + "0" * 32, "6c13adb8" + "1" * 32

    def pr(state="open", sha=head):
        return {"number": 928, "state": state, "head": {"sha": sha}}

    # #928 on 2026-12-02: run 46903976244 tested ad25e21b after 6c13adb8 replaced it.
    for name, (got_pr, want_ok, want_text) in {
        "the pull request's head goes on": (pr(), True, "goes on"),
        "the same head in capitals goes on": (pr(sha=head.upper()), True, "goes on"),
        "a newer push stops it": (pr(sha=newer), False, "#928's head is now 6c13adb8: a newer push replaced it"),
        "a closed pull request stops it": (pr("closed"), False, "#928 is closed"),
    }.items():
        ok, line = verdict(got_pr, head)
        if ok != want_ok or want_text not in line or (not ok and "before any Mac starts" not in line):
            bad += 1
            print(f"FAIL: {name}: {ok}, {line!r}")

    env = {"PR": "928", "HEAD": head, "GH_REPO": "o/r"}
    for name, (pull, want_code, want_text) in {
        "stale ends red, with the cause line": (lambda r, n: pr(sha=newer), 1, "::error title=Replaced by a newer push::"),
        "current ends green": (lambda r, n: pr(), 0, "goes on"),
        "an unreadable pull request lets it go": (lambda r, n: (_ for _ in ()).throw(RuntimeError("HTTP 502")), 0,
                                                  "::warning title=Pull request unread::"),
    }.items():
        lines = []
        code = check(env, pull=pull, out=lines.append)
        if code != want_code or not any(want_text in line for line in lines):
            bad += 1
            print(f"FAIL: {name}: {code}, {lines}")

    good = (
        "on: [push]\n"
        "jobs:\n"
        "  changes:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n"
        f"  {GUARD}:\n    needs: changes\n    if: ${{{{ {GUARD_IF} }}}}\n    runs-on: ubuntu-latest\n    steps:\n"
        "      - run: python3 -I scripts/ci-stale-run.py check\n"
        f"  build:\n    needs: [changes, {GUARD}]\n    if: >-\n      ${{{{ !cancelled() && {PASSES}\n"
        "      && needs.changes.outputs.app != 'false' }}\n    runs-on: xcode-27\n    steps:\n      - run: true\n"
        f"  shard:\n    needs: [changes, {GUARD}]\n    if: ${{{{ !cancelled() && {PASSES} }}}}\n"
        "    uses: ./.github/workflows/ui-tests.yml\n"
        "  gate:\n    needs: [changes, build]\n    if: ${{ always() }}\n    runs-on: ubuntu-latest\n    steps:\n"
        "      - run: true\n"
    )
    for name, (text, want) in {
        "every Mac waits for it": (good, None),
        "no guard": (good.replace(f"  {GUARD}:\n", "  other:\n"), f"no job `{GUARD}`"),
        "the guard runs on a first attempt": (good.replace(" && github.run_attempt != '1'", ""),
                                              "skipped on a first attempt"),
        "the guard runs on main": (good.replace("github.event_name == 'pull_request' && ", ""),
                                   "skipped on a first attempt"),
        "the guard checks nothing": (good.replace("python3 -I scripts/ci-stale-run.py check", "true"),
                                     "must run `python3 -I scripts/ci-stale-run.py check`"),
        "the guard on a Mac": (good.replace("ubuntu-latest\n    steps:\n      - run: python3", "xcode-27\n    steps:\n"
                                            "      - run: python3"), "must run on Linux"),
        "a Mac job that doesn't wait": (good.replace(f"  build:\n    needs: [changes, {GUARD}]", "  build:\n    needs: changes"),
                                        "build: starts a Mac, so it must need"),
        "a Mac job that starts when the guard failed": (good.replace(f"!cancelled() && {PASSES}\n", "!cancelled()\n"),
                                                         "build: its `if` must have"),
        "a Mac job that never starts when the guard is skipped": (
            good.replace(f"!cancelled() && {PASSES}\n", f"{PASSES}\n"), "build: its `if` must have"),
        "a shard caller that doesn't wait": (good.replace(f"  shard:\n    needs: [changes, {GUARD}]", "  shard:\n    needs: changes"),
                                             "shard: starts a Mac, so it must need"),
    }.items():
        errors = workflow_errors(text)
        if (want is None and errors) or (want is not None and not any(want in e for e in errors)):
            bad += 1
            print(f"FAIL: {name}: {errors}")
    print(f"ci-stale-run selftest: {'FAIL' if bad else 'ok'} ({bad} failing)")
    return 1 if bad else 0


def main(argv):
    if argv[1:] == ["--selftest"]:
        return selftest()
    if argv[1:] == ["check"]:
        return check(os.environ)
    if argv[1:] == ["workflows"]:
        with open(APP) as f:
            errors = workflow_errors(f.read())
        for e in errors:
            print(f"::error::{e}")
        print(f"{len(errors)} errors" if errors else "Every macOS job in app.yml waits for `current`.")
        return 1 if errors else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))

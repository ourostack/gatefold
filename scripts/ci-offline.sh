#!/usr/bin/env bash
# Runs app.yml's `CI scripts, offline` job here, before you push: every step's `run:` script, as CI runs it (bash -e,
# pipefail), read from this checkout's app.yml, so it never drifts from the job. Run it before pushing any change to
# scripts/ or .github/: CI's run of this job takes a pull request's round trip to say what this says in minutes.
#   bash scripts/ci-offline.sh            # every step; prints ok or FAIL for each, and the failing step's last lines
#   bash scripts/ci-offline.sh --list     # the steps and their scripts, without running them
# Exits 0 only when every step passed. A step's env that is a GitHub expression is left unset, as on a pull request.
# Needs python3 and bash; no simulator, no network, no GitHub token.
set -u
cd "$(dirname "$0")/.." || exit 2
list=false
[ "${1:-}" = "--list" ] && list=true

steps=$(mktemp -d)
trap 'rm -rf "$steps"' EXIT
python3 -I - "$steps" <<'PY' || { echo "ci-offline: couldn't read the job's steps from .github/workflows/app.yml"; exit 2; }
import os, re, sys

out = sys.argv[1]
text = open(".github/workflows/app.yml").read()
start = text.find("\n    name: CI scripts, offline\n")
if start < 0:
    sys.exit("no job named `CI scripts, offline`")
end = re.search(r"\n  [\w-]+:\n", text[start + 1:])
job = text[start:start + 1 + end.start()] if end else text[start:]
n = 0
for step in re.split(r"\n      - ", job)[1:]:
    lines = step.split("\n")
    name = re.match(r"name: (.*)", lines[0])
    run, env = [], []
    i = 1
    while i < len(lines):
        line = lines[i]
        m = re.match(r"        run: (.*)$", line)
        if m and m.group(1) != "|":
            run.append(m.group(1))
        elif m:
            i += 1
            while i < len(lines) and (lines[i].startswith("          ") or not lines[i].strip()):
                run.append(lines[i][10:])
                i += 1
            continue
        elif line == "        env:":
            i += 1
            while i < len(lines) and lines[i].startswith("          "):
                k, v = lines[i].strip().split(":", 1)
                if "${{" not in v:
                    env.append(f"export {k}={v.strip()}")
                i += 1
            continue
        elif re.match(r"        (if|working-directory|shell):", line):
            sys.exit(f"step {name and name.group(1)!r} has `{line.strip()}`, which this script doesn't run as CI would")
        i += 1
    if not run:
        continue
    n += 1
    with open(os.path.join(out, f"{n:02d}.sh"), "w") as f:
        f.write(f"# {name.group(1) if name else '(unnamed step)'}\n" + "\n".join(env + run).rstrip() + "\n")
if n == 0:
    sys.exit("the job has no `run:` steps")
PY

# A step that checks what a change adds (scripts/ci-awaited-expect.py) diffs from HEAD's first parent, which on CI's
# pull-request merge is main. Here HEAD is the branch's last commit, so it diffs from the branch's merge base with
# origin/main instead: every commit the push carries, a red commit under its fix too (the rotation lane's #1174).
CI_OFFLINE_BASE=$(git merge-base origin/main HEAD 2>/dev/null) || CI_OFFLINE_BASE=""
export CI_OFFLINE_BASE
[ -n "$CI_OFFLINE_BASE" ] || $list || echo "ci-offline: no origin/main here, so what a change adds is read from HEAD's first parent only"

fail=0
for f in "$steps"/*.sh; do
  name=$(head -1 "$f" | cut -c3-)
  if $list; then echo "== $name"; tail -n +2 "$f"; continue; fi
  log="$steps/$(basename "$f" .sh).log"
  t0=$(date +%s)
  if env -u ONLY_TESTS bash -e -o pipefail "$f" >"$log" 2>&1 </dev/null; then
    echo "ok   $name ($(( $(date +%s) - t0 )) s)"
  else
    echo "FAIL $name ($(( $(date +%s) - t0 )) s). Its last lines:"
    tail -15 "$log" | sed 's/^/     /'
    fail=1
  fi
done
$list && exit 0
if [ $fail = 0 ]; then echo "ci-offline: every step passed"; else echo "ci-offline: a step failed (above)"; fi
exit $fail

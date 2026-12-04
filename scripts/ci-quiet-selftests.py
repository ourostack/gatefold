"""CI only: no selftest App runs prints a workflow command.

    python3 -I scripts/ci-quiet-selftests.py check      # runs each `python3 -I scripts/<x>.py --selftest` app.yml runs
    python3 -I scripts/ci-quiet-selftests.py --selftest

GitHub reads a line starting "::" from a step as a command: a selftest that prints the `::error::` its script prints on
a bad input puts a real failure annotation on the run, though the selftest passed. Every green main run's "CI scripts,
offline" job carried "/tmp/.../src holds 2 screenshots, not the walk's 3" as a failure (ci-panel-shots.py's selftest,
main run 47203244691, job 144601020760), and a red run's real cause had to be told from it (PR #983's run 47245645191).
A selftest captures what its script says (contextlib.redirect_stdout) and asserts on that instead.
"""
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SELFTEST = re.compile(r"python3 -I (scripts/[A-Za-z0-9_.-]+\.py) --selftest")
COMMAND = re.compile(r"^\s*::[a-z-]+")
OWN = "scripts/ci-quiet-selftests.py"


def selftests(workflow):
    """Each script whose selftest the workflow runs, once, in order; this one's own aside."""
    seen = []
    for script in SELFTEST.findall(workflow):
        if script != OWN and script not in seen:
            seen.append(script)
    return seen


def commands(root, script):
    """The workflow-command lines `script --selftest` prints, on stdout or stderr, with its exit code."""
    r = subprocess.run([sys.executable, "-I", script, "--selftest"], cwd=root, capture_output=True, text=True,
                       stdin=subprocess.DEVNULL)
    lines = [line.strip() for line in (r.stdout + "\n" + r.stderr).splitlines() if COMMAND.match(line)]
    return r.returncode, lines


def leaks(root, workflow):
    """[(script, exit code, [command lines])] for each selftest that printed one."""
    scripts = selftests(workflow)
    with ThreadPoolExecutor(max_workers=8) as pool:
        results = list(pool.map(lambda s: (s, *commands(root, s)), scripts))
    return [(s, code, lines) for s, code, lines in results if lines]


def check():
    with open(os.path.join(ROOT, ".github", "workflows", "app.yml"), encoding="utf-8") as f:
        workflow = f.read()
    found = leaks(ROOT, workflow)
    for script, _, lines in found:
        # Named without its "::", so this report doesn't become the annotation it is about.
        shown = "; ".join(line.lstrip(":")[:160] for line in lines[:3])
        print(f"::error file={script}::{script} --selftest printed {len(lines)} workflow command(s), each a real "
              f"annotation on every run: {shown}. Capture its output in the selftest and assert on it instead.")
    print(f"{len(selftests(workflow))} selftests run, {len(found)} printed a workflow command")
    return 1 if found else 0


def selftest():
    with tempfile.TemporaryDirectory() as root:
        os.makedirs(os.path.join(root, "scripts"))
        bodies = {
            "loud.py": 'print("::error::a bad input, as the script says it")\n',
            "loud-err.py": 'import sys\nprint("::warning::said on stderr", file=sys.stderr)\n',
            "quiet.py": 'print("selftest passed: :: in the middle is fine")\n',
        }
        for name, body in bodies.items():
            with open(os.path.join(root, "scripts", name), "w") as f:
                f.write(body)
        workflow = ("run: python3 -I scripts/loud.py --selftest\n"
                    "run: |\n  python3 -I scripts/quiet.py --selftest\n  python3 -I scripts/loud-err.py --selftest\n"
                    "  python3 -I scripts/quiet.py --selftest\n  python3 -I scripts/ci-quiet-selftests.py --selftest\n")
        assert selftests(workflow) == ["scripts/loud.py", "scripts/quiet.py", "scripts/loud-err.py"], selftests(workflow)
        got = {s: lines for s, _, lines in leaks(root, workflow)}
        assert set(got) == {"scripts/loud.py", "scripts/loud-err.py"}, got
        assert got["scripts/loud.py"] == ["::error::a bad input, as the script says it"], got
    print("ci-quiet-selftests selftest passed")
    return 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(selftest())
    elif sys.argv[1:] == ["check"]:
        sys.exit(check())
    sys.exit(__doc__)

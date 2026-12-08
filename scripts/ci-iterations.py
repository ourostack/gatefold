#!/usr/bin/env python3
"""A probe's repeats: one UI test run N times in one shard on one Mac, in place of N dispatches.

    python3 -I scripts/ci-iterations.py check       # app.yml's verify step, on Linux: fails a bad request before any Mac starts
    python3 -I scripts/ci-iterations.py args        # ui-tests.yml's test step: xcodebuild's flags, one per line (none when unset)
    python3 -I scripts/ci-iterations.py --selftest

Both read the dispatch's inputs from the environment: ITERATIONS (app.yml's `iterations`; empty means once, as
before), UNTIL_FAILURE (`until_failure`, "true" or not) and ONLY (`only_tests`). Repeats need only_tests, so they never
multiply a shard's whole list: a shard's budget is sized for its list once. N runs from 2 to MAX, and `args` gives
`-test-iterations N`, and `-run-tests-until-failure` too when UNTIL_FAILURE is true, which stops at the first failure
(N is then the most it runs). Each run still has to fit the step's time limit; scripts/ci-within.py stops the tests
2 min before it, and the results so far are kept.
"""

from __future__ import annotations

import os
import sys

MAX = 20  # 20 runs of a 1 to 2 min UI test is 20 to 40 min, inside a shard's step limit; more is a second probe


def flags(env: dict[str, str]) -> tuple[list[str], str]:
    """xcodebuild's flags for these inputs, and the error that refuses them ("" when they're fine)."""
    return [], ""  # not yet: every dispatch runs each test once


def selftest() -> int:
    failures = []
    cases = [
        ("unset: once, as before", {}, [], False),
        ("unset with only_tests", {"ONLY": "A/b"}, [], False),
        ("5 runs of a probe's test", {"ITERATIONS": "5", "ONLY": "A/b"}, ["-test-iterations", "5"], False),
        ("until it fails, at most 20", {"ITERATIONS": "20", "UNTIL_FAILURE": "true", "ONLY": "A/b C"},
         ["-test-iterations", "20", "-run-tests-until-failure"], False),
        ("until_failure false is ignored", {"ITERATIONS": "3", "UNTIL_FAILURE": "false", "ONLY": "A"},
         ["-test-iterations", "3"], False),
        ("over the cap", {"ITERATIONS": "21", "ONLY": "A/b"}, [], True),
        ("one run is no repeat", {"ITERATIONS": "1", "ONLY": "A/b"}, [], True),
        ("not a number", {"ITERATIONS": "5x", "ONLY": "A/b"}, [], True),
        ("negative", {"ITERATIONS": "-3", "ONLY": "A/b"}, [], True),
        ("without only_tests: never a shard's whole list", {"ITERATIONS": "5"}, [], True),
        ("until_failure without iterations", {"UNTIL_FAILURE": "true", "ONLY": "A/b"}, [], True),
    ]
    for what, env, want, refused in cases:
        got, error = flags(env)
        if got != want or bool(error) != refused:
            failures.append(f"{what}: got {got} {error!r}, want {want}{' and a refusal' if refused else ''}")
    for line in failures:
        print(f"selftest: {line}")
    print("ci-iterations selftest: " + ("FAILED" if failures else "ok"))
    return 1 if failures else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    if argv in (["check"], ["args"]):
        got, error = flags(dict(os.environ))
        if error:
            print(f"::error title=iterations::{error}. Nothing runs.")
            return 1
        if argv == ["args"]:
            print("\n".join(got))
        elif got:
            print(f"::notice title=iterations::Each test only_tests names runs {got[1]} times"
                  + (", stopping at its first failure." if "-run-tests-until-failure" in got else "."))
        return 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

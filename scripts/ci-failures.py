"""Prints why each failed test failed, from the result bundles, so a red job names its cause in its log.

The jobs' live logs keep only some lines, so a failure could be visible only in the .xcresult (gatefold#85).
A message can quote the book (an assertion's values, an element's label), so everything from "XCTAssert... failed",
or from the first quote, arrow or element attribute, is withheld. A test's own XCTFail text must never hold page words.

    python3 -I scripts/ci-failures.py <bundle.xcresult>...   (bundles that do not exist are skipped)
    python3 -I scripts/ci-failures.py --selftest

When every failure in the bundles is a starved runner's (scripts/ci-runner-faults.py's STARVED: #363's "Failed to
terminate", an XCUITest query that timed out) and none is an assertion, it adds one warning titled STARVED_TITLE.
scripts/ci-retry.py reads that warning from the job's annotations and runs the shard once more in the same run
(gatefold#363). The warning counts every failure in the bundles, so it holds even past GitHub's 10 errors a step.
"""
import importlib.util
import json
import os
import re
import subprocess
import sys

ASSERT = re.compile(r"XCTAssert[A-Za-z]* failed")


def _faults():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ci-runner-faults.py")
    spec = importlib.util.spec_from_file_location("ci_runner_faults", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


FAULTS = _faults()


# Where an element's words or a compared value can begin: a quote, Swift Testing's arrow, or an element attribute.
VALUE = re.compile(r'["\u201c\u2192\n]|\b(label|value|title|placeholderValue|identifier)\b', re.I)


def withhold(message):
    m = ASSERT.search(message)
    if m:
        return message[: m.end()] + " (text withheld)"
    m = VALUE.search(message)
    if m:
        return message[: m.start()].rstrip() + " (text withheld)"
    return message[:300]


def escape(text, title=False):
    text = text.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return text.replace(":", "%3A").replace(",", "%2C") if title else text


def failures(node, path=()):
    """Yields (test, message) for every failure message under a failed test case, and for every one outside any
    test case (a runner that crashed or lost its connection records its failure on the bundle or the plan)."""
    here = path + (node.get("name", ""),)
    if node.get("nodeType") == "Test Case":
        if node.get("result") == "Failed":
            messages = [c.get("name", "") for c in walk(node) if c.get("nodeType") == "Failure Message"]
            for message in messages or ["(no failure message recorded)"]:
                yield "/".join(here[-2:]), message
        return
    if node.get("nodeType") == "Failure Message":
        yield path[-1] if path else "(test run)", node.get("name", "")
        return
    for child in node.get("children", []):
        yield from failures(child, here)


def walk(node):
    for child in node.get("children", []):
        yield child
        yield from walk(child)


def starved_line(found, unread):
    """The warning that marks a shard for ci-retry.py, or None. `found`: every (test, message) in the bundles;
    `unread`: whether a bundle could not be read (its failures are unknown, so nothing is excused)."""
    names = None if unread else FAULTS.starved([message for _, message in found])
    if not names:
        return None
    return (f"::warning title={escape(FAULTS.STARVED_TITLE, title=True)}::Every one of the {len(found)} failure(s) is a starved runner's "
            f"({', '.join(names)}), and none is an assertion, so scripts/ci-retry.py runs this shard once more "
            f"(gatefold#363).")


def main(paths):
    everything, unread = [], False
    for path in paths:
        if not os.path.exists(path):
            continue
        out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", path],
                             capture_output=True, text=True)
        if out.returncode != 0:
            print(f"{os.path.basename(path)}: could not read the bundle ({out.stderr.strip()[:200]})")
            unread = True
            continue
        try:
            nodes = json.loads(out.stdout).get("testNodes", [])
        except ValueError:
            print(f"{os.path.basename(path)}: the bundle's results are not readable (cut short?)")
            unread = True
            continue
        found = [f for n in nodes for f in failures(n)]
        everything += found
        print(f"{os.path.basename(path)}: {len(found)} failure(s)")
        for test, message in found:
            print(f"::error title={escape(test, title=True)}::{escape(withhold(message))}")
    line = starved_line(everything, unread)
    if line:
        print(line)
    return 0


def selftest():
    bad = 0

    def check(ok, what):
        nonlocal bad
        if not ok:
            bad += 1
            print("FAIL:", what)

    # Main's run 46191591093, ipad-place-loading (job 141138175635): its two failures, as the bundle had them.
    loading = [("CountingPlaceholderUITests/testAFreshOpenOnItsSideNeverLeavesTheNumbersSlotBlank()",
                "Failed to get matching snapshots: Timed out while evaluating UI query."),
               ("NavigationPlaceUITests/testAJumpFromAPageStillLoadingStartsAtOnce()",
                "Failed to terminate bot.ouro.gatefold:11653: Failed to terminate bot.ouro.gatefold:0")]
    line = starved_line(loading, False)
    check(line and line.startswith("::warning title=") and "::Every one of the 2 failure(s)" in line,
          f"a starved runner's failures are marked: {line}")
    # The title GitHub stores, which is what ci-retry.py compares: a comma or colon in it ends the property, so
    # unescaped, "The runner was starved, not the app" was stored as "The runner was starved" and no starved shard was
    # retried (gatefold#667's run 46235938225, job 141261903952).
    stored = FAULTS.stored_title(line) if line else None
    check(stored == FAULTS.STARVED_TITLE, f"GitHub stores the mark's title whole: {stored!r}")
    assertion = ("PlaceUndoUITests/testATap()", "XCTAssertEqual failed: (\"3\") is not equal to (\"4\")")
    check(starved_line(loading + [assertion], False) is None, "an assertion next to them: no mark")
    check(starved_line(loading, True) is None, "a bundle that could not be read: no mark")
    check(starved_line([], False) is None, "no failure: no mark")
    check(starved_line([("(test run)", "(no failure message recorded)")], False) is None, "an unknown failure: no mark")
    test = next(failures({"nodeType": "Test Case", "name": "testA()", "result": "Failed", "children": [
        {"nodeType": "Failure Message", "name": loading[1][1]}]}, ("NavigationPlaceUITests",)))
    check(test == ("NavigationPlaceUITests/testA()", loading[1][1]), f"a failed case's message is read: {test}")
    # Main's run 46568767335, job 142389136770: the bundle records where the failing expectation stands. A probe keeps
    # only the end of the test output, so without it a lane rebuilt the order and the line from the bundle by hand.
    root = "/Users/runner/work/gatefold/gatefold"
    tap = {"nodeType": "Test Case", "name": "testTapsAfterSwipesAndAJumpAreAnswered()", "result": "Failed", "children": [
        {"nodeType": "Failure Message", "name": "XCTAssertEqual failed: (\"16\") is not equal to (\"17\")",
         "sourceLocation": {"filePath": root + "/GatefoldUITests/SwallowedTapUITests.swift", "lineNumber": 139}},
        {"nodeType": "Failure Message", "name": "Failed to terminate bot.ouro.gatefold:0"}]}
    got = list(failures(tap, ("SwallowedTapUITests",), root))
    check([f[2:] for f in got] == [("GatefoldUITests/SwallowedTapUITests.swift:139",), ("",)],
          f"each failure names its file:line, relative to the checkout, in the bundle's order: {got}")
    away = list(failures({**tap, "children": tap["children"][:1]}, ("SwallowedTapUITests",), "/elsewhere"))
    check([f[2:] for f in away] == [("SwallowedTapUITests.swift:139",)], f"outside the checkout, the file's name: {away}")
    listed = globals().get("report", lambda *_: [])([("taps.xcresult", got)])
    check(listed == ["### taps.xcresult: 2 failure(s)", "",
                     "1. `GatefoldUITests/SwallowedTapUITests.swift:139` SwallowedTapUITests/testTapsAfterSwipesAndAJumpAreAnswered(): "
                     "XCTAssertEqual failed (text withheld)",
                     "2. (no line) SwallowedTapUITests/testTapsAfterSwipesAndAJumpAreAnswered(): "
                     "Failed to terminate bot.ouro.gatefold:0", ""],
          f"the list reads one failure a line, in order, text withheld: {listed}")
    print("checks passed" if not bad else f"{bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(selftest() if sys.argv[1:] == ["--selftest"] else main(sys.argv[1:]))

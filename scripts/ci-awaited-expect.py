#!/usr/bin/env python3
"""Fails a change that adds a Swift Testing `#expect` or `#require` whose condition awaits.

    python3 -I scripts/ci-awaited-expect.py check [--base <rev>] [--head <rev>]   # default: $CI_OFFLINE_BASE, else HEAD's first parent; ..HEAD
    python3 -I scripts/ci-awaited-expect.py --selftest

Swift Testing doesn't expand an expression that holds `await`, so when one fails it prints only
`→ <not evaluated>`, and the value it got is in no log, artifact or result bundle. RecoveredWordTests'
`#expect(await mousedown(web, 40 + 12, 24 - 12) == "kept \\(word)")` failed that way on main run 47209166097
(job 144653425803, unit.log `↳ await mousedown(...) == "kept \\(word)" → <not evaluated>`), and the word it got was
lost. The fix is to bind the awaited value first, then `#expect` on it:

    let own = await mousedown(web, 40 + 12, 24 - 12)
    #expect(own == "kept \\(word)")

Only calls a change adds or edits count: a call fails the check when any of its lines is an added line in the diff.
The awaited calls already on main (377 in 40 files when this check came in) don't block anyone; each goes when someone next
edits it. Strings and comments are skipped, so a message that says "await" is fine, and so is
`#expect(throws:)` with its closure, whose values Swift Testing doesn't print anyway.

The App workflow's offline "CI scripts" job runs `check` on a checkout two commits deep: on a pull request HEAD is its
merge with main, so its first parent is main and the diff is what the pull request adds. Run before a push by
scripts/ci-offline.sh, HEAD is the branch's last commit, so its first parent would leave out every commit under it (a red
commit under its fix, the rotation lane's #1174): ci-offline.sh sets CI_OFFLINE_BASE to the branch's merge base with
origin/main, and the check diffs from there.
"""

from __future__ import annotations

import contextlib
import io
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

FIX = "bind the awaited value first, then #{} on it, so a failure prints the value"
CALL = re.compile(r"#(expect|require)\s*\(")
AWAIT = re.compile(r"\bawait\b")


def git(args: list[str], cwd: Path | None = None) -> str:
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True).stdout


def added_lines(diff: str) -> dict[str, set[int]]:
    """`git diff -U0` text -> {path: the line numbers (in the new file) its added lines have}."""
    added: dict[str, set[int]] = {}
    path = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            path = None if line[4:] == "/dev/null" else line[4:].removeprefix("b/")
        elif line.startswith("@@") and path:
            m = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
            if m:
                start, count = int(m.group(1)), int(m.group(2) or 1)
                added.setdefault(path, set()).update(range(start, start + count))
    return added


def skip_string(src: str, i: int) -> int:
    """`src[i]` opens a string literal (`"`, `\"\"\"`, or a raw `#"` with any number of `#`): the index just past it.
    An interpolation's parentheses are matched, strings inside it too."""
    hashes = 0
    while src.startswith("#", i + hashes):
        hashes += 1
    quotes = '"""' if src.startswith('"""', i + hashes) else '"'
    close = quotes + "#" * hashes
    escape = "\\" + "#" * hashes
    j = i + hashes + len(quotes)
    while j < len(src):
        if src.startswith(close, j):
            return j + len(close)
        if src.startswith(escape, j):
            j += len(escape)
            if src.startswith("(", j):
                j = skip_code(src, j + 1, [])
            else:
                j += 1
            continue
        if quotes == '"' and src[j] == "\n":
            return j  # an unclosed one-line string ends at its line
        j += 1
    return j


def skip_code(src: str, i: int, code: list[str]) -> int:
    """From just inside an opening parenthesis: the index just past its closing one. Its code, without strings or
    comments, is appended to `code`."""
    depth = 1
    j = i
    while j < len(src):
        c = src[j]
        if src.startswith("//", j):
            j = src.find("\n", j)
            j = len(src) if j < 0 else j
            continue
        if src.startswith("/*", j):
            end = src.find("*/", j + 2)
            j = len(src) if end < 0 else end + 2
            continue
        if c == '"' or (c == "#" and re.match(r'#+"', src[j:])):
            j = skip_string(src, j)
            code.append(" ")
            continue
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return j + 1
        code.append(c)
        j += 1
    return j


def calls(source: str) -> list[tuple[int, int, str, str]]:
    """Each `#expect(...)` / `#require(...)` in Swift source: (first line, last line, macro, its code with strings and
    comments left out)."""
    found = []
    i = 0
    while i < len(source):
        if source.startswith("//", i):
            end = source.find("\n", i)
            i = len(source) if end < 0 else end
            continue
        if source.startswith("/*", i):
            end = source.find("*/", i + 2)
            i = len(source) if end < 0 else end + 2
            continue
        if source[i] == '"' or (source[i] == "#" and re.match(r'#+"', source[i:])):
            i = skip_string(source, i)
            continue
        m = CALL.match(source, i)
        if m:
            code: list[str] = []
            end = skip_code(source, m.end(), code)
            first = source.count("\n", 0, i) + 1
            found.append((first, source.count("\n", 0, end) + 1, m.group(1), "".join(code)))
            i = end
            continue
        i += 1
    return found


def problems(files: dict[str, str], added: dict[str, set[int]]) -> list[str]:
    """`path:line: ...` for each awaited call one of whose lines was added."""
    found = []
    for path, source in sorted(files.items()):
        lines = added.get(path, set())
        for first, last, macro, code in calls(source):
            if AWAIT.search(code) and lines.intersection(range(first, last + 1)):
                found.append(f"{path}:{first}: #{macro} awaits, so if it fails Swift Testing prints "
                             f"`<not evaluated>` and the value is lost: {FIX.format(macro)}")
    return found


def default_base(env: dict[str, str]) -> str:
    """The base `check` diffs from when none is given: CI_OFFLINE_BASE when ci-offline.sh set it (the branch's merge base
    with origin/main), else HEAD's first parent, as CI reads it."""
    return env.get("CI_OFFLINE_BASE") or "HEAD^1"


def check(base: str, head: str, repo: Path | None = None) -> int:
    diff = git(["diff", "-U0", "--no-color", "--no-ext-diff", base, head, "--", "*.swift"], repo)
    added = added_lines(diff)
    files = {p: git(["show", f"{head}:{p}"], repo) for p in added}
    found = problems(files, added)
    for line in found:
        path, number, text = line.split(":", 2)
        print(f"::error file={path},line={number}::{text.strip()}")
    short = lambda rev: rev[:12] if re.fullmatch(r"[0-9a-f]{40}", rev) else rev
    print(f"{len(found)} awaited #expect/#require in {len(added)} changed Swift file(s), {short(base)}..{short(head)}")
    return 1 if found else 0


def selftest() -> int:
    failures = []

    def expect(what: str, got: list[str], want: list[str]) -> None:
        if sorted(got) != sorted(want):
            failures.append(f"{what}: got {got}, want {want}")

    old = '''import Testing
struct T {
    @Test func old() async {
        #expect(await f() == 1)
        #expect(await g(
            2
        ) == 3)
    }
}
'''
    new = '''import Testing
struct T {
    @Test func old() async {
        #expect(await f() == 1)
        #expect(await g(
            20
        ) == 3)
    }
    @Test func added() async throws {
        #expect(await mousedown(web, 40 + 12, 24 - 12) == "kept \\(word)")
        let own = await mousedown(web, 40, 24)
        #expect(own == "kept \\(word)", "got \\(await other())")
        #expect(own.hasPrefix("went"), "an await in a message is fine (\\(own))") // await here too
        let page = try #require(await load() as? String)
        #expect(try await h() == 4)
        #expect(
            await z()
                == 1
        )
        #expect(throws: E.self) { try await f() }
        #expect(#"raw " ) await"# == own)
        #expect(n == 1) /* await ( */
        #require(await ready())
        _ = page
    }
}
'''
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp)
        git(["init", "-q", "-b", "main"], repo)
        (repo / "T.swift").write_text(old)
        (repo / "Readme.md").write_text("#expect(await f())\n")
        git(["add", "."], repo)
        git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "base"], repo)
        base = git(["rev-parse", "HEAD"], repo).strip()
        (repo / "T.swift").write_text(new)
        (repo / "Readme.md").write_text("#expect(await g())\n")
        git(["add", "."], repo)
        git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "head"], repo)
        diff = git(["diff", "-U0", "--no-color", base, "HEAD", "--", "*.swift"], repo)
        added = added_lines(diff)
        expect("the added lines", sorted(added.get("T.swift", [])), [6, *range(9, 26)])
        expect("only Swift files", sorted(added), ["T.swift"])
        got = [line.split(":", 2)[1] for line in problems({"T.swift": new}, added)]
        expect("the awaited calls a change adds or edits, by first line",
               got, ["5", "10", "14", "15", "16", "23"])
        expect("an unchanged file", problems({"T.swift": new}, {"T.swift": set()}), [])
        message = problems({"T.swift": new}, added)
        if not message or FIX.format("expect") not in message[0] or FIX.format("require") not in message[2]:
            failures.append(f"the message says how to fix it: {message[:1]}")
        spans = [(a, b, m) for a, b, m, _ in calls(new)]
        if (5, 7, "expect") not in spans or (16, 19, "expect") not in spans:
            failures.append(f"a call's span is its first line to its closing parenthesis: {spans}")

        # A branch whose red commit adds an awaited #expect and whose fix comes after it, as ci-offline.sh checks it
        # before a push: the red commit is not HEAD's first parent's diff, so HEAD^1..HEAD alone never sees it (the
        # rotation lane's #1174). ci-offline.sh names the branch's merge base with origin/main in CI_OFFLINE_BASE.
        git(["checkout", "-q", "-b", "branch"], repo)
        (repo / "Red.swift").write_text("import Testing\n@Test func red() async {\n    #expect(await f() == 1)\n}\n")
        git(["add", "."], repo)
        git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "red"], repo)
        (repo / "Fix.swift").write_text("func f() async -> Int { 1 }\n")
        git(["add", "."], repo)
        git(["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "fix"], repo)
        fork = git(["merge-base", "main", "HEAD"], repo).strip()
        for what, env, want in (("ci-offline.sh's run, from the branch's merge base", {"CI_OFFLINE_BASE": fork}, 1),
                                ("CI's run, HEAD's first parent (no CI_OFFLINE_BASE)", {}, 0)):
            with contextlib.redirect_stdout(io.StringIO()):
                got = check(default_base(env), "HEAD", repo)
            if got != want:
                failures.append(f"{what}: check exits {got}, want {want} (base {default_base(env)})")
    for line in failures:
        print(f"selftest: {line}")
    print("ci-awaited-expect selftest: " + ("FAILED" if failures else "ok"))
    return 1 if failures else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    if argv and argv[0] == "check":
        opts = dict(zip(argv[1::2], argv[2::2]))
        if len(argv) % 2 == 0 or set(opts) - {"--base", "--head"}:
            print(__doc__)
            return 2
        return check(opts.get("--base", default_base(dict(os.environ))), opts.get("--head", "HEAD"))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

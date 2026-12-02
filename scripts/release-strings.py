#!/usr/bin/env python3
"""Checks that a Release build of the app has none of the test-only names of XCTest's private parts.

    python3 -I scripts/release-strings.py check <Gatefold.app>
    python3 -I scripts/release-strings.py --selftest

In UI tests the app keeps XCTest's count of open UIKit animations (Gatefold/Support/AnimationCensus.swift), and when
UIKit strands that count it puts it back by calling XCTest's private `+[XCTAnimationsIdleNotifier animationDidStop]`
(gatefold#856). All of it is `#if DEBUG` and behind the UI-test launch flag: a shipped app that named XCTest's private
classes or selectors could be rejected by App Review, and would have test code that no one runs. App's Release build
job runs `check` on the app it built; the selftest runs offline.

It reads the app's own Mach-O files (its executable, and in a Debug build the `*.debug.dylib` beside it) as `strings -a`
does: runs of 4 or more printable bytes. Swift keeps a literal of 15 bytes or fewer inline in the code, where no
string search can see it, so every name here is 16 bytes or more, and a canary that a Release build keeps
(`GatefoldOpenBook`, the launch key the Release job's launch-jump check also uses) must be seen, or a miss proves
nothing.
"""

from __future__ import annotations

import re
import sys
import tempfile
from pathlib import Path

CANARY = b"GatefoldOpenBook"
# Each name the app's test-only code uses to reach XCTest's private parts, and what it is.
FORBIDDEN = {
    "XCTAnimationsIdleNotifier": "XCTest's private class that counts open UIKit animations",
    "UIViewAnimationState": "UIKit's private delegate class that XCTest swizzles to count them",
    "animationDidStop(?!:)": "XCTest's private class method `animationDidStop`, which takes one from its count",
    "isAnimationInProgress": "XCTest's private class method that says whether its count is above none",
    "GatefoldStrandAnIdleCount": "the UI-test launch key that strands XCTest's count on purpose",
}
PRINTABLE = re.compile(rb"[\x20-\x7e]{4,}")


def binaries(app: Path) -> list[Path]:
    """The app's own Mach-O files: its executable and any dylib beside it (a Debug build's `Gatefold.debug.dylib`)."""
    found = [app / app.stem] if (app / app.stem).is_file() else []
    found += sorted(p for p in app.glob("*.dylib") if p.is_file())
    return found


def strings(path: Path) -> list[bytes]:
    return PRINTABLE.findall(path.read_bytes())


def problems(app: Path) -> list[str]:
    files = binaries(app)
    if not files:
        return [f"{app} has no executable named {app.stem}, so nothing here says what the Release app holds"]
    runs = [(f, s) for f in files for s in strings(f)]
    if not any(CANARY in s for _, s in runs):
        return [f"no {CANARY.decode()} in {', '.join(f.name for f in files)}: this check can't see the app's strings, so a miss proves nothing"]
    found = []
    for pattern, what in FORBIDDEN.items():
        regex = re.compile(pattern.encode())
        hits = sorted({f"{f.name}: {s.decode()}" for f, s in runs if regex.search(s)})
        if hits:
            found.append(f"{what} is named in the app ({'; '.join(hits[:3])}): keep it under #if DEBUG")
    return found


def check(app: Path) -> int:
    found = problems(app)
    for line in found:
        print(f"::error::{line}")
    if not found:
        print(f"None of XCTest's private names in {', '.join(f.name for f in binaries(app))}")
    return 1 if found else 0


def selftest() -> int:
    failures = []

    def app_with(root: Path, case: str, executable: bytes, dylib: bytes | None = None) -> Path:
        app = root / case / "Gatefold.app"
        app.mkdir(parents=True)
        (app / "Gatefold").write_bytes(executable)
        if dylib is not None:
            (app / "Gatefold.debug.dylib").write_bytes(dylib)
        return app

    def expect(what: str, got: list[str], want: list[str]) -> None:
        missing = [w for w in want if not any(w in g for g in got)]
        if missing or (not want and got):
            failures.append(f"{what}: got {got}, want {want or 'none'}")

    noise = b"\x00\x01\xfe" * 8
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        release = noise + CANARY + noise + b"animationDidStop:finished:" + noise
        expect("a Release app with only the canary and a public delegate selector",
               problems(app_with(root, "release", release)), [])
        dylib = noise + b"XCTAnimationsIdleNotifier" + noise + b"animationDidStop" + noise + b"UIViewAnimationState" + noise
        expect("a Debug app, whose dylib names XCTest's notifier, its stop and UIKit's state",
               problems(app_with(root, "debug", noise + CANARY + noise, dylib)),
               ["XCTest's private class that counts", "class method `animationDidStop`", "UIKit's private delegate"])
        leaked = noise + CANARY + noise + b"isAnimationInProgress" + noise + b"GatefoldStrandAnIdleCount"
        expect("a Release app with the count's test code compiled in", problems(app_with(root, "leaked", leaked)),
               ["says whether its count", "strands XCTest's count"])
        blind = noise + b"XCTAnimationsIdleNotifier" + noise
        expect("an app whose canary isn't seen", problems(app_with(root, "blind", blind)),
               ["this check can't see the app's strings"])
        empty = root / "empty" / "Gatefold.app"
        empty.mkdir(parents=True)
        expect("an app with no executable", problems(empty), ["has no executable"])
    for line in failures:
        print(f"selftest: {line}")
    print("release-strings selftest: " + ("FAILED" if failures else "ok"))
    return 1 if failures else 0


def main(argv: list[str]) -> int:
    if argv == ["--selftest"]:
        return selftest()
    if len(argv) == 2 and argv[0] == "check":
        return check(Path(argv[1]))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

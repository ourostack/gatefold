import GatefoldCore
import QuartzCore
import XCTest

/// Probe: the shelf flicked with a reader's rhythm from the moment it shows, through the web warm-up, whose turn waits
/// for the shelf's first touch, each of its pieces held until the shelf has rested a second, WebKit's process pool a
/// piece of its own; then a book opened from the shelf, no book of Reading Now open behind it, so the open is the
/// launch's first. One launch is profiled. Against the same with no warm-up at all, the first open's cost without it.
/// The app writes each tracking span (a drag and its deceleration) and each piece to `warmup.txt` beside its frame
/// log; a piece that starts inside a span or inside one of the test's drags is a failure. Focus requests made by each
/// piece are logged with their callers.
@MainActor
final class ShelfWarmupProbeUITests: XCTestCase {
    private let clock = FrameClock()
    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                        "-GatefoldDownloadAll", "YES", "-GatefoldNoWarmReaders", "YES"]
    private static let book = "gutenberg-pride-and-prejudice"

    /// A reader's flicks: down or up the shelf by a quarter of the screen at `speed` points a second, released moving,
    /// so the shelf decelerates; then `pause` seconds before the next touch, beyond the time XCTest takes to see the
    /// app idle. Short pauses re-flick as the last one ends; long ones are a look along the shelf. As many down as up.
    private static let flicks: [(down: Bool, speed: CGFloat, pause: TimeInterval)] = [
        (true, 1800, 0.2), (true, 2400, 0.2), (true, 1500, 2.0), (false, 2000, 0.3), (true, 2400, 0.2),
        (true, 1800, 3.0), (false, 2400, 0.2), (false, 1500, 0.4), (true, 2000, 1.5), (false, 1800, 0.2),
        (false, 2400, 0.2), (false, 1500, 2.5), (true, 1800, 0.3), (false, 2000, 0.3),
    ]

    func testFlickTheShelfThroughTheWarmupThenOpenABook() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        let rest = ["-GatefoldWarmIdle", "1", "-GatefoldWarmPool", "YES", "-GatefoldWarmAfterTouch", "YES"]
        let none = ["-GatefoldWebWarmup", "none"]
        // The web view waits in the window inside a box the focus system finds nothing in (`FocusQuietBox`).
        let quiet = rest + ["-GatefoldWarmQuiet", "YES"]
        // The focus update its insert asks for, run at once at rest: inside the window piece, or on main's next turn.
        let inside = rest + ["-GatefoldWarmFocusNow", "inside"]
        let after = rest + ["-GatefoldWarmFocusNow", "after"]
        _ = quiet
        let arms: [(name: String, args: [String], profiled: Bool)] = [
            ("install", rest, false), ("rest", rest, false), ("inside", inside, false), ("after", after, false),
            ("none", none, false), ("rest", rest, false), ("inside", inside, false), ("after", after, false),
            ("rest", rest, false), ("inside", inside, false), ("after", after, false),
        ]
        let app = XCUIApplication()
        let warmup = clock.directory.appendingPathComponent("warmup.txt")
        for arm in arms {
            try? FileManager.default.removeItem(at: warmup)
            app.launchArguments = base + arm.args
            app.launchEnvironment = clock.environment(profiles: arm.profiled).merging(["GATEFOLD_FOCUS_PROBE": "1"]) { $1 }
            app.launch()
            let grid = app.descendants(matching: .any)["library.grid"].firstMatch
            XCTAssertTrue(grid.waitForExistence(timeout: 30), "\(arm.name): the shelf")
            var drags: [(Double, Double)] = []
            var times: [Double]?
            if arm.profiled {
                let got = clock.profile(tail: 1) { drags = flick(app) }
                times = got.times
                for line in (got.profile ?? "").split(separator: "\n") { print("WARMPROFILE \(arm.name) | \(line)") }
            } else {
                times = clock.frames(tail: 1) { drags = flick(app) }
            }
            let lines = (try? String(contentsOf: warmup, encoding: .utf8)) ?? ""
            judge(arm.name, times: times, drags: drags, lines: lines)
            open(app, arm.name)
            print("WARMFILE \(arm.name) | " + ((try? String(contentsOf: warmup, encoding: .utf8)) ?? "")
                .split(separator: "\n").joined(separator: " ; "))
            app.terminate()
        }
    }

    /// Probe: the same flicks from the moment the shelf shows, with the app as it ships: Reading Now's books open
    /// behind the shelf (up to three, one after another) and the web warm-up runs as it does. "fresh" is a fresh
    /// install's stand-in (`-GatefoldReset`, every book downloading); "returning" launches again with those books on the
    /// device, as a reader's every launch. A profiled launch of each says what holds main.
    func testFlickTheShelfWhileReadingNowOpens() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                      "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]
        let fresh = ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"]
        let arms: [(name: String, args: [String], profiled: Bool)] = [
            ("fresh", fresh, false), ("returning", [], false), ("fresh profiled", fresh, true),
            ("returning profiled", [], true), ("fresh", fresh, false), ("returning", [], false),
        ]
        let app = XCUIApplication()
        for arm in arms {
            app.launchArguments = common + arm.args
            app.launchEnvironment = clock.environment(profiles: arm.profiled)
            app.launch()
            let grid = app.descendants(matching: .any)["library.grid"].firstMatch
            XCTAssertTrue(grid.waitForExistence(timeout: 30), "\(arm.name): the shelf")
            var drags: [(Double, Double)] = []
            var times: [Double]?
            if arm.profiled {
                let got = clock.profile(tail: 1) { drags = flick(app) }
                times = got.times
                for line in (got.profile ?? "").split(separator: "\n") { print("WARMPROFILE \(arm.name) | \(line)") }
            } else {
                times = clock.frames(tail: 1) { drags = flick(app) }
            }
            judge(arm.name, times: times, drags: drags, lines: "")
            // Every book downloaded and Reading Now's opened before the next launch, which finds them on the device.
            let cover = app.descendants(matching: .any)["book.\(Self.book)"].firstMatch
            for _ in 0..<300 where !(cover.exists && ((cover.value as? String) ?? "").contains("ready")) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            RunLoop.current.run(until: Date().addingTimeInterval(10))
            app.terminate()
        }
    }

    /// Flicks the shelf (`flicks`); each drag's media-clock span, from the press to the call's return.
    private func flick(_ app: XCUIApplication) -> [(Double, Double)] {
        var spans: [(Double, Double)] = []
        for flick in Self.flicks {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: flick.down ? 0.66 : 0.4))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: flick.down ? 0.4 : 0.66))
            let start = CACurrentMediaTime()
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: XCUIGestureVelocity(flick.speed), thenHoldForDuration: 0)
            spans.append((start, CACurrentMediaTime()))
            RunLoop.current.run(until: Date().addingTimeInterval(flick.pause))
        }
        return spans
    }

    private func judge(_ arm: String, times: [Double]?, drags: [(Double, Double)], lines: String) {
        guard let times, times.count > 1, let first = drags.first, let last = drags.last else {
            XCTFail("\(arm): no frames")
            return
        }
        let during = times.filter { $0 >= first.0 && $0 <= last.1 + 1 }
        let hitches = FrameHitches.analyze(times: during)
        var tracks: [(Double, Double)] = [], pieces: [(String, Double, Double, String)] = []
        for line in lines.split(separator: "\n") {
            let f = line.split(separator: " ").map(String.init)
            if f.first == "track", f.count >= 3, let a = Double(f[1]), let b = Double(f[2]) { tracks.append((a, b)) }
            if f.first == "piece", f.count >= 5, let a = Double(f[2]), let b = Double(f[3]) { pieces.append((f[1], a, b, f[4])) }
        }
        // Focus updates of 15 ms or more (`FocusProbe`), each said to be in motion or at rest.
        let holds = lines.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
            .filter { $0.first == "focus" && $0.count >= 3 }.compactMap { f -> String? in
                guard let at = Double(f[1]) else { return nil }
                let moving = tracks.contains { at >= $0.0 && at <= $0.1 } || drags.contains { at >= $0.0 && at <= $0.1 }
                return "\(f[2]) ms at \(String(format: "%.3f", at)) \(moving ? "in motion" : "at rest")"
            }
        print("WARMFOCUS \(arm) | \(holds.joined(separator: "; "))")
        print(String(format: "WARMSCROLL %@ | flicks %d from %.3f to %.3f | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | frames %d | spans %d",
                     arm, drags.count, first.0, last.1, hitches.longestMs, hitches.longestAt, hitches.hitchMs,
                     hitches.seconds, hitches.frames, tracks.count))
        let gaps = zip(during, during.dropFirst()).filter { $1 - $0 > 0.05 }
            .map { String(format: "%.0f@%.3f", ($1 - $0) * 1000, $0) }
        print("WARMSCROLL \(arm) | gaps over 50 ms: \(gaps.joined(separator: " "))")
        for piece in pieces {
            let inSpan = tracks.first { piece.1 >= $0.0 && piece.1 <= $0.1 }
            let inDrag = drags.first { piece.1 >= $0.0 && piece.1 <= $0.1 }
            let sinceSpan = tracks.filter { $0.1 <= piece.1 }.map { piece.1 - $0.1 }.min()
            let nextTouch = tracks.filter { $0.0 >= piece.2 }.map { $0.0 - piece.2 }.min()
            print(String(format: "WARMPIECE %@ | %@ | %.3f to %.3f, %.0f ms | focus requests %@ | %@ since the shelf moved | next touch %@ after",
                         arm, piece.0, piece.1, piece.2, (piece.2 - piece.1) * 1000, piece.3,
                         sinceSpan.map { String(format: "%.2f s", $0) } ?? "never",
                         nextTouch.map { String(format: "%.2f s", $0) } ?? "none"))
            XCTAssertNil(inSpan, "\(arm): \(piece.0) started while the shelf moved")
            XCTAssertNil(inDrag, "\(arm): \(piece.0) started during a drag")
        }
    }

    /// Opens the book from the shelf once it has been still a while, timing the open by the app's frames and its
    /// cover's lift (`reader.openLiftAfter`, from the open).
    private func open(_ app: XCUIApplication, _ arm: String) {
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        let cover = app.descendants(matching: .any)["book.\(Self.book)"].firstMatch
        for _ in 0..<6 where !(cover.exists && cover.isHittable) {
            app.descendants(matching: .any)["library.grid"].firstMatch.swipeDown()
        }
        guard cover.exists, cover.isHittable else {
            XCTFail("\(arm): \(Self.book) on the shelf")
            return
        }
        for _ in 0..<300 where !((cover.value as? String) ?? "").contains("ready") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let place = cover.frame
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let tapped = CACurrentMediaTime()
        let times = clock.frames(tail: 5) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.midX, dy: place.midY)).tap()
        }
        let lift = app.descendants(matching: .any)["reader.openLiftAfter"].firstMatch
        _ = lift.waitForExistence(timeout: 60)
        let warm = app.descendants(matching: .any)["reader.warmPage"].firstMatch
        _ = warm.waitForExistence(timeout: 30)
        guard let times, times.count > 1 else {
            XCTFail("\(arm): no frames for the open")
            return
        }
        let hitches = FrameHitches.analyze(times: times.filter { $0 >= tapped })
        let gaps = zip(times, times.dropFirst()).filter { $1 - $0 > 0.05 && $0 >= tapped }
            .map { String(format: "%.0f@%.2f", ($1 - $0) * 1000, $0 - tapped) }
        print(String(format: "WARMOPEN %@ | lift after %@ ms | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | warm page %@ | gaps over 50 ms: %@",
                     arm, (lift.value as? String) ?? "-", hitches.longestMs, hitches.longestAt, hitches.hitchMs,
                     hitches.seconds, (warm.value as? String) ?? "-", gaps.joined(separator: " ")))
    }
}

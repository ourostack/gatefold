import GatefoldCore
import QuartzCore
import XCTest

/// The shelf flicks as smoothly while Reading Now's books open behind it as with none opening: the app as it ships
/// opens up to three of them behind the shelf from the moment it shows, and he flicks the shelf in those seconds.
/// Each launch is flicked with a reader's rhythm and timed by the app's frame clock (`FrameLog`); a launch with no book
/// opening behind the shelf (`-GatefoldNoWarmReaders`) is the bar for the same launch with them.
///
/// "fresh" stands in for a fresh install (`-GatefoldReset`, every book downloading); "returning" launches again with
/// those books on the device, as a reader's every launch does, and then opens Reading Now's first book, the one
/// waiting behind the shelf.
///
/// Behind-shelf opens once held the shelf's frames for 516 to 1189 ms at a time, 3.8 to 14.4 s of hitch over the
/// flicks, while the UI-test-only checks of a page took its pictures behind the shelf (probe run 47897037247).
@MainActor
final class ShelfFlickUITests: XCTestCase {
    let clock = FrameClock()
    /// How much longer a frame may hold the shelf with books opening behind it than with none.
    static let longestOverMs = 50.0
    /// How much more hitch time the flicks may have with books opening behind it than with none.
    static let hitchOverMs = 500.0
    static let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                         "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]
    static let fresh = ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"]
    static let noWarm = ["-GatefoldNoWarmReaders", "YES"]
    /// Reading Now's first book in the fake Cloud: the first opened behind the shelf.
    static let firstWarm = "gutenberg-moby-dick"

    /// A reader's flicks: down or up the shelf by a quarter of the screen at `speed` points a second, released moving,
    /// so the shelf decelerates; then `pause` seconds before the next touch. Short pauses re-flick as the last one
    /// ends; long ones are a look along the shelf. As many down as up.
    static let flicks: [(down: Bool, speed: CGFloat, pause: TimeInterval)] = [
        (true, 1800, 0.2), (true, 2400, 0.2), (true, 1500, 2.0), (false, 2000, 0.3), (true, 2400, 0.2),
        (true, 1800, 3.0), (false, 2400, 0.2), (false, 1500, 0.4), (true, 2000, 1.5), (false, 1800, 0.2),
        (false, 2400, 0.2), (false, 1500, 2.5), (true, 1800, 0.3), (false, 2000, 0.3),
    ]

    struct Flicked {
        var longestMs: Double
        var hitchMs: Double
        var measured: Bool
    }

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    func testTheShelfFlicksAsSmoothlyWhileReadingNowOpensBehindIt() {
        let app = XCUIApplication()
        let freshBar = launchAndFlick(app, "fresh, none behind the shelf", Self.common + Self.fresh + Self.noWarm)
        let fresh = launchAndFlick(app, "fresh", Self.common + Self.fresh)
        let returning = launchAndFlick(app, "returning", Self.common, opensFirstWarm: true)
        let returningBar = launchAndFlick(app, "returning, none behind the shelf", Self.common + Self.noWarm)
        judge("fresh", fresh, against: freshBar)
        judge("returning", returning, against: returningBar)
    }

    /// Probe: each launch twice against its no-warm bar; then a book tapped from the shelf at 1, 2 and 3 s after it
    /// shows, with none opening behind it, so the tap may get the warm-up's web view before it loaded; then a profile of
    /// fresh and returning.
    func testProbeTheShelfFlicksWithAndWithoutBehindShelfPictures() {
        let app = XCUIApplication()
        var bars: [String: [Flicked]] = [:], arms: [(String, Flicked)] = []
        for round in 1...2 {
            bars["fresh", default: []].append(launchAndFlick(app, "fresh, none behind \(round)", Self.common + Self.fresh + Self.noWarm))
            arms.append(("fresh", launchAndFlick(app, "fresh \(round)", Self.common + Self.fresh)))
            arms.append(("returning", launchAndFlick(app, "returning \(round)", Self.common, opensFirstWarm: true)))
            bars["returning", default: []].append(launchAndFlick(app, "returning, none behind \(round)", Self.common + Self.noWarm))
        }
        for delay in [1.0, 2.0, 3.0, 1.0, 2.0, 3.0] { tapEarly(app, after: delay) }
        _ = launchAndFlick(app, "fresh profiled", Self.common + Self.fresh, profiled: true)
        _ = launchAndFlick(app, "returning profiled", Self.common, profiled: true)
        for (name, flicked) in arms {
            for bar in bars[name] ?? [] {
                print(String(format: "SHELFPROBE %@ | longest %.0f vs %.0f | hitch %.0f vs %.0f", name, flicked.longestMs,
                             bar.longestMs, flicked.hitchMs, bar.hitchMs))
            }
        }
    }

    /// Probe: a returning launch with no book behind the shelf, Reading Now's first book tapped `after` seconds after
    /// the shelf shows; its open timed by the app's frames, with where its web view came from (`reader.warmPage`).
    private func tapEarly(_ app: XCUIApplication, after: TimeInterval) {
        app.launchArguments = Self.common + Self.noWarm
        app.launchEnvironment = clock.environment(profiles: false)
        app.launch()
        defer { app.terminate() }
        let cover = app.descendants(matching: .any)["book.\(Self.firstWarm)"].firstMatch
        guard cover.waitForExistence(timeout: 30) else {
            XCTFail("early tap: \(Self.firstWarm) on the shelf")
            return
        }
        let shown = Date()
        let place = cover.frame
        RunLoop.current.run(until: shown.addingTimeInterval(after))
        let tapped = CACurrentMediaTime()
        let times = clock.frames(tail: 6) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.midX, dy: place.midY)).tap()
        }
        let lift = app.descendants(matching: .any)["reader.openLiftAfter"].firstMatch
        _ = lift.waitForExistence(timeout: 60)
        let warm = app.descendants(matching: .any)["reader.warmPage"].firstMatch
        _ = warm.waitForExistence(timeout: 30)
        let since = (times ?? []).filter { $0 >= tapped }
        let hitches = FrameHitches.analyze(times: since)
        let gaps = zip(since, since.dropFirst()).filter { $1 - $0 > 0.05 }
            .map { String(format: "%.0f@%.2f", ($1 - $0) * 1000, $0 - tapped) }
        print(String(format: "SHELFTAP %.0f s | lift after %@ ms | web view %@ | longest %.0f ms at %.2f s | hitch %.0f ms | gaps over 50 ms: %@",
                     after, (lift.value as? String) ?? "-",
                     (warm.value as? String) ?? "-", hitches.longestMs, hitches.longestAt, hitches.hitchMs, gaps.joined(separator: " ")))
    }

    func judge(_ arm: String, _ flicked: Flicked, against bar: Flicked) {
        guard flicked.measured, bar.measured else {
            XCTFail("\(arm): frames were logged")
            return
        }
        print(String(format: "SHELFFLICK %@ | longest %.0f ms, none behind %.0f ms, allowed %.0f | hitch %.0f ms, none behind %.0f ms, allowed %.0f",
                     arm, flicked.longestMs, bar.longestMs, bar.longestMs + Self.longestOverMs, flicked.hitchMs,
                     bar.hitchMs, bar.hitchMs + Self.hitchOverMs))
        XCTAssertLessThanOrEqual(flicked.longestMs, bar.longestMs + Self.longestOverMs,
                                 "\(arm): a frame held the shelf \(Int(flicked.longestMs)) ms with Reading Now opening behind it, \(Int(bar.longestMs)) ms with none")
        XCTAssertLessThanOrEqual(flicked.hitchMs, bar.hitchMs + Self.hitchOverMs,
                                 "\(arm): the flicks hitched \(Int(flicked.hitchMs)) ms with Reading Now opening behind them, \(Int(bar.hitchMs)) ms with none")
    }

    /// Launches with `args`, flicks the shelf from the moment it shows and times the flicks; then, so the next launch
    /// finds every book on the device, waits for the downloads and Reading Now's opens. With `opensFirstWarm`, taps
    /// Reading Now's first book once it is ready behind the shelf.
    func launchAndFlick(_ app: XCUIApplication, _ arm: String, _ args: [String], profiled: Bool = false,
                        opensFirstWarm: Bool = false) -> Flicked {
        app.launchArguments = args
        app.launchEnvironment = clock.environment(profiles: profiled)
        app.launch()
        defer { app.terminate() }
        let grid = app.descendants(matching: .any)["library.grid"].firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 30), "\(arm): the shelf")
        var drags: [(Double, Double)] = []
        var times: [Double]?
        if profiled {
            let got = clock.profile(tail: 1) { drags = flick(app) }
            times = got.times
            for line in (got.profile ?? "").split(separator: "\n") { print("SHELFPROFILE \(arm) | \(line)") }
        } else {
            times = clock.frames(tail: 1) { drags = flick(app) }
        }
        let flicked = analyze(arm, times: times, drags: drags)
        let cover = app.descendants(matching: .any)["book.\(Self.firstWarm)"].firstMatch
        for _ in 0..<300 where !(cover.exists && ((cover.value as? String) ?? "").contains("ready")) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(10))
        if opensFirstWarm { openFirstWarm(app, arm) }
        return flicked
    }

    /// Flicks the shelf (`flicks`); each drag's media-clock span, from the press to the call's return.
    func flick(_ app: XCUIApplication) -> [(Double, Double)] {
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

    /// The frames from the first press to a second after the last drag.
    func analyze(_ arm: String, times: [Double]?, drags: [(Double, Double)]) -> Flicked {
        guard let times, times.count > 1, let first = drags.first, let last = drags.last else {
            return Flicked(longestMs: 0, hitchMs: 0, measured: false)
        }
        let during = times.filter { $0 >= first.0 && $0 <= last.1 + 1 }
        let hitches = FrameHitches.analyze(times: during)
        let gaps = zip(during, during.dropFirst()).filter { $1 - $0 > 0.05 }
            .map { String(format: "%.0f@%.2f", ($1 - $0) * 1000, $0 - first.0) }
        print(String(format: "SHELFFLICK %@ | %d flicks | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | frames %d | gaps over 50 ms: %@",
                     arm, drags.count, hitches.longestMs, hitches.longestAt, hitches.hitchMs, hitches.seconds,
                     hitches.frames, gaps.joined(separator: " ")))
        return Flicked(longestMs: hitches.longestMs, hitchMs: hitches.hitchMs, measured: hitches.measured)
    }

    /// Taps Reading Now's first book, open behind the shelf, timing the open by the app's frames; the book must open.
    func openFirstWarm(_ app: XCUIApplication, _ arm: String) {
        let cover = app.descendants(matching: .any)["book.\(Self.firstWarm)"].firstMatch
        for _ in 0..<6 where !(cover.exists && cover.isHittable) {
            app.descendants(matching: .any)["library.grid"].firstMatch.swipeDown()
        }
        guard cover.exists, cover.isHittable else {
            XCTFail("\(arm): \(Self.firstWarm) on the shelf")
            return
        }
        let place = cover.frame
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let tapped = CACurrentMediaTime()
        let times = clock.frames(tail: 4) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.midX, dy: place.midY)).tap()
        }
        let page = app.descendants(matching: .any)["reader.page"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 30), "\(arm): \(Self.firstWarm) opened")
        guard let times, times.count > 1 else {
            XCTFail("\(arm): no frames for the open")
            return
        }
        let after = times.filter { $0 >= tapped }
        let hitches = FrameHitches.analyze(times: after)
        let gaps = zip(after, after.dropFirst()).filter { $1 - $0 > 0.05 }
            .map { String(format: "%.0f@%.2f", ($1 - $0) * 1000, $0 - tapped) }
        print(String(format: "SHELFOPEN %@ | %@ | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | gaps over 50 ms: %@",
                     arm, Self.firstWarm, hitches.longestMs, hitches.longestAt, hitches.hitchMs, hitches.seconds,
                     gaps.joined(separator: " ")))
    }
}

import GatefoldCore
import QuartzCore
import XCTest

/// Probe: the shelf dragged up and down through the web warm-up, held to 8 s after the first frame so the drags
/// cover it, then dragged again once it is over as the floor. Arms: the warm-up as it is, and each of its pieces held
/// until main has been out of UIKit's tracking mode a second, with WebKit's process pool made first, a piece of its
/// own; each focus update that holds main logs the requests before it. One launch is profiled.
@MainActor
final class ShelfWarmupProbeUITests: XCTestCase {
    private let clock = FrameClock()
    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldWarmAfter", "8"]

    func testScrollTheShelfThroughTheWarmup() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        let rest = ["-GatefoldWarmIdle", "1", "-GatefoldWarmPool", "YES"]
        let arms: [(name: String, args: [String], profiled: Bool)] = [
            ("rest pool", rest, false), ("rest pool", rest, false), ("rest pool", rest, false),
            ("rest pool profiled", rest, true),
        ]
        let app = XCUIApplication()
        for (i, arm) in arms.enumerated() {
            app.launchArguments = base + (i == 0 ? ["-GatefoldReset", "YES"] : []) + arm.args
            app.launchEnvironment = clock.environment(profiles: arm.profiled).merging(["GATEFOLD_FOCUS_PROBE": "1"]) { $1 }
            app.launch()
            let up = CACurrentMediaTime()
            XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 30),
                          "\(arm.name): the shelf")
            var drags = (first: 0.0, last: 0.0, count: 0)
            let through = clock.profile(tail: 1) { drags = drag(app, seconds: 14) }
            report(arm.name, "through", up: up, times: through.times, drags: drags)
            if let profile = through.profile {
                for line in profile.split(separator: "\n") { print("WARMPROFILE \(arm.name) | \(line)") }
            }
            let floor = clock.frames(tail: 1) { drags = drag(app, seconds: 6) }
            report(arm.name, "floor", up: up, times: floor, drags: drags)
            app.terminate()
        }
    }

    /// Drags the shelf up and down by its middle for `seconds`; the first and last drag's media-clock times.
    private func drag(_ app: XCUIApplication, seconds: TimeInterval) -> (first: Double, last: Double, count: Int) {
        let first = CACurrentMediaTime()
        var count = 0
        while CACurrentMediaTime() - first < seconds {
            let down = count % 2 == 0
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.72 : 0.38))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.38 : 0.72))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: 900, thenHoldForDuration: 0)
            count += 1
        }
        return (first, CACurrentMediaTime(), count)
    }

    private func report(_ arm: String, _ part: String, up: Double, times: [Double]?,
                        drags: (first: Double, last: Double, count: Int)) {
        guard let times, times.count > 1 else {
            XCTFail("\(arm) \(part): no frames")
            return
        }
        let during = times.filter { $0 >= drags.first && $0 <= drags.last + 0.5 }
        let hitches = FrameHitches.analyze(times: during)
        print(String(format: "WARMSCROLL %@ | %@ | up %.3f | drags %d from %.3f to %.3f | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | frames %d",
                     arm, part, up, drags.count, drags.first, drags.last, hitches.longestMs, hitches.longestAt,
                     hitches.hitchMs, hitches.seconds, hitches.frames))
        let gaps = zip(times, times.dropFirst()).filter { $1 - $0 > 0.034 }
            .map { String(format: "%.0f@%.3f", ($1 - $0) * 1000, $0) }
        print("WARMSCROLL \(arm) | \(part) gaps over 34 ms: \(gaps.joined(separator: " "))")
    }
}

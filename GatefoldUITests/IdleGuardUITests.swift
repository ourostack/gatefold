import XCTest

/// The guard every UI test runs as it ends (`IdleGuard`) catches an animation the app held open: one started twice
/// and stopped once, as UIKit did with the shelf's hidden navigation bar (main run 46285674021), which held every tap
/// after it for 60 s. The app holds one on purpose (`-GatefoldHoldAnAnimation`, counted by the app's ledger only, so
/// XCTest's own taps don't wait on it); the guard must name it. This test judges the file itself, so the guard's own
/// failure doesn't end it.
@MainActor
final class IdleGuardUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    override func tearDown() { app.terminate() }

    func testTheGuardNamesAnAnimationHeldOpen() {
        IdleGuard.judgedByTheTest = true
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldHoldAnAnimation", "YES",
        ]
        app.launch()
        // The ledger looks every 5 s and names an animation once it has been open 10 s: about 15 s, read every half
        // second, with room for a loaded runner.
        var verdict = IdleGuard.shared.verdictNow()
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: 120))
        for _ in 1...120 where verdict.passes || !verdict.report.contains("held XCTest's idle wait") {
            if Date() > guardEnds { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            verdict = IdleGuard.shared.verdictNow()
        }
        print("IDLE GUARD (judged by the test): \(verdict.report)")
        XCTAssertTrue(verdict.report.contains("held XCTest's idle wait") && verdict.report.contains("started 2 times, stopped 1"),
                      "the guard never named the animation held open: \(verdict.report)")
        XCTAssertFalse(verdict.passes, "the guard passed an app that held an animation open: \(verdict.report)")
    }
}

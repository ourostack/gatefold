import XCTest

/// A wait on the reader stops within seconds of the app dying, and fails saying it died. Reads of a dead app don't
/// fail: every element reads as missing, so a wait read it to its last read. On PR 2 of gatefold#1048 the app crashed
/// and MetalCurlUITests read it for 55 minutes, until its shard ran out of time (run 47644157215).
@MainActor
final class DeadAppUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        // On, so the test goes on past the wait's expected failure to time it.
        continueAfterFailure = true
        app = XCUIApplication()
    }

    override func tearDown() { app.quit() }

    /// The app ends itself 5 s after it comes to the front (`-GatefoldEndAfterSeconds`), on the shelf, while a
    /// settle waits for words the shelf never shows. Before the dead-app check the settle read on for all of its 1200
    /// reads, over 6 minutes, and failed saying the page never showed words.
    func testAWaitOnTheReaderStopsWithinSecondsOfTheAppDyingAndSaysItDied() {
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldEndAfterSeconds", "5"]
        app.launch()
        let started = Date()
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.compactDescription.contains("the app died") }
        XCTExpectFailure("the app ended itself under the wait", options: options) {
            _ = ReaderReads.settle(app, "a settle on the shelf") { print("DEADAPP \($0)") }
        }
        let took = Date().timeIntervalSince(started)
        print("DEADAPP the settle ended \(String(format: "%.1f", took)) s after the launch returned; app state \(app.state.rawValue)")
        XCTAssertEqual(app.state, .notRunning, "the app ended itself")
        // 5 s to the app's end, a read, and the 10 s the failure waits for a crash report, with room for a slow runner.
        XCTAssertLessThan(took, 45, "the wait stopped within seconds of the app dying")
    }
}

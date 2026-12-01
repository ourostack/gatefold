import XCTest

/// The launch's bar: none of Gatefold's own work holds the main thread over 100 ms in the 5 s after the first frame,
/// when he may already be scrolling the shelf (`LaunchWork`). A fresh shelf on the fake Cloud: every book's cover
/// fetched and stored, the books of Reading Now opening behind it, and the web warm-up. The app lists its own pieces
/// on `launch.ownWork` once the 5 s are over, as `longest ms|name:ms@ms after the first frame, ...`; no query runs in
/// those 5 s, since a query holds main.
@MainActor
final class LaunchHoldUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testOurOwnWorkHoldsTheShelfAtMost100msAfterLaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES",
                               "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"]
        app.relaunch()
        XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 60), "the shelf")
        Thread.sleep(forTimeInterval: 6)
        let marker = app.descendants(matching: .any)["launch.ownWork"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 30), "our own work after the first frame, listed")
        let told = marker.value as? String ?? ""
        let longest = told.split(separator: "|").first.flatMap { Int($0) }
        XCTAssertNotNil(longest, "the marker's value: \(told)")
        XCTAssertLessThanOrEqual(longest ?? .max, 100, "our own work held main over 100 ms after the first frame: \(told)")
        app.quit()
    }
}

import XCTest

/// Probe: cold launches to the shelf, one fresh (every cover fetched) and four onto stored covers, nothing read from
/// the app for 10 s after each, so the app's log lines (each hold's main CPU time, the cover board's first draw, the
/// launch's CPU time to its first frame) are the launch's own.
@MainActor
final class ColdLaunchProbeUITests: XCTestCase {
    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]

    func testColdLaunchesToTheShelf() {
        let app = XCUIApplication()
        for launch in 0..<5 {
            app.launchArguments = base + (launch == 0 ? ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"] : [])
            app.launch()
            print("COLDLAUNCH launch \(launch) up")
            Thread.sleep(forTimeInterval: 10)
            XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 30), "launch \(launch): the shelf")
            app.terminate()
            Thread.sleep(forTimeInterval: 2)
        }
    }
}

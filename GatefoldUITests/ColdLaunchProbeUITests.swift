import XCTest

/// Probe: cold launches to the shelf, one fresh (every cover fetched) and five onto stored covers, the last three profiled, nothing read from
/// the app for 10 s after each, so the app's log lines (each hold's main CPU time, the cover board's first draw, the
/// launch's CPU time to its first frame) are the launch's own.
@MainActor
final class ColdLaunchProbeUITests: XCTestCase {
    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]

    func testColdLaunchesToTheShelf() {
        let app = XCUIApplication()
        for launch in 0..<6 {
            app.launchArguments = base + (launch == 0 ? ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"] : [])
                + (launch >= 3 ? ["-GatefoldLaunchProfile", "YES"] : [])
            app.launchEnvironment = launch >= 3 ? ["GATEFOLD_COLD_PROBE": "1"] : [:]
            app.launch()
            print("COLDLAUNCH launch \(launch) up")
            // A profiled launch symbolicates its samples after its 5 s window: give it time to log them.
            Thread.sleep(forTimeInterval: launch >= 3 ? 45 : 10)
            XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 30), "launch \(launch): the shelf")
            app.terminate()
            Thread.sleep(forTimeInterval: 2)
        }
    }
}

import XCTest

/// A warm relaunch decodes no cover on the main thread. The shelf's covers are saved JPEGs; read as
/// `UIImage(contentsOfFile:)` they are decoded on main by RenderBox as the shelf first draws them, 181 s of main held
/// over 94 holds of 1 s or more in 7 main runs (the jank rank's covers). The app profiles main from launch until 5 s
/// after the first frame (`-GatefoldLaunchProfile`) and says on `launch.mainDecode` how long of it ran in a JPEG decode,
/// as `ms|samples N|first <frames>|covers C`.
@MainActor
final class WarmLaunchCoversUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testAWarmRelaunchDecodesNoCoverOnMain() throws {
        let app = XCUIApplication()
        let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                      "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]
        // A fresh shelf fetches and saves every book's cover; its launch window closing means they are in.
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"]
        app.relaunch()
        XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 60), "the shelf")
        XCTAssertTrue(app.descendants(matching: .any)["launch.ownWork"].firstMatch.waitForExistence(timeout: 60),
                      "the first launch's window closed")
        app.quit()

        // The warm relaunch reads the saved covers from disk.
        app.launchArguments = common + ["-GatefoldLaunchProfile", "YES"]
        app.relaunch()
        XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 60), "the shelf")
        let marker = app.descendants(matching: .any)["launch.mainDecode"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 60), "main's decode time, told")
        let told = marker.value as? String ?? ""
        // Printed as well: CI's log withholds an assertion's text.
        print("WARMCOVERS \(told)")
        let fields = told.components(separatedBy: "|")
        XCTAssertEqual(fields.count, 4, "the marker's value: \(told)")
        let ms = Int(fields.first ?? "") ?? -1
        let covers = Int(fields.last?.replacingOccurrences(of: "covers ", with: "") ?? "") ?? 0
        XCTAssertGreaterThan(covers, 0, "the warm shelf shows its saved covers: \(told)")
        XCTAssertEqual(ms, 0, "main decoded a JPEG between launch and 5 s after the first frame: \(told)")
        app.quit()
    }
}

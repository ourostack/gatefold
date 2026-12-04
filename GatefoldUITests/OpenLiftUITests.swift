import XCTest

/// The open's cover lifts onto the page, never onto paper. On CI's iPad every cover page's lift on main came while a
/// restore still hid the reader's view: the screen showed paper and the loading sign for 0.5 to 3 s before the page
/// (gatefold#964, probe runs 47183900296 and 47224568536, verify 47231344798). Only the forced lift at the cover's cap
/// may lift onto a hidden page, as its last resort.
@MainActor
final class OpenLiftUITests: XCTestCase {
    func testTheOpeningCoverLiftsOntoThePage() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        var lifts: [String] = []
        for _ in 0..<3 {
            let app = XCUIApplication()
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
                "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldTheme", "vellum",
            ]
            app.launch()
            let lift = app.descendants(matching: .any)["reader.openLift"]
            XCTAssertTrue(lift.waitForExistence(timeout: 90), "the open's cover lifts")
            lifts.append(lift.value as? String ?? "")
            app.terminate()
        }
        print("OPENLIFT lifts: \(lifts)")
        let wrong = lifts.filter { $0.hasPrefix("onto a hidden page") && !$0.hasSuffix("forced") }
        XCTAssertEqual(wrong, [], "an unforced lift came onto a page a restore still hid; lifts: \(lifts)")
        XCTAssertTrue(lifts.contains { !$0.hasSuffix("forced") }, "at least one lift wasn't forced at the cap, so the check means something; lifts: \(lifts)")
    }
}

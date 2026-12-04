import XCTest

/// The open's cover lifts onto the page, never onto paper. On CI's iPad every cover page's lift on main came while a
/// restore still hid the reader's view: the screen showed paper and the loading sign for 0.5 to 3 s before the page
/// (gatefold#964, probe runs 47183900296 and 47224568536, verify 47231344798). A cover page is a picture (an SVG
/// `<image>` in Project Gutenberg's books), which the page's ready answer once didn't wait for. Read from the screen's
/// copy as the cover lifts (`checkLiftedPage`). Only the forced lift at the cover's cap may lift onto a page not shown
/// yet, as its last resort.
@MainActor
final class OpenLiftUITests: XCTestCase {
    /// Held sideways, the iPad lays the book out upright first, then turns: a restore runs under the opening cover.
    func testTheOpeningCoverLiftsOntoThePage() throws {
        try checkLifts(.landscapeLeft)
    }

    /// Upright, no restore runs: the cover lifts as soon as the page says it is ready, so the ready answer alone must
    /// cover the cover page's picture.
    func testTheOpeningCoverLiftsOntoTheCoverPageUpright() throws {
        try checkLifts(.portrait, opens: 18)
    }

    private func checkLifts(_ orientation: UIDeviceOrientation, opens: Int = 3) throws {
        XCUIDevice.shared.orientation = orientation
        var lifts: [String] = []
        for _ in 0..<opens {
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
        print("OPENLIFT \(orientation == .portrait ? "upright" : "sideways") lifts: \(lifts)")
        let wrong = lifts.filter { !$0.hasPrefix("onto the page") && !$0.hasSuffix("forced") }
        XCTAssertEqual(wrong, [], "an unforced lift came onto a page not shown yet; lifts: \(lifts)")
        XCTAssertTrue(lifts.contains { !$0.hasSuffix("forced") }, "at least one lift wasn't forced at the cap, so the check means something; lifts: \(lifts)")
    }
}

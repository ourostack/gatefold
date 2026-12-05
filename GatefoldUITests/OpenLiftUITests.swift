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
        try checkLifts(.portrait)
    }

    /// The cover's last resort, at its real 11.5 s cap (no `-GatefoldCoverCap`): a page that answers none of the app's
    /// scripts (`-GatefoldStallOpenScripts`, 2400 looks, at least 120 s) still shows, forced, well before it answers.
    /// The open's own reveal is held (`-GatefoldHoldOpenReveal`): the page still answered its ready ask, and on main's
    /// run 47324622017 its load at 9.4 s lifted the cover unforced before the cap.
    /// The two tests above move the cap to 40 s to judge the lift the page's ready answer makes, so this one keeps the
    /// cap path itself covered: the cap must fire within 15 s of the open, measured by the app.
    func testTheOpeningCoverLiftsAtItsCapWhenThePageNeverAnswers() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldTheme", "vellum",
            "-GatefoldStallOpenScripts", "2400", "-GatefoldHoldOpenReveal", "YES",
        ]
        let launched = Date()
        app.launch()
        let lift = app.descendants(matching: .any)["reader.openLift"]
        // 90 s is inside the stall's 120 s at the least, so a lift seen here came while the page answered nothing.
        XCTAssertTrue(lift.waitForExistence(timeout: 90), "the open's cover lifts though the page never answers")
        let value = lift.value as? String ?? ""
        // Both measured by the app from the open (`ReaderModel.openedAt`): when the cap fired, and when the cover lifted.
        func ms(_ id: String) -> Int? {
            let marker = app.descendants(matching: .any)[id]
            return marker.exists ? Int(marker.value as? String ?? "") : nil
        }
        let fired = ms("reader.coverCapFired"), lifted = ms("reader.openLiftAfter")
        print("OPENLIFT at the cap: \(value); the cap fired \(fired.map(String.init) ?? "never") ms after the open, the cover "
              + "lifted \(lifted.map(String.init) ?? "unread") ms after it, \(Int(Date().timeIntervalSince(launched))) s after launch")
        XCTAssertTrue(value.hasSuffix(", forced"), "the lift was forced at the cover's cap; lift: \(value)")
        // The cap is 11.5 s; 15 s is its slack on CI's runner, so a cap that broke and fired at 60 s, or not at all, fails.
        XCTAssertLessThanOrEqual(fired ?? .max, 15_000, "the cover's cap fired near its 11.5 s; fired: \(fired.map(String.init) ?? "never")")
        app.terminate()
    }

    private func checkLifts(_ orientation: UIDeviceOrientation) throws {
        XCUIDevice.shared.orientation = orientation
        let side = orientation == .portrait ? "upright" : "sideways"
        // CI's runner can hold an open's chapter request 6 to 9.5 s before it reaches the server (gatefold#94), which
        // put the first page right at the cover's 11.5 s cap: on main's run 47290292264 all three upright opens were
        // forced (requests held 7.2, 9.5 and 8.7 s), so the check below checked nothing. The cap is 40 s here, and
        // opens go on until two lifts come unforced, at most six; every lift is checked, so more opens only check more.
        var lifts: [String] = [], waits: [String] = []
        func unforced() -> Int { lifts.filter { !$0.hasSuffix("forced") }.count }
        while lifts.count < Self.opens, unforced() < Self.unforcedNeeded {
            let app = XCUIApplication()
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
                "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldTheme", "vellum",
                // The lift under test is the one the page's ready answer makes; at the cover's 11.5 s cap CI's
                // request waits forced 5 of 6 upright opens (verify run 47300974360), so the cap is moved past them.
                "-GatefoldCoverCap", "40",
            ]
            app.launch()
            let lift = app.descendants(matching: .any)["reader.openLift"]
            XCTAssertTrue(lift.waitForExistence(timeout: 90), "the open's cover lifts")
            let value = lift.value as? String ?? ""
            lifts.append(value)
            // A forced lift's request may reach the server only after the cap: its wait is read once it has.
            let requests = app.descendants(matching: .any)["reader.requestWaits"]
            _ = requests.waitForExistence(timeout: value.hasSuffix("forced") ? 15 : 2)
            waits.append(requests.exists ? "[\(requests.value as? String ?? "")] ms" : "not at the server")
            app.terminate()
        }
        print("OPENLIFT \(side) lifts: \(lifts); request waits: \(waits)")
        let wrong = lifts.filter { !$0.hasPrefix("onto the page") && !$0.hasSuffix("forced") }
        XCTAssertEqual(wrong, [], "an unforced lift came onto a page not shown yet; lifts: \(lifts)")
        guard unforced() >= Self.unforcedNeeded else {
            // Counted: grep `OPENLIFT too slow to judge` in the shard's ui.log.
            let why = "OPENLIFT too slow to judge (gatefold#94): \(side), \(unforced()) of \(lifts.count) lifts unforced, "
                + "\(Self.unforcedNeeded) needed; the page's requests waited \(waits.joined(separator: "; ")) before they reached the server"
            print(why)
            throw XCTSkip(why)
        }
    }

    /// Unforced lifts needed for the check to mean something, and the most opens tried for them.
    private static let unforcedNeeded = 2
    private static let opens = 6
}

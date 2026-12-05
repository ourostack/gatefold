import XCTest
import UIKit

/// A page that stops answering its scripts while its layout is redone is built again, and reading goes on (gatefold#1037).
/// On main's iPad the switch to Scroll ran past the 12 s watchdog, which started its reflow again; the restart's first
/// script never came back, and the reader sat silent under it for 7 minutes with the reflow unsettled. The page here
/// stops answering once the watchdog first starts a reflow again (`-GatefoldMutePageOnRestart`), as a page whose web
/// content process was suspended, behind a reflow held past the watchdog (`-GatefoldStallReflow`). Every wait is a
/// count of reads, never seconds.
@MainActor
final class PageStoppedAnsweringUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // On its side, as on main's iPad: a spread, whose switch to Scroll reflows the book.
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Words with every run of white space made one space, so a line break laid out differently doesn't tell them apart.
    private func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The place on screen, as file and progression (`reader.shownPlace`), or nil before there is one.
    private func shownPlace() -> (file: String, progression: Double)? {
        let probe = el("reader.shownPlace")
        guard probe.exists else { return nil }
        let parts = ((probe.value as? String) ?? "").split(separator: "@")
        guard parts.count == 2, let p = Double(parts[1]) else { return nil }
        return (String(parts[0]), p)
    }

    /// The words that open the page: a spread's right page can still be drawing when it is read.
    private func opening(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ")
    }

    func testTheSwitchToScrollSettlesWhenItsPageStopsAnswering() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
            "-GatefoldStallReflow", "YES", "-GatefoldMutePageOnRestart", "YES",
        ]
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("MUTE \($0)") }, "the book opened")
        let first = ReaderReads.settle(app, "the opened page") { print("MUTE \($0)") }.words
        XCTAssertFalse(first.isEmpty, "the opened page shows words")
        let placeBefore = shownPlace()
        print("MUTE his place before the switch: \(placeBefore.map { "\($0.file)@\($0.progression)" } ?? "none")")

        // The controls: a tap may meet a page that brought them up already, and then a tap puts them away. Up to three
        // taps, each looked for.
        let contents = app.buttons["reader.contents"]
        var taps = 0
        while !contents.waitForExistence(timeout: 5), taps < 3 {
            taps += 1
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(contents.exists, "a tap brings up the controls")
        el("reader.appearance").tap()
        let turnStyle = el("appearance.pageTurn")
        XCTAssertTrue(turnStyle.waitForExistence(timeout: 5), "the appearance sheet offers the page turn")
        turnStyle.tap()
        let scroll = app.buttons["Scroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5), "the page turn menu offers Scroll")
        let reflowBefore = ReaderReads.reflowNumber(app)
        scroll.tap()
        let close = app.buttons["appearance.close"].exists ? app.buttons["appearance.close"] : app.buttons["appearance.back"]
        if close.exists { close.tap() } else { el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap() }

        // The switch's reflow is held past the watchdog, which starts it again; the page then stops answering. It settles
        // only on a page built again.
        XCTAssertNotNil(ReaderReads.reflowSettled(app, since: reflowBefore, "the switch to Scroll") { print("MUTE \($0)") },
                        "the switch to Scroll's reflow (newer than \(reflowBefore)) settled though its page stopped answering")
        let mute = (el("reader.pageMute").value as? String) ?? "never muted"
        XCTAssertEqual(mute, "left", "the page that stopped answering left the reader")

        // The page built again is at his place: the words that opened his page before the switch are on it, in the same
        // file, near where it was.
        let before = ReaderReads.settle(app, "the page after the switch") { print("MUTE \($0)") }.words
        let lead = flat(first).split(separator: " ").prefix(5).joined(separator: " ")
        XCTAssertTrue(flat(before).contains(lead), "the page built again doesn't show his words \"\(lead)\": it shows \"\(opening(before))\"")
        let placeAfter = shownPlace()
        print("MUTE his place after the switch: \(placeAfter.map { "\($0.file)@\($0.progression)" } ?? "none")")
        XCTAssertEqual(placeAfter?.file, placeBefore?.file, "the page built again is in another file")

        // His swipes scroll the page that took its place.
        let page = el("reader.page")
        for _ in 0..<6 { page.swipeUp(velocity: .fast) }
        let scrolled = ReaderReads.settle(app, "the page after his swipes") { print("MUTE \($0)") }.words
        XCTAssertNotEqual(opening(scrolled), opening(before), "his swipes scrolled the page built again")
    }
}

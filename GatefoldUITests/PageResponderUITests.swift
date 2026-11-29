import XCTest

/// What rides on the page's web view being first responder, and on touches reaching it, through page turns: the
/// hardware keyboard turns pages before, during and after a move; a long press selects words right after a turn; and
/// VoiceOver reaches the page's words after one. Readium shut the page's touches off while it moved, which took first
/// responder from the web view and handed it back, at a cost of 788 ms of main's time over six turns on CI's iPad
/// (gatefold probe run 46300124329); ourostack/swift-toolkit#9 shuts touches out by hit-testing instead. Judged in
/// the app's own reports and in reads, never in seconds.
@MainActor
final class PageResponderUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { continueAfterFailure = false }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Reads until `done`, at least 0.1 s apart, bounded by `HangGuard`.
    @discardableResult
    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 0..<reads {
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    /// The turns that have landed, from the app's report (`reader.turnPlacement`: "landed N …").
    private func landed() -> Int {
        let words = el("reader.turnPlacement").label.split(separator: " ")
        return words.first == "landed" && words.count > 1 ? Int(words[1]) ?? 0 : 0
    }

    private func isTurning() -> Bool { (el("reader.turning").value as? String) == "1" }

    /// Waits for a turn begun after `before` landings to land and the page to settle.
    private func lands(after before: Int, _ what: String) {
        XCTAssertTrue(readsUntil(reads: 300) { landed() > before && !isTurning() }, "\(what): landed \(landed()), had \(before)")
        _ = ReaderReads.settle(app, what, say: { print("RESPONDER \($0)") })
    }

    private func openBook() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldForcePosture", "single",
        ]
        app.launch()
        XCTAssertTrue(readsUntil(reads: 600) { (el("reader.pageReady").value as? String) == "1" }, "the page came up")
        // A first open lands on the cover picture: turn on to words, so there is text to select and read.
        var turns = 0
        while app.readerVisibleText.isEmpty, turns < 4 {
            let before = landed()
            app.typeKey(.rightArrow, modifierFlags: [])
            turns += 1
            lands(after: before, "past the cover, turn \(turns)")
        }
        XCTAssertFalse(app.readerVisibleText.isEmpty, "words on the page after \(turns) turns")
    }

    func testThePageAnswersKeysSelectionAndVoiceOverThroughTurns() throws {
        openBook()

        // Keys before a move: the arrow turns.
        var before = landed()
        app.typeKey(.rightArrow, modifierFlags: [])
        lands(after: before, "an arrow on a still page")

        // Keys during a move: a second arrow pressed as the first turn moves. Whether it turns again is the turn
        // gate's call; what matters is that the keys still turn once the move has ended.
        before = landed()
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        lands(after: before, "two arrows, the second during the move")

        // Keys after a move: space turns, then an arrow turns back.
        before = landed()
        app.typeKey(.space, modifierFlags: [])
        lands(after: before, "space after a move")
        before = landed()
        app.typeKey(.leftArrow, modifierFlags: [])
        lands(after: before, "an arrow back after a move")

        // VoiceOver after a turn: the page's words are in the accessibility tree.
        before = landed()
        app.typeKey(.rightArrow, modifierFlags: [])
        lands(after: before, "a turn before VoiceOver looks")
        let words = app.webViews.staticTexts.matching(NSPredicate(format: "label != ''"))
        XCTAssertTrue(readsUntil(reads: 100) { words.count > 0 }, "VoiceOver reaches words on the page after a turn")

        // A long press right after a turn selects a word and offers Highlight.
        before = landed()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(readsUntil(reads: 300) { landed() > before && !isTurning() }, "the turn before the long press lands")
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).press(forDuration: 1.2)
        let offered = readsUntil(reads: 100) { app.menuItems["Highlight"].exists || app.buttons["Highlight"].exists }
        XCTAssertTrue(offered, "a long press right after a turn offers Highlight")
    }
}

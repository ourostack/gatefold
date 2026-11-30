import XCTest

/// A turn zone's tap is caught before WebKit's own tap, which made the page's web view first responder on every tap's
/// turn (590 ms of main's time over six turns on CI's iPad, gatefold probe run 46350457539). The page keeps what is its
/// own: a link the finger lands on in a turn zone opens, a long press in a turn zone selects, and a tap on a
/// selection lets it go. Judged in the app's reports (`reader.turnZoneTaps`, `reader.turnPlacement`) and in reads,
/// never in seconds. VoiceOver's activation is no touch a test can make; the catch stands aside whenever VoiceOver
/// runs (`TurnZoneCatchTests.voiceOverKeepsEveryTap`).
@MainActor
final class TurnZoneTapUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { continueAfterFailure = false }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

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

    private func landed() -> Int {
        let words = el("reader.turnPlacement").label.split(separator: " ")
        return words.first == "landed" && words.count > 1 ? Int(words[1]) ?? 0 : 0
    }

    private func isTurning() -> Bool { (el("reader.turning").value as? String) == "1" }

    /// "caught <n> page <n> followed <n>", as numbers.
    private func counts() -> (caught: Int, page: Int, followed: Int) {
        let words = el("reader.turnZoneTaps").label.split(separator: " ")
        func n(_ name: String) -> Int { words.firstIndex(of: Substring(name)).flatMap { $0 + 1 < words.count ? Int(words[$0 + 1]) : nil } ?? 0 }
        return (n("caught"), n("page"), n("followed"))
    }

    private func say(_ s: String) { print("TURNZONE \(s)") }

    private func settle(_ what: String) { _ = ReaderReads.settle(app, what, say: say) }

    private func openBook() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldForcePosture", "single",
        ]
        app.launch()
        XCTAssertTrue(readsUntil(reads: 600) { (el("reader.pageReady").value as? String) == "1" }, "the page came up")
        // A first open lands on the cover picture, which has no words to settle on: tap on to words (each test
        // counts its own taps from where it starts).
        var turns = 0
        while app.readerVisibleText.isEmpty, turns < 4 {
            turns += 1
            let (frame, edge) = page()
            let before = landed()
            at(frame.maxX - edge / 2, frame.midY).tap()
            XCTAssertTrue(readsUntil(reads: 300) { landed() > before && !isTurning() }, "past the cover, turn \(turns)")
        }
        settle("the first page of words")
    }

    /// The page's frame in the window, and its turn zone's width (`TapZones`, a single page: a quarter, at most 88 pt).
    private func page() -> (frame: CGRect, edge: CGFloat) {
        let frame = el("reader.page").frame
        return (frame, min(88, frame.width * 0.25))
    }

    /// A point in the window, as the app's coordinate.
    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        let window = app.windows.firstMatch.frame
        return app.coordinate(withNormalizedOffset: CGVector(dx: x / window.width, dy: y / window.height))
    }

    /// Taps the forward zone and waits for its one turn.
    private func tapTurns(_ what: String, back: Bool = false) {
        let (frame, edge) = page()
        let before = landed()
        at(back ? frame.minX + edge / 2 : frame.maxX - edge / 2, frame.midY).tap()
        XCTAssertTrue(readsUntil(reads: 300) { landed() > before && !isTurning() }, "\(what): landed \(landed()), had \(before)")
        settle(what)
        XCTAssertEqual(landed(), before + 1, "\(what): one tap, one turn")
    }

    /// Every tap in a turn zone turns once, caught before WebKit's tap; what the catch let the page keep is counted
    /// too, so every tap is accounted for.
    func testATurnZoneTapTurnsOnceAndIsCaught() {
        openBook()
        let start = counts()
        for i in 1...4 { tapTurns("forward tap \(i)") }
        tapTurns("back tap", back: true)
        let end = counts()
        say("counts \(start) -> \(end)")
        XCTAssertEqual(end.caught - start.caught + end.page - start.page, 5, "every turn-zone tap is caught or left to the page")
        XCTAssertGreaterThanOrEqual(end.caught - start.caught, 3, "most turn-zone taps are caught before WebKit's tap")
    }

    /// A link the finger lands on in a turn zone opens: the front matter's links run to the page's edge.
    func testALinkInATurnZoneStillOpens() {
        openBook()
        var turns = 0
        while (el("reader.turnZoneTaps").value as? String ?? "").isEmpty, turns < 16 {
            turns += 1
            tapTurns("looking for a link in a turn zone, turn \(turns)")
        }
        let spot = (el("reader.turnZoneTaps").value as? String ?? "").split(separator: " ").compactMap { Double($0) }
        say("link at \(spot) after \(turns) turns")
        XCTAssertEqual(spot.count, 2, "a page with a link in a turn zone within \(turns) turns")
        guard spot.count == 2 else { return }
        let before = counts()
        let turnsBefore = landed()
        app.coordinate(withNormalizedOffset: CGVector(dx: spot[0], dy: spot[1])).tap()
        XCTAssertTrue(readsUntil(reads: 100) { counts().followed > before.followed }, "the link opened: \(counts())")
        settle("after the link")
        XCTAssertEqual(counts().caught, before.caught, "the link's tap wasn't caught")
        XCTAssertEqual(landed(), turnsBefore, "the link's tap turned no page")
    }

    /// A long press in a turn zone selects words and offers Highlight, and a tap on the selection there lets it go
    /// without turning.
    func testALongPressInATurnZoneSelectsAndATapLetsItGo() {
        openBook()
        let (frame, edge) = page()
        let before = counts()
        // Just inside the zone, where the text's lines still run.
        let x = frame.maxX - edge + 12
        var selected = false
        for y in [0.45, 0.55, 0.35, 0.65] where !selected {
            at(x, frame.minY + frame.height * y).press(forDuration: 1.2)
            selected = readsUntil(reads: 100) { highlightOffered() }
            say("long press at y \(y): Highlight offered \(selected)")
        }
        XCTAssertTrue(selected, "a long press in the turn zone offers Highlight")
        XCTAssertEqual(counts().caught, before.caught, "a long press is no caught tap")
        let turnsBefore = landed()
        at(frame.maxX - edge / 2, frame.minY + frame.height * 0.8).tap()
        XCTAssertTrue(readsUntil(reads: 100) { !highlightOffered() }, "a tap in the turn zone lets the selection go")
        settle("after letting the selection go")
        XCTAssertEqual(landed(), turnsBefore, "the tap that let the selection go turned no page")
        XCTAssertEqual(counts().caught, before.caught, "the selection's tap went to the page")
        // And the next turn-zone tap turns again.
        tapTurns("a tap after the selection")
    }

    private func highlightOffered() -> Bool { app.menuItems["Highlight"].exists || app.buttons["Highlight"].exists }
}

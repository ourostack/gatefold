import XCTest

/// A turn zone's tap is caught before WebKit's own tap, which made the page's web view first responder on every tap's
/// turn (590 ms of main's time over six turns on CI's iPad, gatefold probe run 46350457539). The page keeps what is its
/// own: a link or a highlight the finger lands on in a turn zone opens, a long press in a turn zone selects, and a tap on a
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
            if AppGone.ended(app, "readsUntil") { return false }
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

    /// The taps `openBook` made past the cover while a turn was under way, which turn nothing.
    private var tapsMidTurn = 0

    private func openBook(_ book: String = "gutenberg-pride-and-prejudice", _ extra: [String] = []) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", book, "-GatefoldForcePosture", "single",
        ] + extra
        app.launch()
        // Looked for before its value is read: the reader can still be opening at the first look (a slow launch, or a
        // download), and reading `value` on a probe that isn't there fails the test at once (main run 46525758732).
        XCTAssertTrue(readsUntil(reads: 600) { el("reader.pageReady").exists && (el("reader.pageReady").value as? String) == "1" },
                      "the page came up")
        // A first open lands on the cover picture, which has no words to settle on: tap on to words (each test
        // counts its own taps from where it starts). A page forced ready under a slow open can still be under the
        // open's cover, which takes the tap (probe run 46374261961), so a tap that turns nothing is made again. A tap
        // whose turn begins is waited out as long as the turn's own wait for a chapter still loading, then the next
        // tap is made: a tap during the turn turns nothing, and six of them gave up on one slow chapter (gatefold#784).
        tapsMidTurn = 0
        var taps = 0
        while app.readerVisibleText.isEmpty, taps < 6 {
            taps += 1
            let (frame, edge) = page()
            let before = landed()
            if isTurning() { tapsMidTurn += 1 }
            at(frame.maxX - edge / 2, frame.midY).tap()
            if readsUntil(reads: 150, { landed() > before || isTurning() }) {
                readsUntil(reads: ReaderReads.turnLandReads) { landed() > before && !isTurning() }
            }
        }
        XCTAssertFalse(app.readerVisibleText.isEmpty, "past the cover in \(taps) taps")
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

    /// The way past the cover waits out a turn into a chapter still loading, as long as the turn's own allowance
    /// (`ReaderHostController.loadingLooks`), and taps again only once it has landed, never while it is under way.
    /// On CI's simulator a new chapter's page process can take most of a minute to start (gatefold#94), and a run
    /// tapped three more times through one such turn and gave up (gatefold#784). Here that turn's chapter is held
    /// loading for about 1100 of its 1200 looks.
    func testTheWayPastTheCoverWaitsOutASlowChapter() {
        openBook("gutenberg-pride-and-prejudice", ["-GatefoldHoldFirstTurnLoad", "2200"])
        say("past the cover in \(landed()) turns, \(tapsMidTurn) taps while one was under way")
        XCTAssertEqual(tapsMidTurn, 0, "no tap past the cover was made while a turn was under way")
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

    /// A link the finger lands on in a turn zone opens, and turns no page. On the Duo's page a line runs 60 pt into
    /// each turn zone; Alice's contents, its type a size up so the table fills the line, put a chapter's link there.
    /// The iPad's page keeps 9.65% of its width as margin, 87 pt, against an 88 pt zone, so no link reaches one.
    func testALinkInATurnZoneStillOpens() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad's text ends at its turn zones (PageMargins.share)")
        // Every book downloads for 6 s, one after another, and Alice is fifth: the reader comes up some 30 s in, well
        // after the first look for its page. On main run 46525758732 a slow launch left the reader still opening at
        // that look, and the test failed reading a probe that wasn't there yet.
        openBook("gutenberg-alice-in-wonderland", ["-GatefoldFontScale", "1.4", "-GatefoldDownloadSeconds", "6"])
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

    /// A highlight the finger lands on in a turn zone opens its card, and turns no page: the hit map has the
    /// highlight's box, so the catch leaves the tap to the page. On the Duo's page a line runs 60 pt into each turn
    /// zone, so a word pressed well inside the zone is highlighted there; the iPad's text ends at its turn zones.
    func testAHighlightInATurnZoneStillOpens() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad's text ends at its turn zones (PageMargins.share)")
        openBook()
        let (frame, edge) = page()
        let zone = frame.maxX - edge
        // Well inside the zone, where the Duo's lines still run, so the pressed word sits in it.
        let x = zone + 24
        var selected = false
        for y in [0.45, 0.55, 0.35, 0.65] where !selected {
            at(x, frame.minY + frame.height * y).press(forDuration: 1.2)
            selected = readsUntil(reads: 100) { highlightOffered() }
            say("long press at y \(y): Highlight offered \(selected)")
        }
        XCTAssertTrue(selected, "a long press in the turn zone offers Highlight")
        (app.menuItems["Highlight"].exists ? app.menuItems["Highlight"] : app.buttons["Highlight"]).tap()
        settle("after highlighting")
        // The new highlight's box, in window points, once it is drawn (`reader.highlights`, measured 800 ms on).
        var box: [Double] = []
        XCTAssertTrue(readsUntil(reads: 200) {
            box = (el("reader.highlights").value as? String ?? "").split(separator: ";")
                .first { $0.hasPrefix("hereBox=") }
                .map { $0.dropFirst("hereBox=".count).split(separator: ",").compactMap { Double($0) } } ?? []
            return box.count == 4
        }, "the new highlight is drawn: \(el("reader.highlights").value as? String ?? "")")
        say("highlight box \(box), turn zone from x \(zone)")
        // A spot on the highlight, a few points inside it and inside the zone.
        let tapX = max(box[0] + 3, zone + 3)
        XCTAssertLessThan(tapX, box[2] - 3, "the highlight reaches into the turn zone")
        let before = counts()
        let turnsBefore = landed()
        at(tapX, (box[1] + box[3]) / 2).tap()
        let card = el("highlight.provenance")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "tapping the highlight in the turn zone opens its card: \(counts())")
        // "Highlighted here · just now" for its first minute; a loaded Duo can take longer than that to get here.
        XCTAssertTrue(card.label.hasPrefix("Highlighted here · "), "the highlight's own card: \(card.label)")
        settle("after the highlight's card")
        XCTAssertEqual(counts().caught, before.caught, "the highlight's tap wasn't caught")
        XCTAssertEqual(counts().page, before.page + 1, "the catch saw the tap in its zone and left it to the page")
        XCTAssertEqual(landed(), turnsBefore, "the highlight's tap turned no page")
    }

    private func highlightOffered() -> Bool { app.menuItems["Highlight"].exists || app.buttons["Highlight"].exists }
}

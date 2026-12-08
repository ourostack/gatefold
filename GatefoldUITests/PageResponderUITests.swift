import XCTest

/// What rides on first responder, and on touches reaching the page, through page turns: the hardware keyboard turns
/// pages from the open, before, during and after a move and after a tap's turn, each key once; a long press selects
/// words right after a turn, and a selection's keys and his typing are left alone; and VoiceOver reaches the page's
/// words after a turn. On main's Readium pin only a key the page's web view heard turned anything, and after a turn
/// none did (probe run 46346664772: 0 of 5 keys from the open, 0 of 3 after a tap's turn, 1 of 3 after a long press);
/// the reader's host answers the keys now (`ReaderKeys`). Readium shut the page's touches off while it moved, which took first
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
            if AppGone.ended(app, "readsUntil") { return false }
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

    /// Waits for a turn begun after `before` landings to land: a key that starts no turn fails within 300 reads; a turn
    /// under way gets as long as its own wait for the page beneath.
    private func turnLands(after before: Int, _ what: String) {
        XCTAssertTrue(readsUntil(reads: 300) { landed() > before || isTurning() }, "\(what): no turn began, landed \(landed()), had \(before)")
        XCTAssertTrue(readsUntil(reads: ReaderReads.turnLandReads) { landed() > before && !isTurning() }, "\(what): landed \(landed()), had \(before)")
    }

    /// Waits for a turn begun after `before` landings to land (`turnLands`) and the page to settle.
    private func lands(after before: Int, _ what: String) {
        turnLands(after: before, what)
        _ = ReaderReads.settle(app, what, say: { print("RESPONDER \($0)") })
    }

    /// Sends one key and waits for its turn: exactly one, judged once the page has settled.
    private func keyTurns(_ key: XCUIKeyboardKey, _ what: String, modifiers: XCUIElement.KeyModifierFlags = []) {
        let before = landed()
        app.typeKey(key, modifierFlags: modifiers)
        lands(after: before, what)
        XCTAssertEqual(landed(), before + 1, "\(what): one key, one turn")
    }

    /// Sends one key and checks no turn follows it.
    private func keyKeepsThePage(_ key: XCUIKeyboardKey, _ what: String, modifiers: XCUIElement.KeyModifierFlags = [], on element: XCUIElement? = nil) {
        let before = landed()
        if let element { element.typeKey(key, modifierFlags: modifiers) } else { app.typeKey(key, modifierFlags: modifiers) }
        // As long as a turn's key waits for its turn to start (`keyTurns`): none starts.
        XCTAssertFalse(readsUntil(reads: 30) { landed() > before || isTurning() }, "\(what): the page stays")
    }

    /// A long press on the page's words, which selects one and offers Highlight.
    private func select(_ what: String) -> Bool {
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).press(forDuration: 1.2)
        return readsUntil(reads: 100) { highlightOffered() }
    }

    /// A page of prose: as many words as fill most of a page, so its middle has some to select. A title or contents
    /// page has a few dozen at most.
    private static func isProse(_ text: String) -> Bool { wordCount(text) >= 120 }
    private static func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
    /// Turns past the open's first page before a test gives up looking for prose.
    private static let turnsToProse = 8

    private func highlightOffered() -> Bool { app.menuItems["Highlight"].exists || app.buttons["Highlight"].exists }

    /// Opens the book; with `standbyAppearances`, first waits for a standby page to have come up under the page that
    /// many times (`-GatefoldStandbyAfter`, `-GatefoldStandbyReappears`), so the first key meets it. Unless
    /// `pastTheCover` is off, then turns on to words.
    private func openBook(_ extra: [String] = [], standbyAppearances: Int = 0, pastTheCover: Bool = true) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldForcePosture", "single",
        ] + extra
        app.launch()
        // Looked for before its value is read: the reader can still be opening at the first look (a slow launch, or a
        // download), and reading `value` on a probe that isn't there fails the test at once (main run 46525758732).
        XCTAssertTrue(readsUntil(reads: 600) { el("reader.pageReady").exists && (el("reader.pageReady").value as? String) == "1" },
                      "the page came up")
        if standbyAppearances > 0 {
            XCTAssertTrue(readsUntil(reads: 600) { standbyCount() >= standbyAppearances },
                          "a standby page came up \(standbyAppearances) times: \(el("reader.standby").label)")
            // As long again as a navigator takes to appear and reach for first responder.
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        guard pastTheCover else { return }
        // A first open lands on the cover picture: turn on to words, so there is text to select and read.
        var turns = 0
        while app.readerVisibleText.isEmpty, turns < 4 {
            turns += 1
            keyTurns(.rightArrow, "past the cover, turn \(turns)")
        }
        XCTAssertFalse(app.readerVisibleText.isEmpty, "words on the page after \(turns) turns")
    }

    private func standbyCount() -> Int {
        let words = el("reader.standby").label.split(separator: " ")
        return words.first == "appeared" && words.count > 1 ? Int(words[1]) ?? 0 : 0
    }

    /// A standby page under the page took first responder as it appeared, and answered every key with no observer
    /// of its own: from then no key turned (probe run 46358051558, the Cloud's catch-up slip). Navigators the reader
    /// makes never take it (`becomesFirstResponderOnAppear`), however late they come up, and however often.
    func testTheFirstKeyTurnsWithAStandbyTwoSecondsIn() {
        openBook(["-GatefoldStandbyAfter", "2"], standbyAppearances: 1)
        keyTurns(.rightArrow, "an arrow after a standby at 2 s")
        keyTurns(.rightArrow, "a second arrow")
    }

    func testTheFirstKeyTurnsWithAStandbyFiveSecondsIn() {
        openBook(["-GatefoldStandbyAfter", "5"], standbyAppearances: 1)
        keyTurns(.rightArrow, "an arrow after a standby at 5 s")
        keyTurns(.rightArrow, "a second arrow")
    }

    func testTheFirstKeyTurnsWithAStandbyThatAppearsAgain() {
        openBook(["-GatefoldStandbyAfter", "2", "-GatefoldStandbyReappears", "YES"], standbyAppearances: 2)
        keyTurns(.rightArrow, "an arrow after the standby appeared again")
        keyTurns(.leftArrow, "an arrow back")
    }

    /// A key's turn into a chapter still loading lands once the chapter has loaded, within the turn's own allowance
    /// (`ReaderHostController.loadingLooks`). On CI's simulator a new chapter's page process can take most of a minute
    /// to start (gatefold#94), and three runs gave up on the first turn past the cover while it was still under way
    /// (gatefold#783). Here that turn's chapter is held loading for about 1100 of its 1200 looks.
    func testAKeysTurnLandsAfterASlowChapter() {
        openBook(["-GatefoldHoldFirstTurnLoad", "2200"])
        keyTurns(.rightArrow, "an arrow after the slow chapter")
    }

    /// The first turn past the cover settles once its chapter comes, even when that chapter is still loading after the
    /// turn's own wait has run out and the turn has landed on a page with no words. On CI's starved iPad that chapter
    /// had no words for over 3 minutes after the turn (App run 46504895029, gatefold#94), and the test called the page
    /// blank 200 reads after it landed. Here the chapter is served 180 s after the turn lands, past those 200 reads on
    /// that runner (102 s), and the settle must have waited on the page loading.
    func testATurnSettlesOnceItsSlowChapterComes() {
        openBook(["-GatefoldHoldNextChapterSeconds", "180", "-GatefoldCounters", "0"])
        print("RESPONDER settle read the page loading \(ReaderReads.lastLoadingReads) times")
        XCTAssertGreaterThan(ReaderReads.lastLoadingReads, 0, "the turn landed on its chapter still loading, and settle waited for it")
    }

    /// A chapter whose load never ends says where it stands: here the read of the first chapter past the cover is
    /// held at the server for good (`-GatefoldHoldNextChapterSeconds`, held 600 s from the turn, longer than the hold's
    /// own 600 s limit from the read), as a load stalled for minutes on CI's starved simulators, its page blank and
    /// nothing saying where it was stuck (gatefold#94). One key turns to it; nothing beside the page is laid out before
    /// a turn. At 15 s still its load says its request reached the server and has no answer. The reader looks at a
    /// load when it moves and when its next still mark is due, not every second (gatefold#859): a load held still
    /// takes a few looks to its 15 s mark, where a look each second took fourteen or fifteen. From 3 s a fresh page for
    /// the place loads behind it (a request at the server with no answer is replaced, gatefold#896); its moves are
    /// looked at on that page alone. While each looked at the held load too, it took 10 looks (verify run 46803140197)
    /// against 7 on main (run 46799234013).
    func testAStalledChapterSaysWhereItStands() {
        openBook(["-GatefoldHoldNextChapterSeconds", "600", "-GatefoldCounters", "0"], pastTheCover: false)
        // Not `keyTurns`: its turn would wait out the held chapter.
        app.typeKey(.rightArrow, modifierFlags: [])
        let probe = el("reader.chapterLoadStills")
        var marks: [[String]] = []
        let told = readsUntil(reads: 600) {
            guard probe.exists else { return false }
            marks = (probe.value as? String ?? "").split(separator: ",").map { $0.split(separator: ":").map(String.init) }
            return !marks.isEmpty
        }
        print("RESPONDER stalled chapter: still marks [still ms, request, answer, looks] \(marks)")
        XCTAssertTrue(told, "a load said it stood still")
        // The held chapter's mark: on a starved simulator another page might stand still 15 s first, answered.
        guard let first = marks.first(where: { $0.count == 4 && $0[2] == "0" }) ?? marks.first, first.count == 4,
              let still = Int(first[0]), let looks = Int(first[3]) else {
            return XCTFail("a still mark reads still:request:answer:looks: \(marks)")
        }
        // A look up to 2 s after its mark was due counts all its time; a later one counts 2 s and the mark waits again.
        XCTAssertTrue((15_000 ... 17_000).contains(still), "the load said so at 15 s still: \(still)")
        XCTAssertEqual(first[1], "1", "its request reached the server")
        XCTAssertEqual(first[2], "0", "and was never answered")
        XCTAssertLessThan(looks, 10, "looked at when it moved and when its mark was due, not every second nor on its fresh page's moves")
    }

    /// A chapter whose document request reached the server and is never answered is replaced 3 s on, like one answered
    /// and still, and says it didn't load 10 s later. On main's iPad a jump's chapter request reached the server and was
    /// never answered; the wait began only on an answer, so the page was blank for 3 minutes with nothing said
    /// (run 46790996619). Here the chapter is held at the server for good (`-GatefoldHoldNextChapterSeconds 600`), its
    /// fresh page's request too.
    /// The message is not left under the turn that went to its page: that turn holds the old page over it until it
    /// lets go. Verify run 46840788101: the turn into the page went on looking for a usable picture of it for 6.7 s after
    /// the message showed, and his old page (the book's cover) stayed over the message 8.4 s; Try again was "hittable"
    /// all along, since the curl's overlay takes no touches, so only the time under the turn says what he saw.
    /// What the app owns is judged: from the message showing until the turn let go of its veil and pictured the page
    /// beneath (`reader.loadMessagePictured`). The curl's finish after that is the animation's, on CI's loaded iPad 1 to
    /// 2 s (main run 46915450757: 1963 ms with 41 late frames); it is printed beside the reading, not judged, so a slow
    /// one still shows in the data.
    private func messageNotUnderTheTurn(_ what: String) {
        let pictured = el("reader.loadMessagePictured")
        XCTAssertTrue(readsUntil(reads: 300) { pictured.exists }, "\(what): the turn letting go over the message was marked")
        let ms = Int((pictured.value as? String) ?? "") ?? Int.max
        let covered = el("reader.loadMessageCovered")
        _ = readsUntil(reads: 300) { covered.exists }
        let landed = (covered.value as? String) ?? "?"
        let finish = el("reader.loadMessageCurlFinish").exists ? (el("reader.loadMessageCurlFinish").value as? String ?? "?") : "?"
        print("RESPONDER \(what): the turn let go over the message after \(ms) ms; it landed \(landed) ms after the message, the curl's finish [frames:late:worst ms] \(finish)")
        XCTAssertLessThan(ms, 2000, "\(what): the old page was held over the message \(ms) ms before the turn let go")
    }

    func testAChapterTheServerNeverAnswersIsReplacedThenSaysSo() {
        openBook(["-GatefoldHoldNextChapterSeconds", "600", "-GatefoldCounters", "0"], pastTheCover: false)
        // Not `keyTurns`: its turn would wait out the held chapter.
        app.typeKey(.rightArrow, modifierFlags: [])
        let message = el("reader.loadMessage")
        XCTAssertTrue(readsUntil(reads: 900) { message.exists }, "a message showed")
        let said = el("reader.stalledLoad").exists ? (el("reader.stalledLoad").value as? String ?? "") : "nothing"
        print("RESPONDER never answered: \(said); message \(message.label)")
        XCTAssertTrue(said.hasPrefix("replaced 1, still"), "the chapter was replaced once, and its fresh page stood still: \(said)")
        XCTAssertEqual(message.label, "This page didn't load.")
        XCTAssertTrue(el("reader.loadTryAgain").exists, "the message offers Try again")
        messageNotUnderTheTurn("never answered")
        // What he sees where the page was blank before: kept with the shard's logs for the pull request's picture
        // (a passing shard uploads no result bundle, so an attachment would be lost).
        if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("never-answered-message.png"))
        }
    }

    /// A chapter whose load stands still after its document was answered is replaced, once, 3 s after the answer
    /// (`StalledLoads.replaceAfter`), by a fresh page for the same place, and his turn lands on its words. On main's iPad the first turn past the cover went
    /// into a chapter whose load was answered 2 s in and then stood still for the rest of the run, 15 minutes, its page
    /// a spinner with no end (run 46657121020, gatefold#858). Here that chapter's first load needs a picture the server
    /// holds for good (`-GatefoldFreezeNextChapterLoads 1`); the fresh page's load gets the picture at once.
    func testAChapterStillAfterItsAnswerIsLoadedAgainAndShows() {
        // Past the cover: the first turn is into the frozen chapter, and it must land on its words.
        openBook(["-GatefoldFreezeNextChapterLoads", "1", "-GatefoldCounters", "0"])
        let said = el("reader.stalledLoad").exists ? (el("reader.stalledLoad").value as? String ?? "") : "nothing"
        print("RESPONDER stalled load: \(said)")
        XCTAssertTrue(said.hasPrefix("replaced 1, loaded"), "the chapter was replaced once, and its fresh page loaded: \(said)")
        XCTAssertFalse(el("reader.loadMessage").exists, "no message: the fresh page loaded")
    }

    /// A chapter whose fresh page stands still too says so, 10 s on (`StalledLoads.messageAfter`), where his page would
    /// otherwise be a spinner with no end (gatefold#858), and offers Try again, which loads the chapter afresh in a new
    /// page. Here the chapter's load and its fresh page's both need a picture the server holds for good
    /// (`-GatefoldFreezeNextChapterLoads 2`); Try again's load gets it at once, and lands on its words.
    func testAChapterWhoseReloadStandsStillSaysSoAndTryAgainBringsIt() {
        openBook(["-GatefoldFreezeNextChapterLoads", "2", "-GatefoldCounters", "0"], pastTheCover: false)
        // Not `keyTurns`: the turn's chapter doesn't load by itself.
        app.typeKey(.rightArrow, modifierFlags: [])
        let message = el("reader.loadMessage"), button = el("reader.loadTryAgain")
        XCTAssertTrue(readsUntil(reads: 900) { message.exists }, "a message showed")
        let said = el("reader.stalledLoad").exists ? (el("reader.stalledLoad").value as? String ?? "") : "nothing"
        print("RESPONDER stalled load: \(said); message \(message.label)")
        XCTAssertTrue(said.hasPrefix("replaced 1, still"), "the chapter was replaced once, and its fresh page stood still: \(said)")
        XCTAssertEqual(message.label, "This page didn't load.")
        XCTAssertTrue(button.exists, "the message offers Try again")
        messageNotUnderTheTurn("stalled load")
        // The turn under it has landed: Try again never runs under the curl.
        XCTAssertTrue(readsUntil(reads: 300) { !isTurning() }, "the turn landed")
        button.tap()
        let words = readsUntil(reads: 600) { !app.readerVisibleText.isEmpty }
        let after = el("reader.stalledLoad").value as? String ?? ""
        print("RESPONDER after Try again: \(after); words \(words)")
        XCTAssertTrue(words, "Try again landed on the chapter's words: \(after)")
        XCTAssertTrue(after.hasPrefix("tried again, loaded"), "Try again's page loaded: \(after)")
        XCTAssertFalse(message.exists, "the message is gone")
    }

    func testThePageAnswersKeysSelectionAndVoiceOverThroughTurns() throws {
        openBook()

        // Keys before a move: the arrow turns.
        keyTurns(.rightArrow, "an arrow on a still page")

        // Keys during a move: a second arrow pressed as the first turn moves. Whether it turns again is the turn
        // gate's call; what matters is that the keys still turn once the move has ended.
        var before = landed()
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        lands(after: before, "two arrows, the second during the move")

        // Keys after a move: space turns, then an arrow turns back.
        keyTurns(.space, "space after a move")
        keyTurns(.leftArrow, "an arrow back after a move")
        keyTurns(.space, "shift-space back", modifiers: .shift)

        // VoiceOver after a turn: the page's words are in the accessibility tree.
        keyTurns(.rightArrow, "a turn before VoiceOver looks")
        let words = app.webViews.staticTexts.matching(NSPredicate(format: "label != ''"))
        XCTAssertTrue(readsUntil(reads: 100) { words.count > 0 }, "VoiceOver reaches words on the page after a turn")

        // A long press right after a turn selects a word and offers Highlight.
        before = landed()
        app.typeKey(.rightArrow, modifierFlags: [])
        turnLands(after: before, "the turn before the long press")
        XCTAssertTrue(select("right after a turn"), "a long press right after a turn offers Highlight")
        pastTheLastLook()
        XCTAssertEqual(highlights(), 1, "one Highlight offered, past the reader's last look at the press")
    }

    /// Who holds the keys (`reader.keysHolder`): the reader, the page, a field he types in, or nobody.
    private func keysHolder() -> String { el("reader.keysHolder").value as? String ?? "" }

    /// A tap that brings the controls up, or takes them down, leaves the keys with the reader. WebKit's tap made the
    /// page's web view first responder on every tap, and the take set the keyboard up for the page on main: after a
    /// tap that only brought the controls, main held 1.0 to 1.6 s, in each of four main runs (jank ranking
    /// 2026-12-05, evidence/jank-rank/top-2026-12-05.md). The page needs the keys only for a selection, which a long
    /// press makes; the arrows and space are the reader's own (`ReaderKeys`).
    func testATapForTheControlsLeavesTheKeysWithTheReader() {
        openBook()
        _ = ReaderReads.settle(app, "the opened page", say: { print("RESPONDER \($0)") })
        print("RESPONDER keys before the tap: \(keysHolder())")
        XCTAssertEqual(keysHolder(), "reader", "the reader holds the keys before the tap")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(readsUntil(reads: 50) { el("reader.close").exists }, "a tap on the middle brings the controls")
        _ = ReaderReads.settle(app, "after the controls", say: { print("RESPONDER \($0)") })
        print("RESPONDER keys after the tap for the controls: \(keysHolder())")
        XCTAssertEqual(keysHolder(), "reader", "a tap for the controls gave the keys to the page")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(readsUntil(reads: 50) { !el("reader.close").exists }, "a second tap takes them down")
        XCTAssertEqual(keysHolder(), "reader", "a tap that took the controls down gave the keys to the page")
        keyTurns(.rightArrow, "an arrow after the controls")
        keyTurns(.leftArrow, "an arrow back")
    }

    /// A tap's turn leaves the keys with the reader, and they turn after it.
    func testKeysTurnAfterATapsTurn() {
        openBook()
        let before = landed()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        lands(after: before, "a tap's turn")
        XCTAssertEqual(keysHolder(), "reader", "a tap's turn gave the keys to the page")
        keyTurns(.rightArrow, "an arrow after a tap's turn")
        keyTurns(.rightArrow, "a second arrow")
        keyTurns(.leftArrow, "an arrow back")
    }

    /// A selection keeps its own keys: shift-arrows (extending it, where WebKit does) and Escape turn no page. Once
    /// it is let go, the keys turn again.
    func testASelectionKeepsItsKeys() {
        openBook()
        // The first pages of words may be front matter with a bare middle, where a long press finds nothing to select and
        // lands as a tap (probe run 46364733419; PR #842's run 46641531795, job 142622284084, still on the title page two
        // turns on). So it turns on until a page of prose is up, whose middle has words.
        keyTurns(.rightArrow, "on into the prose")
        var turns = 1
        while !readsUntil(reads: 20, { Self.isProse(app.readerVisibleText) }), turns < Self.turnsToProse {
            turns += 1
            keyTurns(.rightArrow, "on to a page of prose (turn \(turns))")
        }
        print("RESPONDER prose after \(turns) turns: \(Self.wordCount(app.readerVisibleText)) words")
        XCTAssertTrue(Self.isProse(app.readerVisibleText), "a page of prose within \(Self.turnsToProse) turns")
        XCTAssertTrue(select("on a still page"), "a long press offers Highlight")
        keyKeepsThePage(.rightArrow, "shift-right on a selection", modifiers: .shift)
        print("RESPONDER after shift-right: Highlight offered \(highlightOffered())")
        keyKeepsThePage(.leftArrow, "shift-left on a selection", modifiers: .shift)
        keyKeepsThePage(.escape, "Escape on a selection")
        print("RESPONDER after Escape: Highlight offered \(highlightOffered())")
        // Let the selection go: a tap on the page's middle clears it (and brings the controls, which a second takes down).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        _ = ReaderReads.settle(app, "after the selection", say: { print("RESPONDER \($0)") })
        if el("reader.close").exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        keyTurns(.rightArrow, "an arrow after the selection")
        keyTurns(.rightArrow, "a second arrow after the selection")
    }

    /// A long press WebKit drops still selects the word under it and offers Highlight, with the controls down: on a
    /// loaded runner the app's first press began no selection, its take of first responder holding main past the lift
    /// (main run 47035371719; probe runs 47065485518, 47082982285). Here WebKit's selection recognizers are off
    /// (`-GatefoldDropLongPress`), so every press is dropped, and the reader recovers it; also where it finds none of
    /// those recognizers (`unheard`), as on an iOS that renamed them. Then, on a launch with no seam, a press offers one
    /// menu.
    func testADroppedLongPressStillSelectsItsWord() {
        openBook(["-GatefoldDropLongPress", "YES"])
        toProse()
        XCTAssertTrue(select("a press WebKit dropped"), "a long press WebKit dropped still offers Highlight")
        XCTAssertFalse(el("reader.close").exists, "it brings no controls")
        let counted = el("reader.longPresses")
        XCTAssertTrue(readsUntil(reads: 50) { (counted.value as? String ?? "").hasPrefix("1 on words, 1 dropped, 1 recovered") },
                      "the press is counted dropped and recovered: \(counted.value as? String ?? "")")
        let word = el("reader.recoveredWord").value as? String ?? ""
        print("RESPONDER recovered word \(word)")
        XCTAssertFalse(word.isEmpty || word.contains(" "), "one word recovered: \(word)")
        XCTAssertEqual(highlights(), 1, "one Highlight offered")
        proofShot("dropped-press-recovered")
        // Copy acts on that word alone.
        let copies = Int(el("reader.copies").value as? String ?? "") ?? 0
        menuItem("Copy").tap()
        XCTAssertTrue(readsUntil(reads: 50) { Int(el("reader.copies").value as? String ?? "") ?? 0 > copies }, "Copy copied")
        XCTAssertEqual(el("reader.lastCopy").value as? String, word, "Copy copied the recovered word")
        XCTAssertTrue(readsUntil(reads: 50) { !highlightOffered() }, "the menu went with the copy")

        // A page where the reader finds none of WebKit's selection recognizers, as on an iOS that renamed them: the
        // dropped press is still recovered, after the reader's wait for WebKit's selection.
        app.terminate()
        openBook(["-GatefoldDropLongPress", "unheard"])
        toProse()
        XCTAssertTrue(select("a press WebKit dropped, unheard"), "a dropped press with no recognizer found still offers Highlight")
        XCTAssertTrue(readsUntil(reads: 50) { (counted.value as? String ?? "").hasPrefix("1 on words, 1 dropped, 1 recovered") },
                      "the unheard press is counted dropped and recovered: \(counted.value as? String ?? "")")
        XCTAssertEqual(highlights(), 1, "one Highlight offered")
        XCTAssertFalse(el("reader.close").exists, "it brings no controls")

        app.terminate()
        openBook()
        toProse()
        XCTAssertTrue(select("a press WebKit selected"), "a long press WebKit selected offers Highlight")
        // WebKit's own selection, or on a loaded runner its drop recovered: either way one press, one menu.
        let counts = ["1 on words, 0 dropped, 0 recovered", "1 on words, 1 dropped, 1 recovered"]
        XCTAssertTrue(readsUntil(reads: 50) { counts.contains { (counted.value as? String ?? "").hasPrefix($0) } },
                      "the press is counted: \(counted.value as? String ?? "")")
        print("RESPONDER native press: \(counted.value as? String ?? "")")
        XCTAssertEqual(highlights(), 1, "one Highlight offered")
        proofShot("native-press")
    }

    /// A long press WebKit's selection began on, with main held past the lift as WebKit's take of first responder held
    /// it on a loaded runner (`-GatefoldDropLongPress late`): WebKit's selection may come after the lift, or never. Either
    /// way one menu is offered, with one Highlight, through the press and after it, and the controls stay down.
    func testALateLongPressOffersOneMenu() {
        openBook(["-GatefoldDropLongPress", "late"])
        toProse()
        let counted = el("reader.longPresses")
        for round in 1...3 {
            XCTAssertTrue(select("a late press (round \(round))"), "a long press with main held still offers Highlight")
            XCTAssertFalse(el("reader.close").exists, "it brings no controls")
            XCTAssertEqual(highlights(), 1, "one Highlight offered (round \(round))")
            // Past the reader's wait for WebKit's selection, and its last look: still one menu.
            pastTheLastLook()
            XCTAssertEqual(highlights(), 1, "still one Highlight offered (round \(round))")
            print("RESPONDER late round \(round): \(counted.value as? String ?? "")")
            if round == 1 { proofShot("late-press") }
            dismissMenu()
        }
    }

    /// A late long press after arrow-key turns whose selection came with no menu, and that the reader's own decision
    /// left to WebKit (`-GatefoldDropLongPress lateUnstamped`), as main run 47317088908's last press: the last look
    /// (`PressRecovery.postcheck`) still offers one menu, with one Highlight, and the controls stay down.
    func testALongPressLeftWithoutAMenuIsOfferedOneAtTheLastLook() {
        openBook(["-GatefoldDropLongPress", "lateUnstamped"])
        toProse()
        let counted = el("reader.longPresses")
        let lastLook = el("reader.postcheckMenus")
        for round in 1...3 {
            XCTAssertTrue(select("a press left without a menu (round \(round))"), "a selection left without a menu is offered Highlight")
            XCTAssertFalse(el("reader.close").exists, "it brings no controls")
            XCTAssertEqual(highlights(), 1, "one Highlight offered (round \(round))")
            pastTheLastLook()
            XCTAssertEqual(highlights(), 1, "still one Highlight offered (round \(round))")
            print("RESPONDER last look round \(round): \(counted.value as? String ?? ""), \(lastLook.exists ? lastLook.value as? String ?? "" : "-") at the last look")
            if round == 1 { proofShot("last-look-menu") }
            dismissMenu()
        }
    }

    /// Waits past the reader's last look at a press (`PressRecovery.postcheckWait`, 2.6 s after the page's answer to
    /// the lift), so a second menu it wrongly offered would be up.
    private func pastTheLastLook() {
        RunLoop.current.run(until: Date().addingTimeInterval(3.2))
    }

    private func dismissMenu() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
        XCTAssertTrue(readsUntil(reads: 50) { !highlightOffered() }, "the menu went")
        if el("reader.close").exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap() }
    }

    private func toProse() {
        keyTurns(.rightArrow, "on into the prose")
        var turns = 1
        while !readsUntil(reads: 20, { Self.isProse(app.readerVisibleText) }), turns < Self.turnsToProse {
            turns += 1
            keyTurns(.rightArrow, "on to a page of prose (turn \(turns))")
        }
        XCTAssertTrue(Self.isProse(app.readerVisibleText), "a page of prose within \(Self.turnsToProse) turns")
    }

    /// How many Highlight items are offered: one menu offers one.
    private func highlights() -> Int {
        let named = NSPredicate(format: "label == 'Highlight' OR identifier == 'Highlight'")
        return app.menuItems.matching(named).count + app.buttons.matching(named).count
    }

    private func menuItem(_ title: String) -> XCUIElement {
        app.menuItems[title].exists ? app.menuItems[title] : app.buttons[title]
    }

    private func proofShot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// A long press is never a tap: it selects words and offers its menu, and the controls stay down, even when the
    /// page hears of the selection only after the finger has lifted, as on a loaded runner where a press selected a
    /// word and brought the controls up too, with no menu (gatefold run 46503733158, job 142148737682). Here the page
    /// never hears of it (`-GatefoldLateSelection`); in the next it hears 2 s late, after the 1.2 s press has lifted.
    func testALongPressIsNeverATap() { aLongPressIsNoTap(["-GatefoldLateSelection", "YES"]) }

    func testALongPressHeardLateIsNeverATap() { aLongPressIsNoTap(["-GatefoldLateSelectionMs", "2000"]) }

    /// The press, with a quick tap on the page's middle before it and one where it was after it: each of those
    /// brings the controls at its first try.
    private func aLongPressIsNoTap(_ late: [String]) {
        openBook(late)
        keyTurns(.rightArrow, "on into the prose")
        keyTurns(.rightArrow, "on again")
        XCTAssertFalse(el("reader.close").exists, "the controls are down before the tap")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(readsUntil(reads: 50) { el("reader.close").exists }, "a quick tap on the middle brings the controls")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(readsUntil(reads: 50) { !el("reader.close").exists }, "a second takes them down")
        _ = ReaderReads.settle(app, "after the controls", say: { print("RESPONDER \($0)") })
        let spot = el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
        spot.press(forDuration: 1.2)
        let offered = readsUntil(reads: 100) { highlightOffered() }
        print("RESPONDER long press: Highlight offered \(offered), controls \(el("reader.close").exists)")
        XCTAssertFalse(el("reader.close").exists, "a long press brings no controls")
        XCTAssertTrue(offered, "a long press offers Highlight")
        // Counted for telemetry as a press on words that selected (`LongPresses`): the page holds the selection even
        // when Readium hears of it late or never.
        let counted = el("reader.longPresses")
        XCTAssertTrue(readsUntil(reads: 50) { (counted.value as? String ?? "").hasPrefix("1 on words, 0 dropped") },
                      "the press is counted on words, with its selection: \(counted.value as? String ?? "")")
        // Let the selection go, and give the page the seam's 2 s to hear it has gone (until then Readium takes a touch
        // for the selection's, by design); then the controls down again if letting go brought them.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(readsUntil(reads: 100) { !highlightOffered() }, "the selection let go")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        if el("reader.close").exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
            XCTAssertTrue(readsUntil(reads: 50) { !el("reader.close").exists }, "the controls down again")
        }
        _ = ReaderReads.settle(app, "after the selection", say: { print("RESPONDER \($0)") })
        spot.tap()
        XCTAssertTrue(readsUntil(reads: 50) { el("reader.close").exists }, "a quick tap where the press was brings the controls")
    }

    /// His typing keeps its arrows and space: in the book's search field they edit the words and turn no page.
    func testTypingKeepsItsKeys() {
        openBook()
        let before = landed()
        let search = el("reader.search")
        if !search.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        XCTAssertTrue(search.waitForExistence(timeout: 30), "the controls offer Search")
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "the search field is up")
        field.tap()
        field.typeText("Darcy")
        keyKeepsThePage(.space, "space in the search field", on: field)
        keyKeepsThePage(.leftArrow, "left arrow in the search field", on: field)
        keyKeepsThePage(.rightArrow, "right arrow in the search field", on: field)
        field.typeText("Eliza")
        XCTAssertEqual(field.value as? String, "Darcy Eliza", "the space and arrows went to the words")
        el("search.close").tap()
        _ = ReaderReads.settle(app, "after the search", say: { print("RESPONDER \($0)") })
        XCTAssertEqual(landed(), before, "no page turned under the search")
    }

    /// Probe (gatefold#838, not to merge): a long press right after a turn, three times in each of four launches. Odd
    /// launches read the page's words through the accessibility tree just before each turn, as the responder test
    /// does before its press; even launches don't.
    func testProbePressRightAfterATurn() {
        for launch in 1...4 {
            openBook()
            keyTurns(.rightArrow, "an arrow (launch \(launch))")
            for round in 1...3 {
                if launch % 2 == 1 {
                    keyTurns(.rightArrow, "a turn before VoiceOver looks")
                    let words = app.webViews.staticTexts.matching(NSPredicate(format: "label != ''"))
                    _ = readsUntil(reads: 100) { words.count > 0 }
                }
                let before = landed()
                app.typeKey(.rightArrow, modifierFlags: [])
                turnLands(after: before, "the turn before the press")
                let offered = select("launch \(launch) round \(round)")
                if !offered { pastTheLastLook() }
                print("PRESSROUND launch \(launch) round \(round) ax \(launch % 2 == 1) offered \(offered) late \(highlightOffered()) highlights \(highlights()) landed \(landed())")
                if highlightOffered() { dismissMenu() }
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
                _ = ReaderReads.settle(app, "after the press", say: { print("RESPONDER \($0)") })
                if el("reader.close").exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
                _ = readsUntil(reads: 30) { !el("reader.close").exists }
            }
            app.terminate()
        }
    }
}

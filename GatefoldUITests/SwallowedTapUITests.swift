import XCTest

/// Every tap on the page gets an answer: a turn at its edge, the controls in its middle. Build 25's spazz runs
/// swiped a freshly opened book a few pages on and back, and then no tap on the page did anything at all, with no
/// tap in the reader's log, until a rotation laid the page out again (gatefold#321). The folded Duo's taps died the
/// same way after a jump. Judged in answered taps and reads, never in seconds.
@MainActor
final class SwallowedTapUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testTapsAfterSwipesAndAJumpAreAnswered() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldAllowReopen", "YES", "-GatefoldDownloadAll", "YES",
            // The round with the Cloud's offer up needs it up: unanswered, it folds 10 s after the page shows, and on
            // CI's iPad this test's first look for it came 15 and 17 s after (d502a1f, a8061a1). A swipe still folds it.
            "-GatefoldOfferFoldSeconds", "600",
        ]
        app.launch()
        func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        // As the spazz run: opened from the shelf, its page warmed behind it.
        let cover = el("book.gutenberg-pride-and-prejudice")
        XCTAssertTrue(readsUntil(reads: Self.reads, "the shelf shows the book") { cover.exists }.ok, "the shelf shows the book")
        for _ in 0..<8 where !cover.isHittable { el("library.grid").swipeUp() }
        cover.tap()
        let page = el("reader.page")
        XCTAssertTrue(readsUntil(reads: Self.reads, "the reader opens") { page.exists }.ok, "the reader opens")
        // Opened at its start, the book has no words to anchor yet (`reader.anchorCheck` stays pending): its page is ready.
        let probe = el("reader.pageReady")
        XCTAssertTrue(readsUntil(reads: Self.reads, "the page is ready") { (probe.value as? String) == "1" }.ok, "the page is ready")
        let close = app.buttons["reader.close"].firstMatch
        func screen(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        let report = el("reader.turnPlacement")
        func landed() -> Int {
            let words = report.label.split(separator: " ")
            return words.first == "landed" && words.count > 1 ? Int(words[1]) ?? 0 : 0
        }
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { screen(x, y) }
        // The app's own report that a turn is under way (`reader.turning`), from its start until it lands.
        let turning = el("reader.turning")
        func isTurning() -> Bool { (turning.value as? String) == "1" }
        /// A swipe's turn, waited for as the app reports it: heard (under way or landed) within the reads, then
        /// followed to its end while its page beneath loads. Swipe 1 leaves the cover for chapter 1,
        /// whose file loads first: on CI's iPad that took 938 looks, about 58 s, past a 300-read wait (gatefold#492).
        /// The app bounds that load itself (`ReaderHostController.loadingLooks`), and `turnReads` follows its bound.
        func swipeLands(after before: Int) -> (ok: Bool, reads: Int, ended: Bool) {
            let heard = readsUntil(reads: Self.reads, "a swipe's turn starts") { landed() > before || isTurning() }
            guard heard.ok else { return (false, heard.reads, true) }
            // A turn whose finger was never heard lifting (#321) stays under way: it fails here, in the app's own bound.
            let ended = readsUntil(reads: Self.turnReads, "the swipe's turn ends") { !isTurning() }
            guard ended.ok else { return (false, heard.reads + ended.reads, false) }
            // The landing is reported once the turn has ended and the page is snapshotted, within the reads a swipe always had.
            let landedNow = readsUntil(reads: Self.reads, "the swipe's turn lands") { landed() > before }
            return (landedNow.ok, heard.reads + ended.reads + landedNow.reads, true)
        }

        let slip = el("banner"), tab = el("banner.tab")
        var answered = 0, asked = 0
        func round(_ name: String, edge: Bool = true) {
            print("SWALLOWED \(name): Cloud slip \(slip.exists ? "up" : "down"), tab \(tab.exists ? "up" : "down")")
            // Taps on the middle of the page: each must bring the controls up, and a second tap take them down.
            let taps: [(CGFloat, CGFloat)] = [(0.5, 0.5), (0.3, 0.5), (0.7, 0.5), (0.5, 0.25), (0.5, 0.75)]
            for (i, (x, y)) in taps.enumerated() {
                asked += 1
                at(x, y).tap()
                let up = readsUntil(reads: Self.answerReads, "\(name): tap \(i + 1) brings the controls") { close.exists }
                print("SWALLOWED \(name): tap \(i + 1) at \(x),\(y): controls=\(up.ok) after \(up.reads) reads")
                guard up.ok else { continue }
                answered += 1
                at(0.5, 0.5).tap()
                XCTAssertTrue(readsUntil(reads: Self.reads, "the controls go") { !close.exists }.ok, "\(name): the controls go after tap \(i + 1)")
            }
            // An edge tap turns: on the page's own edge (the portrait iPad's page is narrower than the window).
            guard edge else { return }
            asked += 1
            let before = landed()
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            let turned = readsUntil(reads: Self.answerReads, "\(name): the edge tap turns") { landed() > before || close.exists }
            if landed() > before { answered += 1 }
            if close.exists { at(0.5, 0.5).tap(); _ = readsUntil(reads: Self.reads, "the controls go") { !close.exists } }
            print("SWALLOWED \(name): edge tap turned=\(landed() > before) after \(turned.reads) reads")
        }
        // The Cloud's offer slides out over the cover a few seconds after it opens: taps with it up (#304's third
        // bullet). Middle taps only, so the swipes below still leave the cover.
        XCTAssertTrue(readsUntil(reads: Self.reads, "the Cloud's offer is up") { slip.exists }.ok, "the Cloud's offer is up")
        round("with the Cloud slip up", edge: false)

        // The spazz run's look round Your Page: the controls, Your Page, Fine-Tune, and a tap above the panel to put it away.
        screen(0.5, 0.5).tap()
        XCTAssertTrue(readsUntil(reads: Self.reads, "the controls come up") { close.exists }.ok, "the controls come up")
        let appearance = app.buttons["reader.appearance"].firstMatch
        if appearance.exists {
            appearance.tap()
            let panel = el("appearance.panel")
            _ = readsUntil(reads: Self.reads, "Your Page opens") { panel.exists }
            let fine = app.buttons["appearance.customize"].exists ? app.buttons["appearance.customize"] : app.buttons["Fine-Tune"].firstMatch
            if fine.exists { fine.tap() }
            screen(0.5, 0.1).tap()
            let gone = readsUntil(reads: Self.reads, "Your Page goes") { !panel.exists }
            print("SWALLOWED panel gone after a tap above it: \(gone.ok) after \(gone.reads) reads")
        }
        if close.exists { screen(0.5, 0.5).tap(); _ = readsUntil(reads: Self.reads, "the controls go") { !close.exists } }

        // The spazz run's first round: four quick swipes on, one back, each waited for in counted turns.
        for (i, forward) in [true, true, true, true, false].enumerated() {
            let before = landed()
            if forward { at(0.75, 0.5).press(forDuration: 0.05, thenDragTo: at(0.25, 0.5)) } else { at(0.25, 0.5).press(forDuration: 0.05, thenDragTo: at(0.75, 0.5)) }
            let turned = swipeLands(after: before)
            print("SWALLOWED swipe \(i + 1) turned=\(turned.ok) after \(turned.reads) reads (landed \(landed()))")
            // The first swipe leaves the cover for the first chapter: that is the swipe whose finger was never heard lifting.
            if i == 0 { XCTAssertTrue(turned.ok, "swipe 1 turns into the first chapter") }
            // A turn still under way past the app's own bound is #321's: the later swipes would only wait it out again.
            guard turned.ended else { XCTFail("swipe \(i + 1)'s turn ends"); break }
        }
        round("after the swipes")

        // A jump: Contents, a chapter further on, and taps once its veil is gone (the Duo's round after jump 7).
        at(0.5, 0.5).tap()
        XCTAssertTrue(readsUntil(reads: Self.reads, "the controls come up for Contents") { close.exists }.ok, "the controls come up for Contents")
        app.buttons["reader.contents"].firstMatch.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        XCTAssertTrue(readsUntil(reads: Self.reads, "the contents list is up") { rows.firstMatch.exists }.ok, "the contents list is up")
        let shown = el("reader.shownPlace")
        let placeBefore = shown.value as? String
        let row = ContentsRow.tap(app.buttons["contents.entry.11"], in: app)
        XCTAssertTrue(row.ok, "contents entry 11 came into view (not in \(row.drags) drags)")
        let veil = el("reader.veil")
        let landedJump = readsUntil(reads: Self.reads, "the jump lands") {
            // The place shown has moved (the veil may not be up yet when the list goes), and the veil is gone.
            !rows.firstMatch.exists && (shown.value as? String) != placeBefore && !veil.exists && (probe.value as? String) == "1"
        }
        print("SWALLOWED jump landed=\(landedJump.ok) after \(landedJump.reads) reads")
        XCTAssertTrue(landedJump.ok, "the jump lands")
        if close.exists { at(0.5, 0.5).tap(); _ = readsUntil(reads: Self.reads, "the controls go") { !close.exists } }
        round("after a jump")

        print("SWALLOWED answered \(answered) of \(asked) taps")
        XCTAssertEqual(answered, asked, "every tap after the swipes and after the jump is answered")
    }

    /// A tap while a reflow hides the page under its cover gets its answer too. The page waits out a reflow at alpha 0,
    /// which UIKit's hit-testing passes over, and the cover takes no touch, so the tap reached nothing: no controls, and
    /// no line in the reader's log. Main's App run 46568767335 (ipad-taps-rest at 7ee879a1) lost the first tap of the
    /// test above that way, 1 to 2 s into the open's own reflow as the reader grew into place. Here a turn of the iPad
    /// holds its reflow behind its cover (`-GatefoldStallReflow`) while the middle of the page is tapped.
    func testATapWhileAReflowHidesThePageIsAnswered() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the held reflow is the iPad's turn on its side")
        let app = XCUIApplication()
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldAllowReopen", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldStallReflow", "YES",
            // The 12 s watchdog leaves the held page covered: XCTest's tap can take seconds to arrive (main's App run
            // 46632243878 delivered it 8 s after the hold, 0.9 s after the watchdog had shown the page).
            "-GatefoldHoldReflowWatchdog", "YES",
        ]
        app.launch()
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
        let cover = el("book.gutenberg-pride-and-prejudice")
        XCTAssertTrue(readsUntil(reads: Self.reads, "the shelf shows the book") { cover.exists }.ok, "the shelf shows the book")
        for _ in 0..<8 where !cover.isHittable { el("library.grid").swipeUp() }
        cover.tap()
        let probe = el("reader.pageReady"), reflow = el("reader.reflow"), unsettled = el("reader.shownUnsettled")
        XCTAssertTrue(readsUntil(reads: Self.reads, "the page is ready") { (probe.value as? String) == "1" }.ok, "the page is ready")
        // The reader's reflow ("N reflowing", "N placed", "N settled") and the 12 s watchdog's showings of a page whose
        // reflow never settled (`reader.shownUnsettled`).
        func reflowNow() -> (number: Int, state: String) {
            let words = ((reflow.value as? String) ?? "").split(separator: " ")
            return (Int(words.first ?? "") ?? 0, words.count > 1 ? String(words[1]) : "")
        }
        func shownUnsettled() -> Int { Int((unsettled.value as? String) ?? "") ?? 0 }
        // Any reflow of the open has settled, so the turn's is the newest.
        XCTAssertTrue(readsUntil(reads: Self.reads, "the open's reflows settle") { let r = reflowNow(); return r.number == 0 || r.state == "settled" }.ok,
                      "the open's reflows settle")
        let before = reflowNow().number, shownBefore = shownUnsettled()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(readsUntil(reads: Self.reads, "the turn's reflow is held") { let r = reflowNow(); return r.number > before && r.state == "reflowing" }.ok,
                      "the turn's reflow is held behind its cover")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // The page was still hidden for the tap: its reflow still held, and not yet shown as it is by the watchdog.
        let after = reflowNow()
        print("SWALLOWED reflow tap: reflow \(after.number) \(after.state), shown unsettled \(shownUnsettled()) (was \(shownBefore))")
        XCTAssertTrue(after.number > before && after.state == "reflowing", "the reflow was no longer held at the tap (\(after.number) \(after.state))")
        XCTAssertEqual(shownUnsettled(), shownBefore, "the watchdog showed the page before the tap, so the tap was on a page in view")
        let close = app.buttons["reader.close"].firstMatch
        let up = readsUntil(reads: Self.answerReads, "the tap brings the controls") { close.exists }
        print("SWALLOWED reflow tap: controls=\(up.ok) after \(up.reads) reads")
        XCTAssertTrue(up.ok, "a tap while a reflow hid the page brought no controls")
    }

    /// The reads a wait may take. Each read waits at least 0.1 s.
    private static let reads = 300
    /// The reads a turn under way may take: the app's own bound on its wait for the page beneath, 1200 looks of at
    /// least 50 ms (`ReaderHostController.loadingLooks`). It holds while a look takes no more than half as long as a
    /// read: on CI's iPad a look took about 62 ms (938 in 58 s, gatefold#492) and a read about 0.18 s, so 600 reads are
    /// about 108 s against the app's 75 s.
    private static let turnReads = 600
    /// The reads a tap's answer may take: a tap the page heard answers within a few reads (#304's probes: 1 to 3).
    private static let answerReads = 50

    /// As SpreadTurnSettleUITests: the hang guard (`HangGuard`) ends only a hang, and fails naming the wait.
    private func readsUntil(reads: Int, _ what: String, _ done: () -> Bool) -> (ok: Bool, reads: Int) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(XCUIApplication(), what, read: read) { return (false, read) }
            if done() { return (true, read) }
            if Date() > guardEnds {
                XCTFail("hang: \(what): \(read) of its \(reads) reads ran past the hang guard")
                return (false, read)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return (false, reads)
    }
}

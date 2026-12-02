import XCTest

/// A jump's chapter whose load stands still is replaced by a fresh page 3 s on, as a turn's is, not left to the 13 s
/// message. On main's iPad (run 46805826419, ReopenAfterControlsUITests) a Catch up jump's chapter was answered and its
/// navigation never committed. The stall's fresh page stepped aside for the jump's placement watch ("the standby slot
/// is a jump's"), and that watch never acts on a chapter that never commits while the old page is up. The page said
/// it didn't load at 13 s, and the chapter came only after Try again, 20 minutes on. Here a Contents jump goes into the
/// first chapter past the cover, `h-0`, whose load stands still in one of the two ways CI has shown, and only that
/// first load: the fresh page's loads at once. The jump must land on the chapter's words by way of the fresh page,
/// and no message shows.
@MainActor
final class JumpStalledLoadUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() { app?.terminate() }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Reads of the app until `done`, each at least 0.1 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 0..<reads {
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    /// Answered and never finished: the chapter's first load needs a picture the server holds for good
    /// (`-GatefoldFreezeNextChapterLoads 1`); its fresh page gets the picture at once.
    func testAJumpsChapterStillAfterItsAnswerIsReplacedAndShows() {
        jumpIntoAStalledChapter(["-GatefoldFreezeNextChapterLoads", "1"], "answered and still")
    }

    /// Never answered: the chapter's first request reaches the server and is held for good
    /// (`-GatefoldHoldNextChapterSeconds 600`, first request only, `-GatefoldHoldNextChapterLoads 1`), as jump 1's
    /// was on main's iPad (run 46790996619); its fresh page's request is answered at once.
    func testAJumpsChapterTheServerNeverAnswersIsReplacedAndShows() {
        jumpIntoAStalledChapter(["-GatefoldHoldNextChapterSeconds", "600", "-GatefoldHoldNextChapterLoads", "1"], "never answered")
    }

    private func jumpIntoAStalledChapter(_ stall: [String], _ what: String) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldCounters", "0",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52", "-GatefoldForcePosture", "single",
        ] + stall
        app.launch()
        XCTAssertTrue(readsUntil(reads: 600) { el("reader.pageReady").exists && (el("reader.pageReady").value as? String) == "1" },
                      "the page came up")
        _ = ReaderReads.settle(app, "the opened page") { print("JUMPSTALL \($0)") }

        for _ in 0..<4 where !app.buttons["reader.contents"].exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
        }
        XCTAssertTrue(app.buttons["reader.contents"].exists, "the controls came up")
        app.buttons["reader.contents"].tap()
        // Entry 1, "PRIDE. and PREJUDICE": an anchor in h-0, the first chapter past the cover, which the stall holds.
        // The list opens on his chapter, mid-book, and makes only the rows near it: entry 1 exists once scrolled to.
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        let row = rows.matching(identifier: "contents.entry.1").firstMatch
        let window = app.windows.firstMatch
        XCTAssertTrue(readsUntil(reads: 60) { rows.firstMatch.exists }, "Contents opened")
        for _ in 0..<12 where !(row.exists && row.isHittable && window.frame.insetBy(dx: 0, dy: 120).contains(row.frame)) {
            // A slow drag down the list's middle, so it scrolls up by about half a screen and no row is tapped.
            let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            from.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
            _ = readsUntil(reads: 5) { false }
        }
        XCTAssertTrue(row.exists && row.isHittable, "entry 1 in view (contents.entry.1)")
        print("JUMPSTALL \(what): jumping to contents.entry.1")
        row.tap()

        // The fresh page is made 3 s after the stall and loads at once; 300 reads (30 s or more) is well past that, and
        // past the 13 s message a deferred replacement ends in.
        let stalled = el("reader.stalledLoad"), message = el("reader.loadMessage")
        func said() -> String { stalled.exists ? (stalled.value as? String ?? "") : "nothing" }
        let landed = readsUntil(reads: 300) { said().hasPrefix("replaced 1, loaded") || message.exists }
        let words = ReaderReads.settle(app, "the jump's chapter") { print("JUMPSTALL \($0)") }.words
        print("JUMPSTALL \(what): \(said()); message \(message.exists ? message.label : "none"); words \(words.isEmpty ? "none" : "some")")
        XCTAssertTrue(landed, "the stall ended one way or the other within 300 reads: \(said())")
        XCTAssertTrue(said().hasPrefix("replaced 1, loaded"), "the jump's stalled chapter was replaced and its fresh page loaded: \(said())")
        XCTAssertFalse(message.exists, "no message: the fresh page loaded")
        XCTAssertFalse(words.isEmpty, "the jump's chapter shows its words")
    }
}

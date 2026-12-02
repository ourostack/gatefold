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
        // Entry 0, "Chapter I": an anchor in h-0, the first chapter past the cover, which the stall holds. The list
        // starts at chapter one (`ContentsCleaner`), so entry 1 is Chapter II, in h-1, which nothing holds: run
        // 46887595230 jumped there and it loaded in 1.4 s. The list opens on his chapter, mid-book, and builds only the
        // rows near it. Drags inside the list pull it back towards its top; entry 0 is tapped at its middle once that is
        // inside the list and has held still a read. Not `ContentsRow.tap`: it waits for the row to be wholly shown, and
        // a row near the top never was (run 46883792333); its next pull at the list's top closed the sheet. Nor drags
        // across the window: twelve never brought it into view (run 46879544758).
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        XCTAssertTrue(readsUntil(reads: 60) { rows.firstMatch.exists }, "Contents opened")
        let list = app.collectionViews.firstMatch, row = app.buttons["contents.entry.0"]
        var tapped = false, drags = 0, last = CGRect.null
        for _ in 0..<60 where !tapped && list.exists {
            let frame = row.exists ? row.frame : .null
            if !frame.isNull, !frame.isEmpty, list.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                if frame == last {
                    print("JUMPSTALL \(what): jumping to contents.entry.0 after \(drags) drags")
                    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
                    tapped = true
                } else {
                    last = frame
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
                continue
            }
            last = .null
            guard drags < 30 else { break }
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            drags += 1
        }
        XCTAssertTrue(tapped, "entry 0 brought into the list and tapped (contents.entry.0), \(drags) drags, list up \(list.exists)")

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

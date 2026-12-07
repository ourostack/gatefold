import XCTest

/// A jump's chapter whose load stands still is replaced by a fresh page 3 s on, as a turn's is, not left to the 13 s
/// message. On main's iPad (run 46805826419, ReopenAfterControlsUITests) a Catch up jump's chapter was answered and its
/// navigation never committed. The stall's fresh page stepped aside for the jump's placement watch ("the standby slot
/// is a jump's"), and that watch never acts on a chapter that never commits while the old page is up. The page said
/// it didn't load at 13 s, and the chapter came only after Try again, 20 minutes on. Here a Contents jump from `h-1`
/// goes into the first chapter past the cover, `h-0`, whose load stands still in one of the two ways CI has shown, and
/// only that first load: the fresh page's loads at once. The jump must land on the chapter's words by way of the fresh
/// page, and no message shows.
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
            if AppGone.ended(app, "readsUntil") { return false }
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
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.085", "-GatefoldForcePosture", "single",
        ] + stall
        app.launch()
        XCTAssertTrue(readsUntil(reads: 600) { el("reader.pageReady").exists && (el("reader.pageReady").value as? String) == "1" },
                      "the page came up")
        _ = ReaderReads.settle(app, "the opened page") { print("JUMPSTALL \($0)") }
        // Premise: the stall is armed on a chapter, has held nothing yet, and a Contents entry goes into it
        // (`reader.stall`, "N held of <href>; contents entry <id>"). Four reds in a row missed in their setup; a wrong
        // one now fails here, or just after the tap, saying "premise".
        let stallProbe = el("reader.stall")
        func stallNow() -> (held: Int, href: String, entry: String)? {
            guard stallProbe.exists, let value = stallProbe.value as? String, let cut = value.range(of: " held of "),
                  let held = Int(value[..<cut.lowerBound]) else { return nil }
            let rest = value[cut.upperBound...].components(separatedBy: "; contents entry ")
            guard rest.count == 2 else { return nil }
            return (held, rest[0], rest[1])
        }
        guard let armed = stallNow() else {
            XCTFail("premise: no stall armed; reader.stall reads \(stallProbe.exists ? String(describing: stallProbe.value) : "nothing")")
            return
        }
        guard armed.held == 0 else { XCTFail("premise: the stall held \(armed.held) of \(armed.href) before the jump"); return }
        guard Int(armed.entry) != nil else { XCTFail("premise: no Contents entry goes to \(armed.href)"); return }

        for _ in 0..<4 where !app.buttons["reader.contents"].exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
        }
        XCTAssertTrue(app.buttons["reader.contents"].exists, "the controls came up")
        app.buttons["reader.contents"].tap()
        // The row is the one the reader names as going into the stalled file, not one picked by its place: the list
        // starts at chapter one (`ContentsCleaner`), so entry 1 was Chapter II, in a file nothing holds, and run
        // 46887595230 jumped there and loaded in 1.4 s. He reads in h-1, the file after the stalled one (0.085 of the
        // book), so the list, which opens with his chapter centred, opens at its top with the stalled file's row in
        // view: drags near the top pull the sheet down, and in run 46891862142 one closed it and another lost the row
        // between finding it and reading its frame. A drag is left only as the way back from a list that opens lower.
        // The row is tapped at its middle once that is inside the list and has held still a read. Not
        // `ContentsRow.tap`: it waits for the row to be wholly shown, and a row near the top never was (run 46883792333).
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        XCTAssertTrue(readsUntil(reads: 60) { rows.firstMatch.exists }, "Contents opened")
        let list = app.collectionViews.firstMatch, row = app.buttons["contents.entry.\(armed.entry)"]
        var tapped = false, drags = 0, last = CGRect.null
        for _ in 0..<60 where !tapped {
            guard list.exists else { break }
            let frame = row.exists ? row.frame : .null
            if !frame.isNull, !frame.isEmpty, list.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                if frame == last {
                    print("JUMPSTALL \(what): jumping to \(row.identifier), into \(armed.href), after \(drags) drags")
                    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
                    tapped = true
                } else {
                    last = frame
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
                continue
            }
            last = .null
            // Premise: the named row is in the list. Once the list's first row is in view and it is not, more drags
            // would only pull at its top and close the sheet.
            let first = app.buttons["contents.entry.0"]
            if first.exists, list.frame.contains(CGPoint(x: first.frame.midX, y: first.frame.midY)) {
                let shown = rows.allElementsBoundByIndex.prefix(6).map(\.identifier)
                XCTFail("premise: contents.entry.\(armed.entry), into \(armed.href), is not in the list; its top rows are \(shown)")
                return
            }
            guard drags < 30 else { break }
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65)),
                       withVelocity: .slow, thenHoldForDuration: 0.3)
            drags += 1
        }
        XCTAssertTrue(tapped, "a row into \(armed.href) brought into the list and tapped, \(drags) drags, list up \(list.exists)")
        guard tapped else { return }

        // The fresh page is made 3 s after the stall and loads at once; 300 reads (30 s or more) is well past that, and
        // past the 13 s message a deferred replacement ends in.
        let stalled = el("reader.stalledLoad"), message = el("reader.loadMessage")
        func said() -> String { stalled.exists ? (stalled.value as? String ?? "") : "nothing" }
        // Premise: the jump's load is the stalled one; the stall holds it within seconds of the tap.
        let held = readsUntil(reads: 60) { (stallNow()?.held ?? 0) >= 1 }
        guard held else {
            XCTFail("premise: the jump's load was not the stalled one: nothing held of \(armed.href) 60 reads after the tap "
                    + "(reader.stall \(stallNow().map { "\($0.held) held" } ?? "gone"), stalledLoad \(said()))")
            return
        }
        let landed = readsUntil(reads: 300) { said().hasPrefix("replaced 1, loaded") || message.exists }
        let words = ReaderReads.settle(app, "the jump's chapter") { print("JUMPSTALL \($0)") }.words
        print("JUMPSTALL \(what): \(said()); message \(message.exists ? message.label : "none"); words \(words.isEmpty ? "none" : "some")")
        XCTAssertTrue(landed, "the stall ended one way or the other within 300 reads: \(said())")
        XCTAssertTrue(said().hasPrefix("replaced 1, loaded"), "the jump's stalled chapter was replaced and its fresh page loaded: \(said())")
        XCTAssertFalse(message.exists, "no message: the fresh page loaded")
        XCTAssertFalse(words.isEmpty, "the jump's chapter shows its words")
        // What he sees where the page said it didn't load before: kept with the shard's logs for the pull request's
        // picture (a passing shard uploads no result bundle, so an attachment would be lost).
        if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent("jump-stalled-\(what.replacingOccurrences(of: " ", with: "-")).png"))
        }
    }
}

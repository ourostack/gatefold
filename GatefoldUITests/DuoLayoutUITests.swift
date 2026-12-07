import XCTest

/// The reader's layout holds still on the Duo, judged by frames (Ari, build 39, 2026-11-15).
///
/// - The open Duo held upright reports a status column at its top trailing corner only while the status bar is up.
///   The reader hid the status bar wherever such a column sat under its Close button, so the column went, so the
///   status bar came back, and so on several times a second: Close and the side controls jumped about 150 pt, the
///   clock showed through, and every flip moved the page and reflowed it. `-GatefoldStatusColumn` reports such a
///   column (top trailing, 144 x 82 pt) while the status bar is up, on any screen, so this runs without a hinge.
/// - Scrolling on the closed Duo, the chapter's running head sat over the first line of text, and the text stopped
///   38 pt below the top. In scroll mode the text runs to the screen's top and no running head is drawn over it.
///
/// Waits are judged in reads of the app (each at least 0.1 s), never seconds; `HangGuard` only catches a hang.
@MainActor
final class DuoLayoutUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = true; app = XCUIApplication() }
    override func tearDown() { app.terminate() }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private var hung = false
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int) {
        if hung { return (false, 0) }
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { hung = true; return (false, read) }
            if done() { return (true, read) }
            if Date() > guardEnds { hung = true; return (false, read) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return (false, reads)
    }

    private func open(_ extra: [String]) {
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", "gutenberg-pride-and-prejudice",
                               "-GatefoldGoTo", "0.31", "-GatefoldTheme", "daylight"] + extra
        app.launch()
        let ready = readsUntil(reads: 1200) { el("reader.pageReady").exists && (el("reader.pageReady").value as? String) == "1" }
        XCTAssertTrue(ready.ok, "the book opened (\(ready.reads) reads)")
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// One look at the top chrome: Close's frame, the status bar's state and the reflows so far.
    private struct Look: Equatable, CustomStringConvertible {
        var close: CGRect?
        var statusBar: String
        var reflow: String
        var description: String { "close \(close.map { "\($0)" } ?? "gone") status bar \(statusBar) reflow \(reflow)" }
    }

    private func look() -> Look {
        let close = el("reader.close")
        let status = el("reader.statusBar")
        let reflow = el("reader.reflow")
        return Look(close: close.exists ? close.frame : nil,
                    statusBar: status.exists ? status.label : "gone",
                    reflow: reflow.exists ? (reflow.value as? String) ?? "" : "gone")
    }

    /// With the controls up and nothing touched, Close, the status bar and the page hold still: 30 looks in a row
    /// (about 3 s or more) the same, once they have settled. Before the fix they changed several times a second.
    private func checkTheChromeHoldsStill(_ extra: [String], file: StaticString = #filePath, line: UInt = #line) {
        open(["-GatefoldStatusColumn", "YES", "-GatefoldShowChrome", "YES"] + extra)
        let up = readsUntil(reads: 100) { el("reader.close").exists }
        XCTAssertTrue(up.ok, "the controls came up", file: file, line: line)
        // Let the controls' arrival and any first settle pass: up to 30 reads for 5 equal looks running.
        var last = look(), same = 0
        _ = readsUntil(reads: 30) {
            let now = look()
            same = now == last ? same + 1 : 0
            last = now
            return same >= 5
        }
        let settled = look()
        var changes: [String] = []
        for i in 1...30 {
            let now = look()
            if now != settled, changes.count < 6 { changes.append("look \(i): \(now)") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        shot("chrome-held")
        XCTAssertTrue(changes.isEmpty, "the controls held still for 30 looks from \(settled); they changed: \(changes.joined(separator: "; "))",
                      file: file, line: line)
        // Close sits inside the window and clear of the status bar's column whenever the status bar is up.
        if let close = settled.close {
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(close), "Close \(close) inside the window \(window)", file: file, line: line)
            if settled.statusBar == "shown" {
                let column = CGRect(x: window.maxX - 144, y: window.minY, width: 144, height: 82)
                XCTAssertFalse(close.intersects(column), "Close \(close) clear of the status column \(column)", file: file, line: line)
            }
        }
    }

    func testTheChromeHoldsStillBesideAStatusColumnScrolling() { checkTheChromeHoldsStill(["-GatefoldPageTurn", "scroll"]) }

    func testTheChromeHoldsStillBesideAStatusColumnTurningPages() { checkTheChromeHoldsStill(["-GatefoldPageTurn", "slide"]) }

    /// Scrolling, the text runs to the top of the screen, and no running head is drawn over it. The folded Duo had
    /// its head over a line at (24, 33.8), and the page 46 pt down (Ari, build 39; Ouro Feel on gatefold#413).
    func testScrollingTextRunsToTheTopWithNoHeadOverIt() { checkScrollingTop([]) }

    /// The same on two facing pages with a status column at the top (the open Duo): Ouro Feel on gatefold#413 found
    /// both heads at y = -9 over the text there, and the page pushed down out of the window.
    func testScrollingSpreadRunsToTheTopWithNoHeadOverIt() {
        checkScrollingTop(["-GatefoldForcePosture", "spread", "-GatefoldStatusColumn", "YES"])
    }

    /// On the folded Duo, the cover screen's status column reaches down to 174 pt while Contents is up and back to
    /// 82 pt once it closes. The page settles its top once and holds it through that: before the fix it moved with
    /// the column, reflowed twice, and the second reflow never settled, so the next turn never landed
    /// (SingleColumnUITests on gatefold#415's CI). On a screen with no status column it holds still all the same.
    func testContentsOpenedAndClosedLeavesThePageWhereItWas() {
        open([])
        let page = el("reader.page")
        let reflow = el("reader.reflow")
        let contents = app.buttons["reader.contents"]
        func still() -> (frame: CGRect, reflows: String) {
            var last = (frame: CGRect.null, reflows: ""), same = 0
            _ = readsUntil(reads: 100) {
                let now = (frame: page.exists ? page.frame : .null, reflows: (reflow.value as? String) ?? "")
                same = now.frame == last.frame && now.reflows == last.reflows && !now.reflows.hasSuffix("reflowing") ? same + 1 : 0
                last = now
                return same >= 5
            }
            return last
        }
        func tapMiddle(until done: () -> Bool) {
            for _ in 0..<3 where !done() {
                page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                _ = readsUntil(reads: 25, done)
            }
        }
        let before = still()
        tapMiddle { contents.exists && contents.isHittable }
        XCTAssertTrue(contents.exists, "the controls came up")
        contents.tap()
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ OR identifier BEGINSWITH %@", "contents.current", "contents.entry."))
        XCTAssertTrue(readsUntil(reads: 100) { rows.firstMatch.exists }.ok, "Contents opened")
        // Closed by its close button: a swipe down starts on a row (a slow simulator takes it for a tap and jumps
        // there) or on the tabs (it changes tab and leaves the sheet up).
        let done = app.buttons["contents.close"].firstMatch
        XCTAssertTrue(done.exists, "Contents has its close button")
        done.tap()
        XCTAssertTrue(readsUntil(reads: 100) { !done.exists && !rows.firstMatch.exists }.ok, "Contents closed")
        tapMiddle { !contents.exists }
        XCTAssertFalse(contents.exists, "the controls went down")
        let after = still()
        shot("after-contents")
        XCTAssertEqual(after.frame, before.frame, "the page holds its place through Contents")
        XCTAssertEqual(after.reflows.split(separator: " ").first, before.reflows.split(separator: " ").first,
                       "no reflow for opening and closing Contents (\(before.reflows) then \(after.reflows))")
    }

    /// After a scrubber jump with the controls up, the folded Duo's foot had no room for "Back to where you were" beside
    /// the scrubber: the pill took a few characters' width, its label wrapped a fragment a line ("Bac / k to / whe"), it
    /// covered the scrubber, and the taller pill pushed the bar up over the text (review panel 2026-11-22, duo-*-09/10).
    /// The pill keeps its label on one line, clear of the scrubber, and Search stays where it stood before the jump.
    func testBackAfterAJumpKeepsItsLabelAndLeavesTheBarWhereItWas() {
        open([])
        let page = el("reader.page")
        let search = app.buttons["reader.search"]
        let scrubber = el("reader.scrubber")
        for _ in 0..<3 where !search.exists {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 25) { search.exists }
        }
        XCTAssertTrue(search.exists && scrubber.exists, "the controls came up")
        // The bar's frames before the jump, once the controls have finished arriving: 5 equal looks running.
        var bar = CGRect.null, same = 0
        _ = readsUntil(reads: 60) {
            let now = search.exists ? search.frame : .null
            same = now == bar ? same + 1 : 0
            bar = now
            return same >= 5
        }
        scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)))
        let back = app.buttons["reader.back"].firstMatch
        XCTAssertTrue(readsUntil(reads: 100) { back.exists && search.exists }.ok, "the way back came up with the controls")
        // Let the pill's arrival finish: 5 equal looks running.
        var pill = CGRect.null
        same = 0
        _ = readsUntil(reads: 60) {
            let now = back.exists ? back.frame : .null
            same = now == pill ? same + 1 : 0
            pill = now
            return same >= 5
        }
        shot("back-after-jump")
        XCTAssertLessThanOrEqual(pill.height, 50, "the pill's label sits on one line (pill \(pill))")
        XCTAssertGreaterThanOrEqual(pill.width, 150, "the pill is as wide as its label (pill \(pill))")
        if scrubber.exists {
            XCTAssertFalse(pill.intersects(scrubber.frame), "the pill \(pill) is clear of the scrubber \(scrubber.frame)")
        }
        XCTAssertEqual(search.frame.minY, bar.minY, accuracy: 0.5, "the bar holds still for the pill (Search at \(bar), then \(search.frame))")
    }

    private func checkScrollingTop(_ extra: [String], file: StaticString = #filePath, line: UInt = #line) {
        open(["-GatefoldPageTurn", "scroll"] + extra)
        let page = el("reader.page")
        XCTAssertTrue(readsUntil(reads: 100) { page.exists }.ok, "the page is up", file: file, line: line)
        // Let a late camera report settle the page (`PageTop`): 5 equal looks running, within 60 reads.
        var last = CGRect.null, same = 0
        _ = readsUntil(reads: 60) {
            let now = page.exists ? page.frame : .null
            same = now == last ? same + 1 : 0
            last = now
            return same >= 5
        }
        shot("scroll-top")
        let window = app.windows.firstMatch.frame
        let frame = page.exists ? page.frame : .null
        XCTAssertEqual(frame.minY, window.minY, accuracy: 0.5, "the scrolling page starts at the screen's top (\(frame), window \(window))",
                       file: file, line: line)
        XCTAssertTrue(window.insetBy(dx: -0.5, dy: -0.5).contains(frame), "the scrolling page \(frame) lies inside the window \(window)",
                      file: file, line: line)
        // Scrolling text runs up through the top band, so no running head is drawn at all, on one page or two.
        for id in ["reader.runningHead", "reader.runningHead.book"] {
            let head = el(id)
            XCTAssertFalse(head.exists, "no \(id) while scrolling (one at \(head.exists ? "\(head.frame)" : "-"), page \(frame))",
                           file: file, line: line)
        }
    }

    /// Search shows each match and marks it on the page. On the folded Duo the review panel of 2026-11-22 found each
    /// result's three lines spent on the words before the match, so the bold match never showed, and the page it
    /// jumped to had nothing marked. A result now opens a few words before its match, and the jump underlines it.
    func testSearchShowsTheMatchAndMarksItOnThePage() {
        open(["-GatefoldSheet", "search"])
        let field = app.searchFields.firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { field.exists }.ok, "Search opened")
        field.tap()
        field.typeText("Darcy")
        let result = app.buttons["search.result"].firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { result.exists }.ok, "a result")
        shot("search-results")
        let label = result.label
        let match = label.range(of: "Darcy")
        XCTAssertNotNil(match, "the result shows its match: \(label.count) characters")
        if let match {
            let before = label.distance(from: label.startIndex, to: match.lowerBound)
            XCTAssertLessThanOrEqual(before, 60, "the match comes within the result's first words, after \(before) characters")
        }
        result.tap()
        let marked = readsUntil(reads: 300) {
            let value = el("reader.underline").value as? String ?? ""
            return (Int(value.split(separator: " ").last ?? "") ?? 0) > 0
        }
        shot("search-landed")
        XCTAssertTrue(marked.ok, "the match is marked on the page it jumped to (\(el("reader.underline").value as? String ?? "no probe"))")
        guard marked.ok else { return }
        // The mark stays while he is on its page, as Apple Books' search mark does. It went on a timer about 9 s
        // after the jump (review panel 2026-11-22: ipad-light-13 had none), so whether he saw it depended on how
        // fast the jump landed. Its lifetime is the thing checked, so this reads on for 10 s of wall time.
        let markedAt = Date()
        while Date().timeIntervalSince(markedAt) < 10 { _ = el("reader.underline").value; RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
        let later = el("reader.underline").value as? String ?? ""
        XCTAssertGreaterThan(Int(later.split(separator: " ").last ?? "") ?? 0, 0, "the match's mark went while he was still on its page (\(later))")
    }

    /// A search lands on its match's page in one move: the veil lifts onto that page and nothing moves after it
    /// (gatefold#653). Into another chapter, the veil lifted onto the page Readium guessed by progression, the old page
    /// and that one drawn at once as it faded, and the page then jumped on to the match: three pages for one tap. With
    /// the match found under the veil, the folded Duo still lifted onto the page after it, the match off screen and never
    /// marked (jank run 46061730708). The app says which happened (`reader.jumpLanding`: the words in view as the veil
    /// lifted, against the match and against those in view once it is marked; the probe never shows the words).
    func testASearchLandsOnItsMatchInOneMove() {
        open(["-GatefoldSheet", "search"])
        let field = app.searchFields.firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { field.exists }.ok, "Search opened")
        field.tap()
        field.typeText("Darcy")
        let result = app.buttons["search.result"].firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { result.exists }.ok, "a result")
        result.tap()
        let landing = el("reader.jumpLanding")
        let landed = readsUntil(reads: 600) { (landing.value as? String ?? "").hasPrefix("search: ") }
        shot("search-landed-once")
        XCTAssertTrue(landed.ok, "the search jump landed and marked its match (\(landed.reads) reads)")
        XCTAssertEqual(landing.value as? String, "search: lifted on its page", "the veil lifted onto the match's own page")
    }

    /// A search whose veil let go before its page was pictured still lands on its match, marked. Every search on CI's Duo
    /// took 5.4 to 12 s to arrive, past the veil's 5 s, and the page then moved on by one as the chapter finished its
    /// layout; the match was looked for again at the jump's return, racing that slip, and three searches on #682's
    /// run 46214445306 lost it, the mark off screen. Here the veil always lets go first (its limit at 1 s), and the
    /// match must be on the page once it stands still. It must also be there from the start: with the veil gone he sees
    /// every move, and the page went back one to its match on 18 of 20 such searches (probe run 46259759145) as Readium's
    /// first mark made the chapter lay out again, a title-page table row one line shorter.
    func testASearchWhoseVeilLetGoLandsOnItsMarkedMatch() {
        open(["-GatefoldSheet", "search", "-GatefoldVeilLimitSeconds", "1"])
        let field = app.searchFields.firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { field.exists }.ok, "Search opened")
        field.tap()
        field.typeText("Darcy")
        let result = app.buttons["search.result"].firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { result.exists }.ok, "a result")
        result.tap()
        let landing = el("reader.jumpLanding")
        let landed = readsUntil(reads: 600) { (landing.value as? String ?? "").hasPrefix("search: ") }
        shot("search-let-go-landed")
        XCTAssertTrue(landed.ok, "the search jump landed (\(landed.reads) reads)")
        XCTAssertTrue(el("reader.veilLetGo").exists, "the search's veil never let go, so this checked nothing")
        XCTAssertEqual(landing.value as? String, "search: lifted on its page", "the page he was left on isn't the match's, or it moved back to it in front of him")
        let underline = el("reader.underline").value as? String ?? ""
        XCTAssertGreaterThan(Int(underline.split(separator: " ").last ?? "") ?? 0, 0, "the match isn't marked on the page (\(underline))")
        XCTAssertFalse((el("reader.matchFrame").value as? String ?? "").isEmpty, "the match's mark isn't on screen")
    }

    /// A search hit lands clear of every button (gatefold#652). On the folded Duo, searched the way he does (controls
    /// up, Search, the first "Darcy"), the match landed on the page's second-to-last line, and the way back, standing
    /// on its own row above the bar, hid all of "Darcy's" but its last letters. Nothing more is touched after the tap:
    /// whatever shows then, controls or the way back, must leave the match in view (`reader.matchFrame`, where the
    /// app drew its mark, in window points).
    func testASearchHitStandsClearOfEveryButton() {
        open([])
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let search = el("reader.search")
        XCTAssertTrue(readsUntil(reads: 100) { search.exists && search.isHittable }.ok, "the controls came up")
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { field.exists }.ok, "Search opened")
        field.tap()
        field.typeText("Darcy")
        let result = app.buttons["search.result"].firstMatch
        XCTAssertTrue(readsUntil(reads: 300) { result.exists }.ok, "a result")
        result.tap()
        let probe = el("reader.matchFrame")
        let found = readsUntil(reads: 600) { !(probe.value as? String ?? "").isEmpty }
        XCTAssertTrue(found.ok, "the search landed and its match was marked (\(found.reads) reads)")
        let parts = (probe.value as? String ?? "").split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return XCTFail("no match frame: \(probe.value as? String ?? "nil")") }
        let match = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
        let back = el("reader.back")
        XCTAssertTrue(readsUntil(reads: 100) { back.exists && back.isHittable }.ok, "the way back came up")
        // The pill's own animation (Motion.chrome) ends before anything is judged.
        _ = readsUntil(reads: 8) { false }
        shot("search-hit-clear")
        for id in ["reader.back", "reader.close", "reader.bookmark", "reader.scrubber", "reader.contents", "reader.share",
                   "reader.appearance", "reader.search"] {
            let control = el(id)
            guard control.exists, control.isHittable else { continue }
            XCTAssertFalse(control.frame.insetBy(dx: -4, dy: -4).intersects(match),
                           "\(id) at \(control.frame) stands on the search match at \(match)")
        }
    }
}

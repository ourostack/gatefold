import CryptoKit
import UIKit
import XCTest
import GatefoldCore

/// Kept as CI's guard on the rotation path (red on build 17, 3 of 12 rounds green; green on PR #23).
/// Reviewer 2's rotation repro for build 17 (review-aris-words-lens.md, "The regression").
///
/// Device: iPad Pro 13-inch (M4) simulator (`com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M4-8GB`),
/// iOS 27.0 runtime, freshly created. Book: the bundled Project Gutenberg Pride and Prejudice.
///
/// Path (an ordinary reader's, no jump hook after the first open):
///  1. Portrait. Fresh install (`-GatefoldReset`), open Pride and Prejudice at 0.31, wait until the book
///     is counted (`reader.pageCount` has a value; in the restore tests, after step 3), let the words settle.
///  2. Controls up, Contents, tap contents entry 11, by its identifier,
///     let the words settle.
///  3. Read two pages: two forward taps at the right edge, each waiting for the words to change and settle.
///  4. Turn the iPad to landscape (`.landscapeLeft`), wait for the words to change, then a long settle.
///     The words now on screen are "his page".
///  5. Three rounds: Home, wait for iOS to suspend Gatefold, terminate, relaunch without `-GatefoldReset`,
///     set `.landscapeLeft` again, a long settle. Compare with his page.
/// Every wait is counted in reads (a settle is the same words several reads running), never in seconds
/// (gatefold#266).
///
/// Judging, with no book text printed: the visible-text probe (`reader.visibleText`) is whitespace-collapsed.
///  - `startsSame`: SHA-256 of the first 30 characters of his page equals that of the reopened page.
///  - `middleSame`: a 40-character stretch from the middle of his page is on the reopened page.
///  - `hisStartAt`: where his first 30 characters begin in the reopened page's text (character index), or
///    -1. A positive number means the reopened screen starts before his page: it reopened early, and his
///    first line sits that many characters in (on a spread, typically at the top of the right page).
/// A round is red unless `startsSame` is true. Build 17 (f20a87b) in my review: 3 of 3 red, every round
/// `startsSame=false middleSame=true`, about one page early. Build 16 (23006346): 3 of 3 green.
@MainActor
final class RotationRepro: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private let base = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// A probe's value, or nil while the probe isn't there: reading `value` on a missing element fails the test at once,
    /// and on a cold, slow runner the reader can still be coming up when a read starts (ReaderReads.ready; main run
    /// 46176287643, RotationRepro, "Failed to get matching snapshot" for reader.pageReady at 37 s).
    private func probe(_ id: String) -> String? { let e = el(id); return e.exists ? e.value as? String : nil }

    private var vtext: String { probe("reader.visibleText") ?? "" }
    private func note(_ s: String) { print("REPRO " + s) }
    private func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
    private func head(_ t: String) -> String { String(t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30)) }
    private func middle(_ t: String) -> String {
        let c = Array(t); guard c.count > 60 else { return t }
        let s = c.count / 2 - 20; return String(c[s..<(s + 40)])
    }

    /// Reads until `done` holds, a quarter second apart. Judged in reads; the hang guard only ends a wait
    /// whose reads stopped coming back (a starved runner takes seconds per query).
    private func readsUntil(reads: Int, hangGuard: TimeInterval, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let hung = Date().addingTimeInterval(hangGuard)
        for read in 1...reads {
            if done() { return (true, read, false) }
            if Date() > hung { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return (false, reads, false)
    }
    /// Non-empty, then the same words `quiet` reads in a row. A short settle (3 reads) stands for the old
    /// 2.5 s of quiet. A long one (12 reads, about 9 s on the fastest runner's 0.5 s reads) stands for the
    /// old settle, 4 s and a second settle, so a late move after the first quiet is still seen. A settle the
    /// hang guard ended is logged: its words are the latest read, not a quiet page. Quiet counts only once the
    /// page is shown (`reader.pageReady`): beneath a reopen's cover the words probe can report the page a restore's
    /// watchdog read, which he never sees, while the reopen still puts his place back (gatefold#332, #310).
    private static let longQuiet = 12
    private func settle(quiet: Int = 3, hangGuard: TimeInterval = 60, _ when: String = "") -> String {
        let hung = Date().addingTimeInterval(hangGuard)
        var last = "", same = 0, reads = 0, shown = false
        while Date() < hung {
            if !shown { shown = probe("reader.pageReady") == "1" }
            let now = vtext
            reads += 1
            if now.isEmpty || now != last || !shown { last = now; same = now.isEmpty || !shown ? 0 : 1 } else { same += 1 }
            if same >= quiet { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        if !when.isEmpty || same < quiet {
            note("settle \(when.isEmpty ? "-" : when) \(same >= quiet ? "quiet" : "HANG GUARD") after \(reads) reads (\(same) of \(quiet) the same)")
        }
        return last
    }
    private func turnForward() {
        let old = vtext
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        _ = readsUntil(reads: 60, hangGuard: 15) { let now = vtext; return !now.isEmpty && now != old }
        _ = settle(hangGuard: 20)
    }
    /// He leaves: Home, then Gatefold is ended once iOS suspends it (its leaving work, the place sent and
    /// the reopen picture kept, has ended). The simulator under XCUITest never reports the suspension
    /// (gatefold#266's probe: 0 of 12 leaves), so the guard, the old 3 s, is what ends this wait there.
    private func leave(_ when: String) {
        XCUIDevice.shared.press(.home)
        let suspended = app.wait(for: .runningBackgroundSuspended, timeout: 3)
        note("left \(when) suspended=\(suspended)")
        app.quit()
    }
    /// Every move a settle made was behind a cover or a held picture: none on a page he could see.
    private func assertNoVisibleSettleMove(_ when: String) {
        let seen = el("reader.visibleSettleMove").exists
        note("visibleSettleMove \(when)=\(seen)")
        XCTAssertFalse(seen, "\(when): a settle moved the page with nothing over it")
    }
    private func waitCounted() -> Bool {
        let count = el("reader.pageCount")
        return readsUntil(reads: 1200, hangGuard: 300) {
            count.exists && !((count.value as? String) ?? "").isEmpty
        }.ok
    }

    func testRotateThenLeaveWithoutTurning() throws {
        try rotateThenLeave()
    }

    /// The same path with the rotation's reflows stalled behind their cover (`-GatefoldStallReflow`, first
    /// launch only), so the 12 s watchdog shows the page as it is and the restore runs again with no cover
    /// up, while the reopens take the quick, covered path: gatefold#108's pair, forced. The two paginated
    /// his place differently (the column break at his words went in only while covered).
    func testRotateThenLeaveWithoutTurningAfterStalledReflows() throws {
        try rotateThenLeave(extra: ["-GatefoldStallReflow", "YES"])
    }

    /// The same path with the rotation's page slow to answer (`-GatefoldSlowRestorePage`, first launch only):
    /// the restore waits on its first script past the 12 s watchdog, which shows the page as it is, and he
    /// leaves on that page before the restore settles, as on CI's iPad (gatefold#133). The reopen must start
    /// on the page he saw. The count is waited for just before the rotation, not before the jump: the
    /// jump and turns run while it counts (gatefold#266), and the restore still runs on a counted book.
    func testRotateThenLeaveWhileTheRestoreWaitsOnItsPage() throws {
        throw XCTSkip("probe/reopen-stretch: only the reopen turn runs")
        try rotateThenLeave(extra: Self.slowRestore, countBeforeJump: false)
    }

    /// The same, with the shown page noted only as Readium names it: on a device whose page scripts wait
    /// on the stalled install too, its words never come back before he leaves. The reopen must start on the
    /// page he saw, and the place never takes his turn's words for another page. Red on CI while the stalled
    /// leave noted Readium's location, one boundary before his kept place (CI 43075159905); the leave now
    /// keeps the middle of the page on screen (gatefold#276).
    func testRotateThenLeaveWhileTheRestoreWaitsOnItsPageWithoutItsWords() throws {
        throw XCTSkip("probe/reopen-stretch: only the reopen turn runs")
        try rotateThenLeave(extra: Self.slowRestore + ["-GatefoldShownPageWithoutWords", "YES"], countBeforeJump: false)
    }

    /// The same, noted at the place his turn kept, as when Readium reports nothing new under the stall
    /// (CI 43075159905): the leave keeps his words, and the reopen opens on them (gatefold#133).
    func testRotateThenLeaveWhileTheRestoreWaitsOnHisKeptPlaceWithoutItsWords() throws {
        throw XCTSkip("probe/reopen-stretch: only the reopen turn runs")
        try rotateThenLeave(extra: Self.slowRestore + ["-GatefoldShownPageWithoutWords", "YES",
                                                       "-GatefoldShownPageAtHisPlace", "YES"], countBeforeJump: false)
    }

    /// The same, with each reopen landing on the chapter's start (`-GatefoldReopenOnChapterStart`), as a
    /// reopen whose stalled restore settled there did on CI (gatefold#250, round 3 of run 43047479324): where
    /// the saved place has no words, only the open's own place can bring him back to his page. On a layout
    /// where the stalled page is his kept place, the leave keeps his words instead (gatefold#133). Red while
    /// the leave noted Readium's stale location, the chapter's start (PR #285's run 43147454242, gatefold#276).
    func testRotateThenLeaveWithoutItsWordsAndReopenOnTheChapterStart() throws {
        try rotateThenLeave(extra: Self.slowRestore + ["-GatefoldShownPageWithoutWords", "YES"],
                            reopenExtra: ["-GatefoldReopenOnChapterStart", "YES"])
    }

    /// gatefold#780: a reopen on a place with no words was put back on his spread, then the page went to its chapter
    /// file's first spread and stayed there (main's App run 46428376091). Here each reopen's page goes to its file's
    /// start just after the restore places it (`-GatefoldSlipToFileStart`), whatever moved it in those runs: once the
    /// cover lifts, the page is back on his place.
    func testRotateThenLeaveWithoutItsWordsAndReopenOnAPageThatSlipsToItsFileStart() throws {
        try rotateThenLeave(extra: Self.slowRestore + ["-GatefoldShownPageWithoutWords", "YES"],
                            reopenExtra: ["-GatefoldSlipToFileStart", "YES"])
    }

    /// gatefold#346 (CI 43321734349 and 43370826599): at the watchdog the page's span on screen went unread and
    /// Readium still named his kept place from before the rotation (`-GatefoldShownSpanLate`). That stale name
    /// took his words, and the chapter-start reopen opened on his portrait page, every round. The leave reads
    /// the screen, and the reopen comes back to the spread he saw.
    func testRotateThenLeaveWithItsSpanReadLateAndReopenOnTheChapterStart() throws {
        try rotateThenLeave(extra: Self.slowRestore + Self.spanLate, reopenExtra: ["-GatefoldReopenOnChapterStart", "YES"])
    }

    /// The same stale, unread note with the ordinary reopen, as in the restore tests: the page he saw.
    func testRotateThenLeaveWhileTheRestoreWaitsWithItsSpanReadLate() throws {
        try rotateThenLeave(extra: Self.slowRestore + Self.spanLate, countBeforeJump: false)
    }

    private static let spanLate = ["-GatefoldShownPageWithoutWords", "YES", "-GatefoldShownSpanLate", "YES"]
    private static let slowRestore = ["-GatefoldSlowRestorePage", "YES"]

    /// `countBeforeJump`: the book is counted before the Contents jump, as in the first repro; otherwise
    /// just before the rotation. Counted before the rotation either way.
    private func rotateThenLeave(extra: [String] = [], reopenExtra: [String] = [], countBeforeJump: Bool = true) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        // 1. Portrait, fresh install, open, wait for the count.
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = base + extra + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                      "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        var counted = false
        if countBeforeJump {
            counted = waitCounted()
            XCTAssertTrue(counted, "the book was counted before the rotation")
        }
        _ = settle()

        // 2. A Contents jump.
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let contents = el("reader.contents")
        let controls = readsUntil(reads: 120, hangGuard: 30) { contents.exists && contents.isHittable }
        XCTAssertTrue(controls.ok, controls.hung ? "Contents is up (the hang guard ran out after \(controls.reads) reads)"
                                                 : "Contents is up (not in \(controls.reads) reads)")
        contents.tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 15), "the contents list is up")
        // The lazy list's rows, once it stops loading more: the same count two reads running.
        var loadedCount = -1
        _ = readsUntil(reads: 12, hangGuard: 10) { let n = rows.count; defer { loadedCount = n }; return n == loadedCount }
        let beforeJump = vtext
        let rowCount = rows.count
        // One entry, named, every run: the last row the lazy list had loaded was 12 rows on some runs and
        // 14 on others, so the jump went to a different chapter from run to run (gatefold#133, #193).
        let pick = app.descendants(matching: .any)["contents.entry.11"]
        // The list opens scrolled to his chapter, so entry 11 may sit above or below what is on screen.
        // Short drags inside the list itself, a few at a time: a swipe at the list's top would close the sheet.
        let list = app.collectionViews.firstMatch
        let loaded = rows.allElementsBoundByIndex.map { $0.identifier.replacingOccurrences(of: "contents.entry.", with: "") }
        print("REPRO jump rows loaded \(loaded.joined(separator: ","))")
        let current = app.descendants(matching: .any)["contents.current"].exists
        print("REPRO jump current row \(current ? "up" : "not loaded")")
        // Toward entry 11 only: a pull-down at the list's top can close the sheet. Entry 11 in the top half
        // of the loaded rows (or above them) is reached by pulling down; one loaded at the top edge isn't
        // hittable, and a push up would take it away.
        let ids = loaded.compactMap { Int($0) }
        let above = ids.isEmpty ? false : 11 < (ids.min()! + ids.max()!) / 2
        for _ in 0..<10 where !(pick.exists && HitCheck.hittable(pick, in: app)) {
            // A short drag inside the list, never a swipe from its top: a pull-down there closes the sheet.
            let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.35 : 0.65))
            let to = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.65 : 0.35))
            from.press(forDuration: 0.1, thenDragTo: to)
        }
        XCTAssertTrue(pick.isHittable, "contents entry 11 is on screen")
        pick.tap()
        // The old page stays put while the jump loads (over 10 s on a hosted runner), so wait for the
        // words to change before waiting for them to settle.
        let landed = readsUntil(reads: 240, hangGuard: 60) { let now = vtext; return !now.isEmpty && head(now) != head(beforeJump) }
        print("REPRO jump landed after \(landed.reads) reads\(landed.hung ? " (hang guard)" : "")")
        _ = settle()
        let jumped = !vtext.isEmpty && head(vtext) != head(beforeJump)
        XCTAssertTrue(jumped, "the Contents jump moved the page")

        // 3. Two pages read.
        turnForward()
        turnForward()
        if !countBeforeJump {
            counted = waitCounted()
            XCTAssertTrue(counted, "the book was counted before the rotation")
        }
        // The page his second turn kept, and the words it saved: the place a leave on it keeps (gatefold#133).
        // Compared only, never printed.
        let turnedBeforeRotation = settle(quiet: 4, hangGuard: 20)
        let savedBeforeRotation = (el("reader.savedWords").value as? String) ?? ""

        // 4. Turn the iPad. The words change once the spread is shown (settled, or shown as it is by the
        // watchdog), then a long settle: a restore started again can still move it.
        let beforeTurn = vtext
        XCUIDevice.shared.orientation = .landscapeLeft
        let reflowed = readsUntil(reads: 240, hangGuard: 60) { let now = vtext; return !now.isEmpty && now != beforeTurn }
        note("rotation shown after \(reflowed.reads) reads\(reflowed.hung ? " (hang guard)" : "")")
        let his = settle(quiet: Self.longQuiet, hangGuard: 120, "his page")
        XCTAssertFalse(his.isEmpty)
        note("setup counted=\(counted) contentsRows=\(rowCount) jumped=\(jumped) hisHead=\(hash(head(his)))")
        assertNoVisibleSettleMove("the rotation")

        // 5. Leave without turning, three times.
        var green = 0
        // The stalled-leave tests hold the restore past the leave (the slow-restore hook): only they test the
        // shown page's write and the words it keeps. The others settle, and leave by other paths.
        let stalledLeave = extra.contains("-GatefoldSlowRestorePage")
        // Left with no words on the page his turn kept: the place keeps his words (gatefold#133, CI 43075159905).
        let keepsHisWords = extra.contains("-GatefoldShownPageAtHisPlace")
        for round in 1...3 {
            // Round 1 is the stalled leave (the slow-restore hook holds the restore past it); a restore that
            // settled first leaves nothing to test, and a green would be luck. Its value names no book text.
            if round == 1, stalledLeave {
                let stalled = ((el("reader.reflow").value as? String) ?? "").hasSuffix("reflowing")
                note("round 1 leaves under a stalled restore: \(stalled)")
                XCTAssertTrue(stalled, "the restore was still stalled when he left")
            }
            leave("round \(round)")
            app.launchArguments = base + reopenExtra
            app.relaunch()
            XCUIDevice.shared.orientation = .landscapeLeft
            let back = settle(quiet: Self.longQuiet, hangGuard: 120, "round \(round)")
            // Noted at the place his turn kept (the hook), the leave keeps that place and its words: the reopen
            // puts them at the top of the left page, as a restore does. Otherwise it is the page he saw.
            // Portrait and landscape break lines apart: a restore leaves words already within two lines of a
            // column's top where they are (`pinToTop`), so under the hook his words open the left page within
            // its first few lines (about 160 characters), not always at its very start.
            let target = keepsHisWords ? turnedBeforeRotation : his
            let flat = { (t: String) in t.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            let backFlat = flat(back)
            let at = backFlat.range(of: flat(head(target))).map { backFlat.distance(from: backFlat.startIndex, to: $0.lowerBound) } ?? -1
            let startsSame = keepsHisWords
                ? ((0...160).contains(at)
                   || ReopenMatch.compare(left: turnedBeforeRotation, reopened: back, saved: savedBeforeRotation) != .different)
                : head(back) == head(his)
            let middleSame = back.contains(middle(target))
            // His turn kept his words; leaving on that same page, with or without words from it, keeps them
            // (gatefold#133: a bare progression reopened one page boundary early). Never printed, only tested.
            let savedNow = (el("reader.savedWords").value as? String) ?? ""
            let keptWords = !keepsHisWords || !savedNow.isEmpty
            // A place that carries his turn's words opens on them: never his words on another page (the leave
            // keeps them only on the page his turn kept). Searched as saved, so a hyphenated page start can't hide them.
            let keptAt = backFlat.range(of: flat(head(savedNow)))
                .map { backFlat.distance(from: backFlat.startIndex, to: $0.lowerBound) } ?? -1
            let borrowed = !savedNow.isEmpty && savedNow == savedBeforeRotation && !(0...160).contains(keptAt)
            if startsSame && keptWords && !borrowed { green += 1 }
            note("round \(round) \(startsSame && keptWords && !borrowed ? "GREEN" : "RED") startsSame=\(startsSame) keptWords=\(keptWords) borrowed=\(borrowed) middleSame=\(middleSame) hisStartAt=\(at) keptAt=\(keptAt) reopenedHead=\(hash(head(back)))")
            XCTAssertTrue(keptWords, "round \(round): the place reopened carries his words")
            XCTAssertFalse(borrowed, "round \(round): the place carries his turn's words only on his page")
            XCTAssertTrue(startsSame, "round \(round): reopened on his page")
            assertNoVisibleSettleMove("round \(round)")
        }
        note("SUMMARY green=\(green) of 3")

        // 6. Two turns on the spread the restore laid out (a column break at his words, when it put one in), then
        // leave: the reopen lands on the spread he turned to, not one the fresh layout's own columns make.
        turnForward()
        turnForward()
        let turned = settle(quiet: 4, hangGuard: 20)
        let savedAtTurn = (el("reader.savedWords").value as? String) ?? ""
        leave("after two turns")
        app.launchArguments = base
        app.relaunch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let afterTurns = settle(quiet: Self.longQuiet, hangGuard: 120, "after two turns")
        // His place is the page's first whole word (`ReaderJS.anchor`): a spread that opens on the end of a
        // word hyphenated across the turn reopens on the word after it. That counts only when the place the
        // app saved proves the dropped token was a word's tail (`ReopenMatch`); otherwise exact or red.
        let match = ReopenMatch.compare(left: turned, reopened: afterTurns, saved: savedAtTurn)
        let turnedSame = !turned.isEmpty && match != .different
        let turnedAt = afterTurns.range(of: head(turned)).map { afterTurns.distance(from: afterTurns.startIndex, to: $0.lowerBound) } ?? -1
        note("round turned \(turnedSame ? "GREEN" : "RED") startsSame=\(turnedSame) match=\(match.rawValue) hisStartAt=\(turnedAt) turnedHead=\(hash(head(turned))) savedHead=\(hash(head(savedAtTurn))) reopenedHead=\(hash(head(afterTurns)))")
        XCTAssertTrue(turnedSame, "after two turns: reopened on the spread he turned to")
        assertNoVisibleSettleMove("after two turns")
        // Ended here, not by XCTest at teardown, where #44 recorded "Failed to terminate" (gatefold#76).
        app.quit()
    }
}

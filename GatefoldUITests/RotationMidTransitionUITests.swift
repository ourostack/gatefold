import CryptoKit
import UIKit
import XCTest

/// A turn of the iPad that arrives while the page is still moving (a Contents jump still loading its
/// chapter, a page turn mid-flight) must still end on a whole spread. A cold iPad in build 19 could keep
/// the old portrait page up under a frozen leaf, the right page blank, past 14 s. Both halves of the
/// spread must carry words within 20 s of the turn. No book text is printed.
@MainActor
final class RotationMidTransitionUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = true; app = XCUIApplication() }
    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// Reads of the app until `done`, never seconds (gatefold#94, as FineTuneTap in #121): each read waits at least
    /// 0.1 s, so `reads` sets the floor a fast runner gets (the old seconds). The hang guard only catches a hang:
    /// `HangGuard` sizes it from `reads` and ends it before the step does (gatefold#223; the fixed 120 s and 180 s
    /// it replaces would end these waits after about 6 and 10 reads at the slowest read seen, long before their caps).
    /// After one wait hangs, later waits answer at once and the spread isn't judged, so the test ends with its own
    /// failure and leaves the shard's later tests their time (gatefold#223 review). Per test: each gets an instance.
    private var hung = false
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        if hung { return (false, 0, true) }
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { hung = true; return (false, read, true) }
            if done() { return (true, read, false) }
            if Date() > guardEnds { hung = true; return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return (false, reads, false)
    }
    private var words: String { (el("reader.visibleText").value as? String) ?? "" }

    private func settle(_ timeout: TimeInterval) -> String {
        let up = Date().addingTimeInterval(timeout)
        var last = "", since = Date()
        while Date() < up {
            let now = words
            if now != last { last = now; since = Date() }
            if !now.isEmpty, Date().timeIntervalSince(since) > 2.5 { return now }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return words
    }

    /// The share of dark pixels in each half of the screen along its long side (a landscape spread's
    /// two pages, whichever way the raw picture is turned).
    static func ink(_ image: UIImage) -> (Double, Double)? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var a = 0, b = 0
        let alongX = w >= h
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: 0, to: w, by: 2) where px[y * w + x] < 110 {
                if (alongX ? x < w / 2 : y < h / 2) { a += 1 } else { b += 1 }
            }
        }
        let half = Double(w * h) / 8
        return (Double(a) / half, Double(b) / half)
    }

    private func launch(_ extra: [String] = [], at spot: String = "0.31") {
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", spot] + extra
        app.launch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book opened")
        _ = settle(60)
    }

    /// Returns the row tapped, which is gone once the jump has closed the list.
    private func tapContentsRow() -> XCUIElement {
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let offered = readsUntil(reads: 50) { el("reader.contents").exists }
        print("MIDTURN contents offered=\(offered.ok) after \(offered.reads) reads\(offered.hung ? " (hang guard)" : "")")
        XCTAssertTrue(offered.ok, "Contents is offered (not in \(offered.reads) reads\(offered.hung ? ", hang guard" : ""))")
        el("reader.contents").tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        let listed = readsUntil(reads: 150) { rows.firstMatch.exists }
        print("MIDTURN contents listed=\(listed.ok) after \(listed.reads) reads\(listed.hung ? " (hang guard)" : "")")
        XCTAssertTrue(listed.ok, "the contents list is up (not in \(listed.reads) reads\(listed.hung ? ", hang guard" : ""))")
        // Entry 31, named: about a dozen rows past his chapter (entry 18 at 0.31), where the old pick, the 31st row
        // built or the last, landed. That pick moved to another row after every swipe, and `isHittable` on a built
        // row off screen failed the test (gatefold#98; `ContentsRow`).
        let pick = app.buttons["contents.entry.31"]
        let tapped = ContentsRow.tap(pick, in: app)
        print("MIDTURN contents row tapped=\(tapped.ok) after \(tapped.drags) drags")
        XCTAssertTrue(tapped.ok, "contents entry 31 came into view (not in \(tapped.drags) drags)")
        return pick
    }

    private func turn() { el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap() }

    private func expectWholeSpread(_ what: String, within asked: TimeInterval = 20) {
        if self.hung { XCTFail("\(what): not judged, since a wait before it hung"); return }
        // Whatever was moving, a spread with words on both pages within the limit. A hosted runner runs
        // two to four times slower than this Mac and a screenshot there can take seconds, so CI sets a
        // floor (`GATEFOLD_SPREAD_FLOOR`); the page left stuck for good, the bug this guards, still fails.
        let floor = TimeInterval(ProcessInfo.processInfo.environment["GATEFOLD_SPREAD_FLOOR"] ?? "") ?? 0
        let limit = max(asked, floor)
        // Judged in screenshots as well as seconds (gatefold#94): the looks keep a 1 s beat from the turn, so a fast
        // runner takes one a second and fails at the limit as before, while a starved runner, whose screenshots take
        // seconds, still gets one look per second of the limit before it fails, unless its screenshots take over 4 s
        // each: four times the limit ends it then.
        let looks = Int(limit.rounded(.up))
        let start = Date()
        let up = start.addingTimeInterval(limit), hung = start.addingTimeInterval(limit * 4)
        var last: (Double, Double)?, shots = 0, hangGuard = false
        while Date() < up || shots < looks {
            if Date() >= hung { hangGuard = true; break }
            shots += 1
            if let i = Self.ink(XCUIScreen.main.screenshot().image) {
                last = i
                if i.0 > 0.01, i.1 > 0.01 { break }
            }
            RunLoop.current.run(until: start.addingTimeInterval(Double(shots)))
        }
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "after-\(what)"; shot.lifetime = .keepAlways; add(shot)
        let ok = (last?.0 ?? 0) > 0.01 && (last?.1 ?? 0) > 0.01
        print("MIDTURN \(what): ink \(last.map { String(format: "%.3f / %.3f", $0.0, $0.1) } ?? "none") \(ok ? "WHOLE" : "STUCK") after \(String(format: "%.1f", Date().timeIntervalSince(start))) s, \(shots) screenshots")
        XCTAssertTrue(ok, "\(what): the spread wasn't whole within \(Int(limit)) s and \(looks) screenshots of the turn\(hangGuard ? " (hang guard)" : "")")
        XCTAssertFalse(settle(30).isEmpty, "\(what): the page's words are readable")
    }

    func testTurningDuringAContentsJump() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        launch()
        let row = tapContentsRow()
        XCUIDevice.shared.orientation = .landscapeLeft
        // A cold Contents jump alone takes up to 8.8 s; on CI's erased iPad, with the turn on top, the
        // page loaded past 20 s (blank paper and a spinner, then the whole spread). Measured, bounded at 45.
        expectWholeSpread("a turn of the iPad during a Contents jump", within: 45)
        // Asked after the turn, so the turn still comes straight after the tap, while the jump is moving.
        XCTAssertFalse(row.exists, "the Contents jump was taken (the list is still up)")
    }

    /// The last resort: a restore that never comes back (held on purpose) still uncovers the spread
    /// within 20 s of the turn, never the old page under a frozen leaf.
    func testARestoreThatNeverSettlesStillShowsTheSpread() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        launch(["-GatefoldStallReflow", "YES"])
        XCUIDevice.shared.orientation = .landscapeLeft
        expectWholeSpread("a turn of the iPad whose restore never settles")
    }

    // MARK: A cold turn on its side, and back (gatefold#302)

    /// One look at a landscape spread: the share of dark pixels on each page, and whether a grey band stands
    /// across the page from top to bottom (a leaf on edge, risen and not laid flat; build 25's frames had one
    /// about 300 px wide over the left page for 6 s and more). Whole is words on both pages and no band.
    struct SpreadLook {
        let ink: (Double, Double)
        let band: Bool
        var whole: Bool { ink.0 > 0.01 && ink.1 > 0.01 && !band }
        var text: String { String(format: "%.3f/%.3f%@", ink.0, ink.1, band ? " band" : "") }
    }

    static func look(_ image: UIImage) -> SpreadLook? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // The spread runs along the picture's long side, whichever way the raw picture is turned.
        let alongX = w >= h
        let long = alongX ? w : h, short = alongX ? h : w
        var a = 0, b = 0, run = 0, longest = 0
        for p in stride(from: 0, to: long, by: 2) {
            var grey = 0, samples = 0
            for q in stride(from: 0, to: short, by: 2) {
                let v = alongX ? px[q * w + p] : px[p * w + q]
                if v < 110 { if p < long / 2 { a += 1 } else { b += 1 } }
                // Paper is white, words near black; a leaf's shade is the grey between, from top to bottom.
                if v >= 120, v < 230 { grey += 1 }
                samples += 1
            }
            if samples > 0, Double(grey) / Double(samples) >= 0.6 { run += 2; longest = max(longest, run) } else { run = 0 }
        }
        let half = Double(w * h) / 8
        return SpreadLook(ink: (Double(a) / half, Double(b) / half), band: longest >= long / 100)
    }

    private func count(_ id: String) -> Int { Int((el(id).value as? String) ?? "") ?? 0 }
    /// The latest reflow's number, and whether it has settled ("3 settled").
    private var reflow: (number: Int, settled: Bool) {
        let v = (el("reader.reflow").value as? String) ?? ""
        return (Int(v.split(separator: " ").first ?? "") ?? 0, v.hasSuffix("settled"))
    }
    /// Settled: a reflow newer than `before` has settled, never the one from before the turn.
    private func settledSince(_ before: Int) -> Bool { let r = reflow; return r.number > before && r.settled }
    private func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
    private func head(_ t: String) -> String { String(t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30)) }

    /// The build 25 review's path: a fresh open in portrait at 0.31, counted, a Contents jump (entry 31), two pages
    /// read. Returns his page's words (compared, never printed).
    private func readTwoPagesAfterAJump(_ extra: [String] = []) -> String {
        launch(extra)
        let pageCount = el("reader.pageCount")
        let counted = readsUntil(reads: 3000) { pageCount.exists && !((pageCount.value as? String) ?? "").isEmpty }
        XCTAssertTrue(counted.ok, "the book was counted before the turn (not in \(counted.reads) reads)")
        _ = settle(30)
        let row = tapContentsRow()
        _ = readsUntil(reads: 300) { !row.exists }
        _ = settle(40)
        for _ in 0..<2 {
            let before = words
            turn()
            _ = readsUntil(reads: 150) { let now = words; return !now.isEmpty && now != before }
            _ = settle(20)
        }
        return words
    }

    /// Since gatefold#537 a turned iPad fades from its whole old page to the spread and lifts no leaf (the leaf is a
    /// folding device's), so here the leaf checks guard that none stands; RotationFrameUITests judges every frame.
    /// Turned on its side, cold: the spread opens whole and stays whole, and the leaf rising from the spine never
    /// stands waiting on it for more than a moment. Build 25 kept the old portrait page up with the right page blank and the risen leaf
    /// standing over it for 6 s and more; its check took a look from before the turn as the whole spread
    /// (`wholeAt=0.0 s`). Judged in frames: the app's display frames with the leaf standing, and looks at the
    /// screen from the first one the reader lays out as a spread.
    func testAColdTurnOnItsSideOpensAWholeSpreadWithNoStandingLeaf() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        _ = readTwoPagesAfterAJump()
        let stoodBefore = count("reader.leafStoodFrames"), reflowBefore = reflow.number
        XCUIDevice.shared.orientation = .landscapeLeft
        let spread = readsUntil(reads: 100) { el("reader.posture").label == "spread" }
        XCTAssertTrue(spread.ok, "the reader laid out a spread (not in \(spread.reads) reads)")
        // The first looks can still be the picture from before the turn, and the unfold itself (the leaf rising,
        // then swinging open) covers part of the spread for a moment: those are not counted against it. A look
        // that isn't whole counts once the leaf has stood waiting, or once the reflow has settled.
        var looks: [SpreadLook] = [], standingLooks = 0, afterSettled = 0, quiet = 0
        for n in 0..<60 {
            // Asked before the picture is taken, so a look counted as after the settle is one.
            let settled = settledSince(reflowBefore)
            let shot = XCUIScreen.main.screenshot()
            guard let look = Self.look(shot.image) else { continue }
            looks.append(look)
            if !look.whole {
                if count("reader.leafStoodFrames") > stoodBefore { standingLooks += 1 }
                if settled { afterSettled += 1 }
                if looks.filter({ !$0.whole }).count <= 6 {
                    let a = XCTAttachment(screenshot: shot); a.name = "turn-look-\(n)-\(look.text)"; add(a)
                }
            }
            // Done once the reflow has settled and the spread has held whole for eight looks running.
            quiet = look.whole && settled ? quiet + 1 : 0
            if quiet >= 8 { break }
        }
        let stood = count("reader.leafStoodFrames") - stoodBefore
        let nonWhole = looks.filter { !$0.whole }
        print("COLDTURN looks=\(looks.count) nonWhole=\(nonWhole.count) blankHalf=\(nonWhole.filter { $0.ink.0 <= 0.01 || $0.ink.1 <= 0.01 }.count) band=\(nonWhole.filter(\.band).count) standingLooks=\(standingLooks) afterSettled=\(afterSettled) leafStoodFrames=\(stood) [\(looks.map(\.text).joined(separator: ", "))]")
        // A leaf that pauses at the top of its rise for a moment is a beat of the unfold; one that stands there
        // waiting on a reloaded chapter is the stuck curl. Hosted runners lay the spread out 2 to 4 times slower
        // than a Mac, so the bar leaves the fix's slowest hosted run room: build 25's main stood 226 display frames
        // and 7 looks on a hosted runner (probe 43288332572), the fix 22 and 34 frames and 1 look (43288337838).
        XCTAssertLessThanOrEqual(stood, 90, "the leaf stood risen over the old page for \(stood) frames, waiting on its spread")
        XCTAssertLessThanOrEqual(standingLooks, 2, "\(standingLooks) looks showed a blank page or a standing leaf while the leaf stood")
        XCTAssertEqual(afterSettled, 0, "\(afterSettled) looks showed a blank page or a leaf after the reflow settled")
        XCTAssertGreaterThanOrEqual(quiet, 8, "the spread didn't settle whole in \(looks.count) looks")
    }

    /// Turned on its side and back upright without a turn of the page, he is on his page: the chapter's page is kept
    /// through both turns (build 25 loaded it again, which opens at the chapter's first page: a title page for
    /// about 1.4 s), and its margins are the ones the page was read in (build 25's open kept a phone's margins in
    /// portrait until the first turn on its side set the iPad's, so back upright his words fell a third of a page
    /// down another page: 16 became 17). Judged in reads: the page's loads, and his first words, by hash.
    /// Each new column count reaches Readium only once the turn's restore has finished (`-GatefoldLateColumns`), so
    /// Readium lays the page out again after the restore every time, as on CI's loaded iPad, where it then kept its
    /// own place a page before or after his (gatefold#482).
    func testTurnedOnItsSideAndBackHeIsOnHisPage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        let his = readTwoPagesAfterAJump(["-GatefoldLateColumns", "YES"])
        XCTAssertFalse(his.isEmpty, "his page's words are readable")
        let freshBefore = count("reader.reflowFreshPages"), beforeTurn = reflow.number
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = readsUntil(reads: 100) { el("reader.posture").label == "spread" }
        _ = readsUntil(reads: 300) { settledSince(beforeTurn) }
        let spread = settle(30), beforeBack = reflow.number
        XCUIDevice.shared.orientation = .portrait
        _ = readsUntil(reads: 100) { el("reader.posture").label == "single" }
        _ = readsUntil(reads: 300) { settledSince(beforeBack) }
        let back = settle(30)
        let fresh = count("reader.reflowFreshPages") - freshBefore
        let at = back.range(of: head(his)).map { back.distance(from: back.startIndex, to: $0.lowerBound) } ?? -1
        print("TURNBACK hisHead=\(hash(head(his))) spreadHasHis=\(spread.contains(head(his))) backHead=\(hash(head(back))) hisStartAt=\(at) freshPages=\(fresh)")
        XCTAssertEqual(fresh, 0, "the chapter's page was loaded again \(fresh) times across the two turns (a reload opens on its first page)")
        XCTAssertTrue(spread.contains(head(his)), "on its side, the spread holds his page's first words")
        // By hash: book text never goes into a log.
        XCTAssertEqual(hash(head(back)), hash(head(his)), "back upright, his page opens on his first words (they start \(at) characters in)")
    }

    /// A forward tap with the iPad turned on its side straight after it, before the turn has landed: the page he
    /// turned to is his page. On its side the spread holds its first words, and back upright that page opens on
    /// them, and they are the place kept. Build 46 restored the page from before the turn (the turn's landing came
    /// after the reflow began, so the reflow put the old words back), or took the words of whatever spread the
    /// unfinished layout showed: back upright he was on the page before the turn, a page behind it, or in the
    /// previous chapter, and the reopen kept it (gatefold#534). Judged by hash; no book text is printed.
    func testATurnOfThePageThenOnItsSideAtOnceKeepsThePageHeTurnedTo() throws {
        try turnThenOnItsSideAtOnce()
    }

    /// The same, with the page he turned to answering late: #706's run 46244752711, on a cold simulator, read it 2.3 s
    /// after the tap, with the iPad already turning ("the page it reaches read before it moves: none"), so the restore
    /// put back the page he turned from and the place kept had no words. Its words are known before the tap, read as
    /// the page sat still.
    func testATurnOfThePageThenOnItsSideAtOnceKeepsThePageHeTurnedToWhenItsPageAnswersLate() throws {
        try turnThenOnItsSideAtOnce(["-GatefoldHoldTurnedToRead", "2"])
    }

    private func turnThenOnItsSideAtOnce(_ more: [String] = []) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        // Every tap's leaf holds 2 s on the page beneath before it lands (its words already read), so the turn of the
        // iPad sent straight after the tap always begins while the turn is under way, the order build 46's review hit
        // at 0.12, 0.31 and 0.47. On a slow runner the rotation can still begin before the page beneath answers
        // (main's run for #565: 170 ms after the turn moved); the words read before the turn moved are put back then
        // (TurnUnderReflowTests).
        launch(["-GatefoldHoldTapTurnLanding", "2"] + more)
        let page = settle(30)
        let savedProbe = el("reader.savedWords")
        var saved: String { (savedProbe.value as? String) ?? "" }
        // The page a turn reaches from here, read with no rotation, and its first whole words (the place kept for it,
        // past the tail of a word broken across the page turn), then back to his page.
        let savedBefore = saved
        turn()
        _ = readsUntil(reads: 150) { let now = words; return !now.isEmpty && now != page }
        let next = settle(20)
        _ = readsUntil(reads: 150) { saved != savedBefore }
        let nextWords = String(saved.prefix(24))
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        _ = readsUntil(reads: 150) { words == page }
        _ = settle(20)
        XCTAssertFalse(nextWords.isEmpty, "the turned page's words were kept")
        XCTAssertNotEqual(hash(head(next)), hash(head(page)), "a turn moved on a page")
        XCTAssertEqual(hash(head(words)), hash(head(page)), "back on his page before the test's turn")
        let beforeTurn = reflow.number
        turn()
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = readsUntil(reads: 100) { el("reader.posture").label == "spread" }
        _ = readsUntil(reads: 300) { settledSince(beforeTurn) }
        let spread = settle(30)
        let beforeBack = reflow.number
        XCUIDevice.shared.orientation = .portrait
        _ = readsUntil(reads: 100) { el("reader.posture").label == "single" }
        _ = readsUntil(reads: 300) { settledSince(beforeBack) }
        let back = settle(30)
        func at(_ text: String) -> Int { text.range(of: nextWords).map { text.distance(from: text.startIndex, to: $0.lowerBound) } ?? -1 }
        _ = readsUntil(reads: 100) { String(saved.prefix(24)) == nextWords }
        let check = el("reader.anchorCheck").label
        print("TAPTURN pageHead=\(hash(head(page))) nextHead=\(hash(head(next))) nextWords=\(hash(nextWords)) spreadAt=\(at(spread)) backHead=\(hash(head(back))) backAt=\(at(back)) saved=\(hash(String(saved.prefix(24)))) check=[\(check)]")
        XCTAssertGreaterThanOrEqual(at(spread), 0, "on its side, the spread holds the first words of the page he turned to")
        XCTAssertEqual(hash(head(back)), hash(head(next)), "back upright, he is on the page he turned to")
        XCTAssertEqual(hash(String(saved.prefix(24))), hash(nextWords), "the place kept is the first words of the page he turned to")
        XCTAssertTrue(check.hasPrefix("anchor-visible"), "the reader's own check: \(check)")
    }

    /// The chapter file Readium last reported (`reader.shownPlace` is `file@progression`): no words.
    private var shownFile: String { String(((el("reader.shownPlace").value as? String) ?? "").split(separator: "@").first ?? "") }

    /// A forward tap on the last spread of a chapter, with the iPad turned upright straight after it, before the
    /// turn has landed: he is on the next chapter's first page, the one he turned to, upright and on his side again,
    /// and that is the place kept. Build 47's review (0.47, `rot-2-T4`) left him on the spread he tapped from: the
    /// turn's page was still loading, so no words were read for it, and the restore gave way to a landing that Readium,
    /// laying the chapter out again for the new columns, reported as the old chapter. Judged by hash and file name.
    func testATurnIntoTheNextChapterThenUprightAtOnceKeepsTheChapterHeTurnedTo() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        // Every tap's leaf holds 2 s on the page beneath before it lands, so the turn of the iPad sent straight after
        // the tap always begins while the turn is under way (as testATurnOfThePageThenOnItsSideAtOnce...).
        // 0.477 is a few pages before chapter VIII's file ends (it ends at 0.4799 of the book).
        launch(["-GatefoldHoldTapTurnLanding", "2"], at: "0.477")
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = readsUntil(reads: 100) { el("reader.posture").label == "spread" }
        _ = settle(30)
        // Forward a spread at a time until the next turn crosses into the next file, then back to its last spread.
        var next = "", nextFile = "", page = "", pageFile = ""
        for _ in 0..<8 {
            page = settle(20); pageFile = shownFile
            turn()
            _ = readsUntil(reads: 150) { let now = words; return !now.isEmpty && now != page }
            next = settle(20); nextFile = shownFile
            if nextFile != pageFile { break }
        }
        XCTAssertNotEqual(nextFile, pageFile, "a turn crossed into the next file")
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        _ = readsUntil(reads: 150) { words == page }
        _ = settle(20)
        XCTAssertEqual(hash(head(words)), hash(head(page)), "back on the chapter's last spread before the test's turn")
        let beforeTurn = reflow.number
        turn()
        XCUIDevice.shared.orientation = .portrait
        _ = readsUntil(reads: 100) { el("reader.posture").label == "single" }
        _ = readsUntil(reads: 300) { settledSince(beforeTurn) }
        let upright = settle(30), uprightFile = shownFile
        // The place is saved a moment after the page settles, so read it until it is the chapter he turned to.
        var savedFile = ""
        func readSavedFile() { savedFile = String(((el("reader.savedPlace").value as? String) ?? "").split(separator: "@").first ?? "") }
        _ = readsUntil(reads: 100) { readSavedFile(); return savedFile == nextFile }
        let beforeBack = reflow.number
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = readsUntil(reads: 100) { el("reader.posture").label == "spread" }
        _ = readsUntil(reads: 300) { settledSince(beforeBack) }
        let back = settle(30)
        print("CHAPTERTURN pageHead=\(hash(head(page))) nextHead=\(hash(head(next))) uprightHead=\(hash(head(upright))) uprightHasNext=\(upright.contains(head(next))) uprightFile=\(uprightFile == nextFile ? "next" : uprightFile == pageFile ? "tapped-from" : "other") saved=\(savedFile == nextFile ? "next" : savedFile == pageFile ? "tapped-from" : savedFile) backHead=\(hash(head(back)))")
        XCTAssertTrue(upright.contains(head(next)), "upright, the page holds the first words of the chapter he turned to")
        XCTAssertEqual(uprightFile, nextFile, "upright, he is in the chapter he turned to")
        XCTAssertEqual(savedFile, nextFile, "the place kept is in the chapter he turned to")
        XCTAssertEqual(hash(head(back)), hash(head(next)), "on its side again, the spread he turned to")
    }

    /// A turn back from a chapter's first spread lands on the last spread of the chapter before, even when that
    /// chapter lays out late. Main's run 46211919223 (and #586's): on a starved iPad, Readium went to the end of the
    /// chapter it was loading before its columns were laid out, so the end was its first page, and he landed there.
    /// Here every chapter loads late once his first turn has landed (`-GatefoldLateLayout`). Judged by hash and file
    /// name; no book text is printed.
    func testATurnBackIntoAChapterThatLaysOutLateLandsOnItsLastSpread() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread across chapters is an iPad path")
        try turnBackIntoALateChapter(["-GatefoldLateLayout", "2"])
    }

    /// As above, but the chapter's paragraphs come late rather than its whole page: it lays out the first half of its
    /// paragraphs as it loads and the rest 2 s later (`-GatefoldLateParagraphs`). Its end as it loads is a page with
    /// words halfway in, so the scroll Readium sends there moves the page; the fork's end hold heard that scroll arrive a moment
    /// later and took it for someone else's move, and stopped (every hold in probe run 46282960241 stopped 100 to
    /// 333 ms after it started), so a chapter that then grew left him a page short of its end (gatefold#586).
    func testATurnBackIntoAChapterWhoseParagraphsComeLateLandsOnItsLastSpread() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread across chapters is an iPad path")
        try turnBackIntoALateChapter(["-GatefoldLateParagraphs", "2"])
    }

    /// Opens a few pages before chapter VIII's file ends with `arguments`, turns forward a spread at a time into the
    /// next file, then back once: he is on the chapter before's last spread. Judged by hash and file name.
    private func turnBackIntoALateChapter(_ arguments: [String]) throws {
        // 0.477 is a few pages before chapter VIII's file ends (it ends at 0.4799 of the book).
        launch(arguments, at: "0.477")
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = readsUntil(reads: 100) { el("reader.posture").label == "spread" }
        _ = settle(30)
        // Forward a spread at a time until the next turn crosses into the next file.
        var next = "", nextFile = "", page = "", pageFile = ""
        for _ in 0..<8 {
            page = settle(20); pageFile = shownFile
            turn()
            _ = readsUntil(reads: 150) { let now = words; return !now.isEmpty && now != page }
            next = settle(20); nextFile = shownFile
            if nextFile != pageFile { break }
        }
        XCTAssertNotEqual(nextFile, pageFile, "a turn crossed into the next file")
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        _ = readsUntil(reads: 300) { words == page }
        let back = settle(20), backFile = shownFile
        print("BACKLATE pageHead=\(hash(head(page))) nextHead=\(hash(head(next))) backHead=\(hash(head(back))) backFile=\(backFile == pageFile ? "tapped-into" : backFile == nextFile ? "tapped-from" : "other") shown=[\((el("reader.shownPlace").value as? String).map { String($0.split(separator: "/").last ?? "") } ?? "")]")
        XCTAssertEqual(backFile, pageFile, "back in the chapter before")
        XCTAssertEqual(hash(head(back)), hash(head(page)), "on that chapter's last spread, where he turned from")
    }

    func testTurningDuringAPageTurn() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        launch()
        let row = tapContentsRow()
        turn()
        turn()
        XCUIDevice.shared.orientation = .landscapeLeft
        // The restore under the turns can need the 12 s watchdog, and a hosted runner runs about twice
        // as slow as this Mac (19 s here, 21 s there): bounded at 30 s, timing printed.
        expectWholeSpread("a turn of the iPad during page turns after a jump", within: 30)
        XCTAssertFalse(row.exists, "the Contents jump was taken (the list is still up)")
    }
}

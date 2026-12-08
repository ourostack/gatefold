import XCTest

/// His jump made while Readium is still busy (another jump's chapter loading, or a turn under way) is refused by Readium.
/// Before, the refused jump did nothing: the veil came down and lifted on the page he was on. Now it is held and sent
/// again once Readium is idle, and lands. Chapters are served late once the page shows (`-GatefoldSlowChapterSeconds`),
/// so a jump into a chapter that is still loading keeps Readium busy, as on a slow device. Readium is busy for a jump
/// only while its go is out: a go into another chapter returns once the page has faded to it (0.3 s), before the chapter
/// loads, but a go to a place in the chapter on screen waits for that chapter's load (`PaginationView.scrollToView`).
/// So three jumps go into one chapter (0.25, 0.28 and 0.27 of the book are all in its chapter XVIII): the first
/// brings the chapter, the second waits in Readium for its load, and the third, made meanwhile, is refused. A jump into
/// another chapter made while one loads goes by a fresh page Readium can't refuse (`goesByReload`), so it would prove
/// nothing here. The chapter is late by less than the jump's 5 s limit. One arm drags the scrubber itself, twice;
/// the others have the app make the moves itself (`-GatefoldProbeJumps`), at set times a finger can't keep to.
@MainActor
final class RefusedJumpUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() { app?.terminate() }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// An element's value, or "" while it isn't there (`valueText`).
    private func value(_ id: String) -> String { el(id).valueText() }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 0..<reads {
            if AppGone.ended(app, "readsUntil") { return false }
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    /// His finger on the scrubber, twice, quickly, into one slow chapter: the second is made while the first's chapter
    /// loads, and the page lands on the second. Through the real chrome and hit-testing, not the probe; the probe arms
    /// prove the refusal itself.
    /// The chapter (h-4) is 0.229 to 0.300 of the book, so the two land at about 0.08 and 0.51 of it.
    func testTwoQuickScrubsIntoASlowChapterLandOnTheSecond() {
        let what = "two quick scrubs"
        launch(["-GatefoldSlowChapterSeconds", "4"])
        let scrub = scrubberUp(what)
        scrub(0.085, 0.235)
        scrub(0.205, 0.265)
        let jumps = hisJumps(what, ends: 2)
        print("REFUSEDJUMP \(what): targets \(jumps.targets.joined(separator: " ")), ends \(jumps.ends.joined(separator: " "))")
        XCTAssertEqual(jumps.targets.count, 2, "\(what): each drag is a jump of his (\(jumps.targets))")
        XCTAssertEqual(Set(jumps.targets.map { Self.place($0).file }).count, 1,
                       "\(what): the drags went into more than one chapter, so the second went by a fresh page (\(jumps.targets))")
        landed(what, onLastOf: jumps.targets)
    }

    /// A third quick scrub into the slow chapter, made while the first two jumps are out, is a jump of its own, and the
    /// newest jump wins. Its drags were once 0.03 of the scrubber, 11.8 pt on the iPad, short of the 12 pt the scrubber
    /// takes, and the ones that fell short read as a lost jump (gatefold#994).
    func testAThirdQuickScrubIsAJump() {
        let what = "a third quick scrub"
        launch(["-GatefoldSlowChapterSeconds", "4"])
        let scrub = scrubberUp(what)
        scrub(0.085, 0.235)
        scrub(0.205, 0.265)
        let seen = value("reader.seen")
        scrub(0.235, 0.295)
        let targets = { () -> [String] in
            let fields = self.value("reader.hisJumps").components(separatedBy: "; ")
            return fields.first { $0.hasPrefix("targets ") }.map { $0.dropFirst("targets ".count).split(separator: " ").map(String.init) } ?? []
        }
        // Each drag's jump is noted as it finds its place, well within 15 s even under a veil.
        let all = readsUntil(reads: 75) { targets().count >= 3 }
        print("REFUSEDJUMP \(what): reader.seen read \(seen) before the third drag; targets \(targets().joined(separator: " "))")
        XCTAssertTrue(all, "\(what): the third drag made no jump; reader.hisJumps reads \(value("reader.hisJumps"))")
        if all { landed(what, onLastOf: targets()) }
    }

    /// The scrubber, up by a tap on the page, as a quick drag along it from one fraction of its width to another.
    /// The scrubber takes only a drag of 12 pt or more (`ScrubberIntent.minimumDrag`), so a touch resting on the bar
    /// never jumps. On the iPad the scrubber is about 392 pt wide, so 0.03 of it is 11.8 pt; after XCUITest
    /// rounds the ends to pixels, such a drag fell either side of 12 pt, and the ones that fell short read as a lost
    /// jump (gatefold#994). Each drag here is 16 pt or more, or the test fails before it is made.
    private func scrubberUp(_ what: String) -> (Double, Double) -> Void {
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let scrubber = el("reader.scrubber")
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10), "\(what): the scrubber is up")
        return { from, to in
            let points = abs(to - from) * scrubber.frame.width
            XCTAssertGreaterThanOrEqual(points, 16, "\(what): a drag of \(from) to \(to) is \(points) pt, short of what the scrubber takes")
            let at = { (x: Double) in scrubber.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)) }
            at(from).press(forDuration: 0.05, thenDragTo: at(to))
        }
    }

    /// Three quick scrubs into one slow chapter: the third is made while the second waits for the chapter to load.
    func testTwoQuickJumpsIntoSlowChaptersLandOnTheSecond() {
        probe("quick jumps", ["-GatefoldProbeJumps", "0.25@0,0.28@1.0,0.27@1.6", "-GatefoldSlowChapterSeconds", "2"])
    }

    /// A scrub made while a turn of his slides the page on.
    func testAJumpMadeMidTurnLandsAfterTheTurn() {
        probe("a jump mid-turn", ["-GatefoldPageTurn", "slide", "-GatefoldProbeJumps", "turn@0,0.7@0.1", "-GatefoldSlowChapterSeconds", "3"])
    }

    /// A turn of his made while his third scrub is held behind the chapter's load: the turn is newest, so it replaces
    /// the held scrub, and turns once the second has landed. Before, Readium refused the turn and nothing moved.
    func testATurnMadeWhileAJumpIsHeldReplacesIt() {
        let what = "a turn while a jump is held"
        launch(["-GatefoldProbeJumps", "0.25@0,0.28@1.0,0.27@1.6,turn@2.2", "-GatefoldSlowChapterSeconds", "2"])
        let probe = probeDone(what)
        let jumps = hisJumps(what, ends: 4)
        let shown = landed(what, on: nil)
        print("REFUSEDJUMP \(what): \(probe); targets \(jumps.targets.joined(separator: " ")), shown \(shown)")
        XCTAssertTrue(jumps.ends.contains("turn:resent"), "\(what): the turn didn't wait for Readium and go (\(jumps.ends))")
        XCTAssertTrue(jumps.ends.contains("scrubber:replaced"), "\(what): the held scrub wasn't replaced by the turn (\(jumps.ends))")
        near(what, shown, jumps.targets, 1, "the page isn't a page on from the second scrub's")
    }

    /// His swipe made while his third scrub is held behind the chapter's load: its turn waits for Readium, as a
    /// tap's does, and replaces the held scrub. The app records every display frame from his finger down until the turn
    /// has finished (`reader.deferredSwipe`): no leaf lifts while it waits (so none freezes mid-page), and once it goes
    /// the leaf runs to the far side, never back (so none snaps back as though the swipe failed). The chapter is 4 s
    /// slow so the scrub is still held when XCTest's swipe lands: with 2 s, the hold ended 1.5 s after the third scrub,
    /// and the swipe touched down 2.4 s after it (main run 47887912628; 1.0 s in run 47844143883).
    func testADeferredSwipeShowsNoFrozenLeafAndTurnsWhole() {
        let what = "a deferred swipe"
        launch(["-GatefoldPageTurn", "curl", "-GatefoldProbeJumps", "0.25@0,0.28@1.0,0.27@1.6", "-GatefoldSlowChapterSeconds", "4"])
        XCTAssertTrue(readsUntil(reads: 100) { value("reader.hisJumps").hasPrefix("targets ") && value("reader.hisJumps").split(separator: ";")[0].split(separator: " ").count == 4 },
                      "\(what): the probe's three scrubs weren't made; reader.hisJumps reads \(value("reader.hisJumps"))")
        shoot("\(what): before the swipe, the third scrub held")
        el("reader.page").swipeLeft()
        shoot("\(what): just after the swipe, its turn waiting")
        XCTAssertTrue(readsUntil(reads: 300) { !value("reader.deferredSwipe").isEmpty },
                      "\(what): the swipe was never deferred, or its frames never ended")
        let frames = value("reader.deferredSwipe")
        print("REFUSEDJUMP \(what): \(frames)")
        let jumps = hisJumps(what, ends: 4)
        print("REFUSEDJUMP \(what): targets \(jumps.targets.joined(separator: " ")), ends \(jumps.ends.joined(separator: " "))")
        XCTAssertTrue(frames.hasPrefix("whole"), "\(what): \(frames)")
        XCTAssertTrue(jumps.ends.contains("turn:resent"), "\(what): the swipe's turn didn't wait for Readium and go (\(jumps.ends))")
        XCTAssertTrue(jumps.ends.contains("scrubber:replaced"), "\(what): the held scrub wasn't replaced by the swipe (\(jumps.ends))")
        let shown = landed(what, on: nil)
        near(what, shown, jumps.targets, 1, "the page isn't a page on from the second scrub's")
    }

    /// A swipe made after a jump has arrived and before its veil lifts turns the page once the veil lifts (gatefold#1159).
    /// In main run 47887912628 that stretch was 0.7 s, and a swipe in it never began: nothing turned and nothing said why.
    /// Here the veil stays up 3 s after the arrival (`-GatefoldVeilHoldAfterArrival`), so the swipe lands in it on any
    /// runner, and its limit is long enough not to let it go first.
    func testASwipeAfterTheJumpArrivesTurnsOnceItsVeilLifts() {
        let what = "a swipe under an arrived jump's veil"
        launch(["-GatefoldPageTurn", "curl", "-GatefoldProbeJumps", "0.28@0", "-GatefoldVeilHoldAfterArrival", "3",
                "-GatefoldVeilLimitSeconds", "20"])
        XCTAssertTrue(readsUntil(reads: 300) { value("reader.veilArrived") == "1" },
                      "\(what): the jump never arrived under its veil; reader.veilArrived reads \(value("reader.veilArrived"))")
        let turnsBefore = turns()
        el("reader.page").swipeLeft()
        shoot("\(what): just after the swipe, the veil still up")
        _ = probeDone(what)
        let target = hisJumps(what, ends: 1).targets.last.map(Self.place)
        XCTAssertTrue(readsUntil(reads: 150) { turns() > turnsBefore },
                      "\(what): the swipe never turned the page; reader.turnWait reads \(value("reader.turnWait"))")
        let shown = Self.place(landed(what, on: nil))
        print("REFUSEDJUMP \(what): turns \(turnsBefore) to \(turns()), target \(target.map { "\($0.file)@\($0.progression)" } ?? "none"), shown \(shown.file)@\(shown.progression)")
        XCTAssertEqual(turns() - turnsBefore, 1, "\(what): the swipe turned \(turns() - turnsBefore) pages")
        if let target {
            XCTAssertEqual(shown.file, target.file, "\(what): the page left the jump's chapter")
            XCTAssertGreaterThan(shown.progression, target.progression, "\(what): the page isn't a page on from the jump's")
        }
    }

    /// The turns that have pictured their page beneath (`reader.turnWait`'s first field).
    private func turns() -> Int { Int(value("reader.turnWait").split(separator: " ").first ?? "") ?? 0 }

    /// A jump still refused when its limit runs out (1 s here, the chapter 2 s late): the pill says so, as
    /// Back's does, never a silent flash, and one tap on it sends the jump again, and it lands. The pill comes up over a
    /// page of words, with no veil and no loading sign: here the earlier jump's, once its late chapter has come. Up over
    /// that jump's bare page and spinner, it said it gave up while the spinner said it was still trying (after7, run
    /// 47337595533).
    /// The third scrub finds Readium busy until its limit (`-GatefoldReadiumBusyForJump`), so it gives up on every runner.
    /// Left to Readium, it gave up only when Readium was still loading as it came: on main's App run 47455350788 Readium
    /// took all three, and the pill rightly said "Back to where you were".
    func testAJumpStillRefusedAtItsLimitSaysSoAndTheTapLands() {
        let what = "a jump that gave up"
        launch(["-GatefoldProbeJumps", "0.25@0,0.28@1.0,0.27@1.6", "-GatefoldSlowChapterSeconds", "2", "-GatefoldVeilLimitSeconds", "1",
                "-GatefoldReadiumBusyForJump", "3"])
        let pill = el("reader.back")
        var seenUnderIt = ""
        XCTAssertTrue(readsUntil(reads: 300) {
            guard pill.exists, pill.label == Self.tryAgain else { return false }
            seenUnderIt = value("reader.seen")
            return true
        }, "\(what): the pill never said the jump didn't go; it reads \(pill.exists ? pill.label : "nothing")")
        shoot("\(what): the pill")
        print("REFUSEDJUMP \(what): under the pill, reader.seen read \(seenUnderIt)")
        XCTAssertEqual(seenUnderIt, "words", "\(what): the pill came up over no page of words (sign, veil, spinner or bare)")
        pill.tap()
        _ = probeDone(what)
        let jumps = hisJumps(what, ends: 4, oneGaveUp: true)
        XCTAssertEqual(jumps.targets.count, 4, "\(what): the pill's tap didn't send the jump again (\(jumps.targets))")
        landed(what, onLastOf: jumps.targets)
    }

    /// A jump's veil held past a second puts up the loading sign, and the sign sits on paper, never on the old page's
    /// words: there it read as a stray glyph in the text, not a page loading (gatefold#997, after7's run 47337595533,
    /// the sign on the word "habit").
    func testTheSignOverAHeldVeilSitsOnPaper() {
        let what = "the sign over a held veil"
        launch(["-GatefoldProbeJumps", "0.28@0", "-GatefoldSlowChapterSeconds", "4"])
        var under = ""
        XCTAssertTrue(readsUntil(reads: 200) {
            guard value("reader.seen") == "sign" else { return false }
            under = value("reader.underTheSign")
            return under != "none"
        }, "\(what): the sign never came up over the veil; reader.seen reads \(value("reader.seen"))")
        shoot("\(what): the sign up")
        print("REFUSEDJUMP \(what): under the sign, the veil shows \(under)")
        XCTAssertEqual(under, "paper", "\(what): the sign sits on the old page's words")
        _ = probeDone(what)
        landed(what, onLastOf: hisJumps(what, ends: 1).targets)
    }

    /// One jump into a slow chapter, with nothing else under way: Readium takes it at once. Its time is printed, to
    /// compare with the same jump before the change.
    func testAJumpReadiumTakesAtOnceLands() {
        probe("one jump", ["-GatefoldProbeJumps", "0.28@0", "-GatefoldSlowChapterSeconds", "2"])
    }

    private static let tryAgain = "Couldn't get there. Try again"

    private func launch(_ arm: [String]) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldCounters", "0",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.085", "-GatefoldForcePosture", "single",
        ] + arm
        app.launch()
        XCTAssertTrue(readsUntil(reads: 600) { value("reader.pageReady") == "1" }, "the page came up")
    }

    /// The probe's moves are all back: "done; target <href>; ends <path>:<end> ...".
    private func probeDone(_ what: String) -> String {
        let began = Date()
        XCTAssertTrue(readsUntil(reads: 600) { value("reader.jumpProbe").hasPrefix("done") },
                      "\(what): the probe's jumps came back; reader.jumpProbe reads \(value("reader.jumpProbe"))")
        let probe = value("reader.jumpProbe")
        print("REFUSEDJUMP \(what): \(probe), back \(String(format: "%.1f", Date().timeIntervalSince(began))) s after the page came up")
        return probe
    }

    /// His jumps' places as he made them, and how each of his moves ended at the host, once `count` have ended. None
    /// was refused, and none gave up but one when `oneGaveUp`.
    private func hisJumps(_ what: String, ends count: Int, oneGaveUp: Bool = false) -> (targets: [String], ends: [String]) {
        let read = { () -> (targets: [String], ends: [String]) in
            let fields = self.value("reader.hisJumps").components(separatedBy: "; ")
            let list = { (name: String) in
                fields.first { $0.hasPrefix(name + " ") }.map { $0.dropFirst(name.count + 1).split(separator: " ").map(String.init) } ?? []
            }
            return (list("targets"), list("ends"))
        }
        XCTAssertTrue(readsUntil(reads: 600) { read().ends.count >= count },
                      "\(what): \(count) moves of his didn't all end; reader.hisJumps reads \(value("reader.hisJumps"))")
        let jumps = read()
        let never = jumps.ends.filter { $0.hasSuffix(":gave_up") || $0.hasSuffix(":refused") }
        XCTAssertEqual(never, oneGaveUp ? ["scrubber:gave_up"] : [], "\(what): how his moves ended (\(jumps.ends.joined(separator: " ")))")
        return jumps
    }

    /// "<file>@<progression in the file>", as `reader.shownPlace` and the probe's targets read.
    private static func place(_ s: String) -> (file: String, progression: Double) {
        let parts = s.split(separator: "@")
        return (parts.first.map(String.init) ?? s, parts.count > 1 ? Double(parts[1]) ?? -1 : -1)
    }

    /// Landed on the last target's page: its chapter, and nearer the last target than any target before it (a page of
    /// that chapter is 0.024 of it; the arms' two jumps are 0.42 apart).
    private func landed(_ what: String, onLastOf targets: [String]) {
        guard let last = targets.last.map(Self.place) else { return XCTFail("\(what): no target") }
        let shown = Self.place(landed(what, on: last.file))
        let off = abs(shown.progression - last.progression)
        // A target at the last one's own place (the pill's Try again sends the jump that gave up once more) is no
        // earlier jump to be nearer.
        for earlier in targets.dropLast().map(Self.place)
        where earlier.file == last.file && abs(earlier.progression - last.progression) > 0.001 {
            XCTAssertLessThan(off, abs(shown.progression - earlier.progression),
                              "\(what): the page shows \(shown), nearer an earlier jump's \(earlier) than the last's \(last)")
        }
        XCTAssertLessThan(off, 0.1, "\(what): the page shows \(shown), not near the last jump's \(last)")
    }

    /// A page or two on from target `index`, in its chapter, nearer it than any other target (so the held scrub, the
    /// last, never landed after his turn).
    private func near(_ what: String, _ shown: String, _ targets: [String], _ index: Int, _ message: String) {
        let at = Self.place(shown)
        guard targets.indices.contains(index) else { return XCTFail("\(what): no target \(index) in \(targets)") }
        let want = Self.place(targets[index])
        XCTAssertEqual(at.file, want.file, "\(what): \(message): \(shown), it was \(want)")
        for (i, other) in targets.map(Self.place).enumerated() where i != index && other.file == want.file {
            XCTAssertLessThan(abs(at.progression - want.progression), abs(at.progression - other.progression),
                              "\(what): \(message): \(shown) is nearer \(other) than \(want) (targets \(targets))")
        }
        XCTAssertLessThan(abs(at.progression - want.progression), 0.1, "\(what): \(message): \(shown), it was \(want)")
    }

    /// The page once its words hold still, pictured; on `file` when given. Its shown place, "<file>@<progression>".
    @discardableResult
    private func landed(_ what: String, on file: String?) -> String {
        _ = ReaderReads.settle(app, "\(what): the page") { print("REFUSEDJUMP \($0)") }
        shoot("\(what): the page it landed on")
        let shown = value("reader.shownPlace")
        if let file { XCTAssertTrue(shown.hasPrefix(file + "@"), "\(what): the page shows \(shown), not the last jump's \(file)") }
        let pill = el("reader.back")
        XCTAssertFalse(pill.exists && pill.label == Self.tryAgain, "\(what): the pill says a jump didn't go")
        return shown
    }

    private func shoot(_ name: String) {
        let picture = app.screenshot()
        let shot = XCTAttachment(screenshot: picture)
        shot.name = "refused-jump \(name)"
        shot.lifetime = .keepAlways
        add(shot)
        // Kept with the shard's logs too, for the pull request's pictures: a passing shard uploads no result bundle.
        if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
            let file = "refused-jump-" + name.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined() + ".png"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? picture.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(file))
        }
    }

    private func probe(_ what: String, _ arm: [String]) {
        launch(arm)
        _ = probeDone(what)
        let jumps = hisJumps(what, ends: 1)
        print("REFUSEDJUMP \(what): targets \(jumps.targets.joined(separator: " ")), ends \(jumps.ends.joined(separator: " "))")
        landed(what, onLastOf: jumps.targets)
    }
}

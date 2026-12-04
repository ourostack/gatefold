import XCTest

/// His jump made while Readium is still busy (another jump's chapter loading, or a turn under way) is refused by Readium.
/// Before, the refused jump did nothing: the veil came down and lifted on the page he was on. Now it is held and sent
/// again once Readium is idle, and lands. Chapters are served late once the page shows (`-GatefoldSlowChapterSeconds`),
/// so a jump into another chapter keeps Readium busy, as on a slow device. One arm drags the scrubber itself, twice;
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
    private func value(_ id: String) -> String { (el(id).value as? String) ?? "" }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 0..<reads {
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    /// His finger on the scrubber, twice, quickly, each drag into a slow chapter: the second is made while the first's
    /// chapter loads. Through the real chrome and hit-testing, not the probe.
    func testTwoQuickScrubsIntoSlowChaptersLandOnTheSecond() {
        let what = "two quick scrubs"
        launch(["-GatefoldSlowChapterSeconds", "10"])
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let scrubber = el("reader.scrubber")
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10), "\(what): the scrubber is up")
        let at = { (x: Double) in scrubber.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)) }
        at(0.1).press(forDuration: 0.05, thenDragTo: at(0.3))
        at(0.35).press(forDuration: 0.05, thenDragTo: at(0.7))
        let jumps = hisJumps(what, ends: 2)
        // Each drag lands where he lifts: the second's file is the last target.
        let shown = landed(what, on: jumps.targets.last ?? "?")
        print("REFUSEDJUMP \(what): targets \(jumps.targets.joined(separator: " ")), ends \(jumps.ends.joined(separator: " ")), shown \(shown)")
        XCTAssertTrue(jumps.ends.contains { $0.hasSuffix(":resent") || $0.hasSuffix(":replaced") },
                      "\(what): the second scrub was never refused while the first loaded, so this run proves nothing (\(jumps.ends))")
    }

    /// Two quick scrubs, each into a slow chapter: the second is made while the first's chapter loads.
    func testTwoQuickJumpsIntoSlowChaptersLandOnTheSecond() {
        probe("two quick jumps", ["-GatefoldProbeJumps", "0.3@0,0.7@0.15", "-GatefoldSlowChapterSeconds", "3"])
    }

    /// A scrub made while a turn of his slides the page on.
    func testAJumpMadeMidTurnLandsAfterTheTurn() {
        probe("a jump mid-turn", ["-GatefoldPageTurn", "slide", "-GatefoldProbeJumps", "turn@0,0.7@0.1", "-GatefoldSlowChapterSeconds", "3"])
    }

    /// A turn of his made while his second scrub is held behind the first's slow chapter: the turn is newest, so it
    /// replaces the held scrub, and turns once the first has landed. Before, Readium refused the turn and nothing moved.
    func testATurnMadeWhileAJumpIsHeldReplacesIt() {
        let what = "a turn while a jump is held"
        launch(["-GatefoldProbeJumps", "0.3@0,0.7@0.15,turn@0.5", "-GatefoldSlowChapterSeconds", "4"])
        let probe = probeDone(what)
        let jumps = hisJumps(what, ends: 3)
        let shown = landed(what, on: nil)
        let file = shown.split(separator: "@").first.map(String.init) ?? shown
        print("REFUSEDJUMP \(what): \(probe); targets \(jumps.targets.joined(separator: " ")), shown \(shown)")
        XCTAssertTrue(jumps.ends.contains("turn:resent"), "\(what): the turn didn't wait for Readium and go (\(jumps.ends))")
        XCTAssertTrue(jumps.ends.contains("scrubber:replaced"), "\(what): the held scrub wasn't replaced by the turn (\(jumps.ends))")
        XCTAssertNotEqual(file, jumps.targets.last, "\(what): the held scrub landed after his turn")
        XCTAssertEqual(file, jumps.targets.first, "\(what): the page isn't in the first scrub's chapter, a page on")
    }

    /// His swipe made while his second scrub is held behind the first's slow chapter: its turn waits for Readium, as a
    /// tap's does, and replaces the held scrub. The app records every display frame from his finger down until the turn
    /// has finished (`reader.deferredSwipe`): no leaf lifts while it waits (so none freezes mid-page), and once it goes
    /// the leaf runs to the far side, never back (so none snaps back as though the swipe failed).
    func testADeferredSwipeShowsNoFrozenLeafAndTurnsWhole() {
        let what = "a deferred swipe"
        launch(["-GatefoldPageTurn", "curl", "-GatefoldProbeJumps", "0.3@0,0.7@0.15", "-GatefoldSlowChapterSeconds", "10"])
        XCTAssertTrue(readsUntil(reads: 100) { value("reader.hisJumps").hasPrefix("targets ") && value("reader.hisJumps").split(separator: ";")[0].split(separator: " ").count == 3 },
                      "\(what): the probe's two scrubs weren't made; reader.hisJumps reads \(value("reader.hisJumps"))")
        shoot("\(what): before the swipe, the second scrub held")
        el("reader.page").swipeLeft()
        shoot("\(what): just after the swipe, its turn waiting")
        XCTAssertTrue(readsUntil(reads: 300) { !value("reader.deferredSwipe").isEmpty },
                      "\(what): the swipe was never deferred, or its frames never ended")
        let frames = value("reader.deferredSwipe")
        print("REFUSEDJUMP \(what): \(frames)")
        let jumps = hisJumps(what, ends: 3)
        print("REFUSEDJUMP \(what): targets \(jumps.targets.joined(separator: " ")), ends \(jumps.ends.joined(separator: " "))")
        XCTAssertTrue(frames.hasPrefix("whole"), "\(what): \(frames)")
        XCTAssertTrue(jumps.ends.contains("turn:resent"), "\(what): the swipe's turn didn't wait for Readium and go (\(jumps.ends))")
        XCTAssertTrue(jumps.ends.contains("scrubber:replaced"), "\(what): the held scrub wasn't replaced by the swipe (\(jumps.ends))")
        let shown = landed(what, on: nil)
        XCTAssertEqual(shown.split(separator: "@").first.map(String.init), jumps.targets.first,
                       "\(what): the page isn't in the first scrub's chapter, a page on")
    }

    /// A jump still refused when its limit runs out (2 s here, the first's chapter 8 s late): the pill says so, as
    /// Back's does, never a silent flash, and one tap on it sends the jump again, and it lands.
    func testAJumpStillRefusedAtItsLimitSaysSoAndTheTapLands() {
        let what = "a jump that gave up"
        launch(["-GatefoldProbeJumps", "0.3@0,0.7@0.15", "-GatefoldSlowChapterSeconds", "8", "-GatefoldVeilLimitSeconds", "2"])
        let pill = el("reader.back")
        XCTAssertTrue(readsUntil(reads: 300) { pill.exists && pill.label == Self.tryAgain },
                      "\(what): the pill never said the jump didn't go; it reads \(pill.exists ? pill.label : "nothing")")
        shoot("\(what): the pill")
        _ = probeDone(what)
        pill.tap()
        let jumps = hisJumps(what, ends: 3, firstGaveUp: true)
        let target = jumps.targets.last ?? "?"
        XCTAssertEqual(jumps.targets.count, 3, "\(what): the pill's tap didn't send the jump again (\(jumps.targets))")
        XCTAssertEqual(jumps.ends.first, "scrubber:gave_up", "\(what): \(jumps.ends)")
        _ = landed(what, on: target)
    }

    /// One jump into a slow chapter, with nothing else under way: Readium takes it at once. Its time is printed, to
    /// compare with the same jump before the change.
    func testAJumpReadiumTakesAtOnceLands() {
        probe("one jump", ["-GatefoldProbeJumps", "0.7@0", "-GatefoldSlowChapterSeconds", "3"])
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

    /// His jumps' files as he made them, and how each of his moves ended at the host, once `count` have ended. None
    /// gave up or was refused, but the first when `firstGaveUp`.
    private func hisJumps(_ what: String, ends count: Int, firstGaveUp: Bool = false) -> (targets: [String], ends: [String]) {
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
        XCTAssertFalse(jumps.ends.dropFirst(firstGaveUp ? 1 : 0).contains { $0.hasSuffix(":gave_up") || $0.hasSuffix(":refused") },
                       "\(what): a move of his never went (\(jumps.ends.joined(separator: " ")))")
        return jumps
    }

    /// The page once its words hold still, pictured; on `file` when given. Its shown place, "<file>@<progression>".
    @discardableResult
    private func landed(_ what: String, on file: String?) -> String {
        _ = ReaderReads.settle(app, "\(what): the page") { print("REFUSEDJUMP \($0)") }
        shoot("\(what): the page it landed on")
        let shown = value("reader.shownPlace")
        if let file { XCTAssertTrue(shown.hasPrefix(file + "@"), "\(what): the page shows \(shown), not the last jump's \(file)") }
        XCTAssertNotEqual(el("reader.back").label, Self.tryAgain, "\(what): the pill says a jump didn't go")
        return shown
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "refused-jump \(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func probe(_ what: String, _ arm: [String]) {
        launch(arm)
        let probe = probeDone(what)
        // "done; target <href>; ends ...": the last jump's file.
        let target = probe.components(separatedBy: "; ").first { $0.hasPrefix("target ") }.map { String($0.dropFirst("target ".count)) } ?? ""
        let file = target.split(separator: "/").last.map(String.init) ?? target
        let jumps = hisJumps(what, ends: 1)
        let shown = landed(what, on: file)
        print("REFUSEDJUMP \(what): shown \(shown), the last jump's file \(file), ends \(jumps.ends.joined(separator: " "))")
    }
}

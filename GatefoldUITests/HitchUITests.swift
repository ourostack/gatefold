import GatefoldCore
import OuroHXTesting
import XCTest

/// The hitch census: the moves he makes most, each done a few times while the app logs its own frames (`FrameLog`,
/// listening whenever the launch sets `GATEFOLD_FRAME_LOG_DIR`), then judged as `FrameHitches` (a frame more than a
/// quarter of a refresh late is a hitch). Apple's `XCTHitchMetric` and
/// `XCTOSSignpostMetric` report no figures on the simulator (Ouro Feel's `FeelHitches` says the same), so the clock is
/// the app's display link.
///
/// It measures, and fails on a figure only against another of its own on the same runner (a chapter crossing's page
/// beneath against the turns within a chapter): CI's simulators run slower than a device, so the moves are ranked against
/// each other, from the `HITCH` lines this prints (one a measurement, `HITCH-MOVE` a move's total). Each log starts
/// just before the move and runs 2.5 s past it: XCTest's tap returns once the app is idle, and what follows (a page
/// landing, a reflow) is part of the move. Nothing in a log asks the app anything: every element is found before the
/// log starts and the move is a tap on its place, since each query of the app runs on its main thread too.
@MainActor
final class HitchUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()
    private var hinge: OuroDuoHinge?
    private var moves: [(name: String, all: [FrameHitches], peaks: [Double])] = []
    private static let book = "gutenberg-pride-and-prejudice"
    private static let tail: TimeInterval = 2.5
    /// Where a tap brings the controls up or down: on the page, clear of the open Duo's hinge (FeelReaderUITests).
    private static let onThePage = CGVector(dx: 0.35, dy: 0.35)

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        for move in moves {
            let all = FrameHitches.combined(move.all)
            print(String(format: "HITCH-MOVE %@ | %@ | reps %d | ratio %.1f ms/s | peak1s %.1f ms/s | longest %.0f ms | hitch %.0f ms in %.1f s | hitches %d | refresh %.1f ms",
                         device, move.name, move.all.count, all.ratio, move.peaks.max() ?? 0, all.longestMs, all.hitchMs,
                         all.seconds, all.hitches, all.refreshMs))
        }
        moves = []
        app?.terminate()
        if hinge != nil { try? hinge?.set(.closed) }
        hinge = nil
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: The moves

    /// Turns a page forward and back by a tap at each edge, and forward by a swipe, with a still page first as the
    /// runner's floor.
    func testTurns() {
        guard launch() else { return }
        for _ in 0..<3 { measure("still page (floor)") {} }
        for _ in 0..<6 { measure("turn forward (tap)") { tap(at: CGVector(dx: 0.93, dy: 0.5)) }; settle("turn") }
        for _ in 0..<6 { measure("turn back (tap)") { tap(at: CGVector(dx: 0.07, dy: 0.5)) }; settle("turn back") }
        for _ in 0..<4 {
            measure("turn forward (swipe)") {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
                from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)))
            }
            settle("swipe")
        }
    }

    /// Turns across a chapter's end: forward into the next chapter's file and back into the one before, each
    /// crossing three times; the turns between, within a chapter, are counted as plain turns. A crossing shows its
    /// page beneath as soon as a turn within a chapter does: no later than their median plus 250 ms. The median, not the
    /// slowest tenth: of 9 or 11 turns the slowest tenth is the slowest one, and one 543 ms outlier set it. With
    /// nothing of the next chapter loaded before the tap, the leaf lay flat over his old page for 1.4 s, against 0.3 s
    /// within a chapter (iPad probe 47744438975: 1432 ms forward, n=3, against 290 ms, n=11).
    func testChapterBoundaryTurns() {
        chapterBoundaryTurns(keptReady: true)
    }

    /// The same turns with no chapter kept ready, as before it: their frames and memory beside the kept-ready test's,
    /// on the same runner, since frames from one runner to the next differ by more than a chapter kept ready could
    /// cost (iPad probes 47769882113 and 47772607054 against 47763030863). It times; it judges nothing.
    func testChapterBoundaryTurnsWithNoneKeptReady() {
        chapterBoundaryTurns(keptReady: false)
    }

    private func chapterBoundaryTurns(keptReady: Bool) {
        // 0.477 is a few pages before chapter VIII's file ends (it ends at 0.4799 of the book; RotationMidTransition).
        guard launch(at: "0.477", more: keptReady ? [] : ["-GatefoldNoChapterKeptReady", "YES"]) else { return }
        let way = keptReady ? "" : " (none kept ready)"
        print("HITCH \(device) | turns\(way) from \(Date().formatted(.iso8601))")
        var within: [Int] = [], crossingsMs: [Int] = []
        // A turn back and forward first, timed by neither arm: the first turn on a cold shader cache compiles the curl's
        // pipelines on main (352 ms in run 47824764698), and only the arm that ran first on the simulator paid it.
        for x in [0.07, 0.93] {
            tap(at: CGVector(dx: x, dy: 0.5))
            settle("warm turn")
        }
        // Turns within chapter VIII first, back and forward again, for the plain turns' own times on this runner.
        for forward in [false, false, false, false, true, true, true, true] {
            let before = turnWait.turn
            if let h = log({ tap(at: CGVector(dx: forward ? 0.93 : 0.07, dy: 0.5)) }) { record((forward ? "turn forward (tap)" : "turn back (tap)") + way, h) }
            settle("chapter turn")
            if let wait = turnWait(after: before), !wait.crossed { within.append(wait.ms) }
        }
        var crossings = 0, turns = 0
        while crossings < 6, turns < 40 {
            let forward = crossings % 2 == 0
            let before = shownFile, turn = turnWait.turn
            let h = log { tap(at: CGVector(dx: forward ? 0.93 : 0.07, dy: 0.5)) }
            settle("chapter turn")
            turns += 1
            let crossed = shownFile != before && !before.isEmpty
            let name = crossed ? (forward ? "turn forward into the next chapter" : "turn back into the chapter before")
                               : (forward ? "turn forward (tap)" : "turn back (tap)")
            if let h { record(name + way, h) }
            if let wait = turnWait(after: turn) {
                // A crossing by the file it shows: onto a chapter kept ready, the page paints before the navigator names
                // its chapter, and the app's own judgement (`wait.crossed`) can still name the one before (probe 47775632225).
                if crossed { crossingsMs.append(wait.ms) } else if !wait.crossed { within.append(wait.ms) }
            }
            if crossed { crossings += 1 }
        }
        XCTAssertEqual(crossings, 6, "crossed a chapter's end six times in \(turns) turns")
        let sorted = within.sorted()
        XCTAssertGreaterThanOrEqual(sorted.count, 5, "turns within a chapter timed: \(sorted)")
        guard !sorted.isEmpty else { return }
        let median = sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        print("HITCH \(device) | page beneath\(way) | within ms \(sorted) median \(median) | crossings ms \(crossingsMs)")
        guard keptReady else { return }
        XCTAssertEqual(crossingsMs.count, 6, "each crossing's page beneath was timed")
        for ms in crossingsMs {
            XCTAssertLessThanOrEqual(ms, median + 250, "a crossing's page beneath came \(ms) ms after the tap, against \(median) ms for the median turn within a chapter")
        }
    }

    /// The newest turn's count, whether it crossed into another chapter and when its page beneath was pictured, from the
    /// app itself (`reader.turnWait`): counted from the tap, where XCUITest's reads start once the app has gone idle.
    private var turnWait: (turn: Int, crossed: Bool, ms: Int) {
        let parts = ((el("reader.turnWait").value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
        return parts.count == 4 ? (parts[0], parts[2] == 1, parts[3]) : (0, false, -1)
    }

    /// The turn after `turn`, once the app has told it (already, after a settle), or nil.
    private func turnWait(after turn: Int) -> (turn: Int, crossed: Bool, ms: Int)? {
        var wait = turnWait
        readsUntil(reads: 20) { wait = turnWait; return wait.turn > turn }
        return wait.turn > turn ? wait : nil
    }

    /// Turns the device on its side and back upright: the iPad's page becomes a spread and back.
    func testRotation() {
        guard launch() else { return }
        for _ in 0..<3 {
            measure("rotate to landscape") { XCUIDevice.shared.orientation = .landscapeLeft }
            settle("landscape")
            measure("rotate to portrait") { XCUIDevice.shared.orientation = .portrait }
            settle("portrait")
        }
    }

    /// Brings the controls up with a tap on the page and puts them away with another.
    func testControls() {
        guard launch() else { return }
        let close = el("reader.close")
        for _ in 0..<5 {
            measure("controls up") { tap(at: Self.onThePage) }
            XCTAssertTrue(close.waitForExistence(timeout: 30), "the controls came up")
            measure("controls down") { tap(at: Self.onThePage) }
            _ = readsUntil(reads: 100) { !close.exists }
        }
    }

    /// Opens the book from the shelf, the first time cold, and closes it back to the shelf.
    func testOpenFromShelf() {
        guard launch(openBook: false) else { return }
        let cell = el("book.\(Self.book)")
        XCTAssertTrue(cell.waitForExistence(timeout: 120), "the shelf has the book")
        _ = readsUntil(reads: 600) { ((cell.value as? String) ?? "").contains("ready") }
        for i in 0..<4 {
            guard cell.waitForExistence(timeout: 60) else { XCTFail("back on the shelf"); return }
            let place = cell.frame
            measure(i == 0 ? "open from shelf (first, cold)" : "open from shelf") { tap(point: CGPoint(x: place.midX, y: place.midY)) }
            guard ReaderReads.opened(app, "open \(i)", say: { print("HITCH \($0)") }) != nil else { return }
            pastTheCover("open \(i)")
            tap(at: Self.onThePage)
            let close = el("reader.close")
            guard close.waitForExistence(timeout: 30) else { XCTFail("the controls came up to close"); return }
            let at = close.frame
            measure("close to shelf") { tap(point: CGPoint(x: at.midX, y: at.midY)) }
        }
    }

    /// Probe (not to merge): each close's frames, every gap over 50 ms with when it came, to set against the zoom's
    /// end in the app's log; and a tap on the book again just past the zoom's end, its page's time after that tap.
    func testCloseZoomFrames() {
        guard launch(openBook: false) else { return }
        let cell = el("book.\(Self.book)")
        XCTAssertTrue(cell.waitForExistence(timeout: 120), "the shelf has the book")
        _ = readsUntil(reads: 600) { ((cell.value as? String) ?? "").contains("ready") }
        let warmReady = el("library.warmReady")
        let page = el("reader.pageReady")
        for i in 0..<6 {
            // Each round starts from a quiet shelf: every book behind it up, or a minute.
            _ = readsUntil(reads: 600) { ((warmReady.value as? String) ?? "").hasPrefix("3 of 3") }
            guard cell.waitForExistence(timeout: 60) else { XCTFail("back on the shelf"); return }
            let place = cell.frame
            tap(point: CGPoint(x: place.midX, y: place.midY))
            guard ReaderReads.opened(app, "open \(i)", say: { print("HITCH \($0)") }) != nil else { return }
            pastTheCover("open \(i)")
            settle("open \(i)")
            tap(at: Self.onThePage)
            let close = el("reader.close")
            guard close.waitForExistence(timeout: 30) else { XCTFail("the controls came up to close"); return }
            let at = close.frame
            // Odd rounds: tap the book again 1.3 s after the close's tap (the zoom back ended 0.99 to 1.40 s after it in
            // probe run 48078738997); even rounds: leave the shelf alone.
            let again = i % 2 == 1
            var tappedAt: Date?, readyAt: Date?
            let times = clock.frames(tail: 2.5) {
                let closedAt = Date()
                tap(point: CGPoint(x: at.midX, y: at.midY))
                guard again else { RunLoop.current.run(until: Date().addingTimeInterval(3)); return }
                RunLoop.current.run(until: closedAt.addingTimeInterval(1.3))
                tap(point: CGPoint(x: place.midX, y: place.midY))
                tappedAt = Date()
                if readsUntil(reads: 600, { (page.value as? String) == "1" }) { readyAt = Date() }
            } ?? []
            let t0 = times.first ?? 0
            let gaps = zip(times, times.dropFirst()).map { (at: $0 - t0, ms: ($1 - $0) * 1000) }.filter { $0.ms > 50 }
            print("HITCH ZOOM \(i) \(again ? "tapped again" : "left alone") | gaps over 50 ms [at s: ms] " + gaps.map { String(format: "%.2f:%.0f", $0.at, $0.ms) }.joined(separator: " "))
            if again {
                print(String(format: "HITCH QUICK %d | page ready %@ after the second tap (XCTest reads)", i,
                             readyAt.flatMap { r in tappedAt.map { String(format: "%.2f s", r.timeIntervalSince($0)) } } ?? "never"))
                pastTheCover("reopen \(i)")
                tap(at: Self.onThePage)
                guard close.waitForExistence(timeout: 30) else { XCTFail("the controls came up to close again"); return }
                let more = close.frame
                tap(point: CGPoint(x: more.midX, y: more.midY))
            }
        }
    }

    // MARK: What main does

    /// What main spends a plain turn doing: six taps forward in one log, a still page's log first to set against
    /// them. Profiled, so its frames are not counted with the census's.
    func testProfileTurns() {
        guard launch(profiles: true) else { return }
        profile("still page (profiled)") {}
        profile("six turns forward (tap, profiled)") {
            for _ in 0..<6 {
                tap(at: CGVector(dx: 0.93, dy: 0.5))
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
        }
        // The controls, to see whether the shelf under the book re-lays out each time ("shelf header: drop").
        settle("turns")
        profile("controls up and down, three times (profiled)") {
            for _ in 0..<6 {
                tap(at: Self.onThePage)
                RunLoop.current.run(until: Date().addingTimeInterval(1.2))
            }
        }
    }

    /// What main spends the first open from the shelf doing (the census's 4.7 s hold), then a warm open.
    func testProfileOpenFromShelf() {
        guard launch(openBook: false, profiles: true) else { return }
        let cell = el("book.\(Self.book)")
        XCTAssertTrue(cell.waitForExistence(timeout: 120), "the shelf has the book")
        _ = readsUntil(reads: 600) { ((cell.value as? String) ?? "").contains("ready") }
        for i in 0..<2 {
            guard cell.waitForExistence(timeout: 60) else { XCTFail("back on the shelf"); return }
            let place = cell.frame
            profile(i == 0 ? "open from shelf (first, cold, profiled)" : "open from shelf (profiled)", tail: 5) {
                tap(point: CGPoint(x: place.midX, y: place.midY))
            }
            guard ReaderReads.opened(app, "open \(i)", say: { print("HITCH \($0)") }) != nil else { return }
            pastTheCover("open \(i)")
            tap(at: Self.onThePage)
            let close = el("reader.close")
            guard close.waitForExistence(timeout: 30) else { XCTFail("the controls came up to close"); return }
            close.tap()
        }
    }

    /// What main spends the Duo's unfold to flat and fold back doing (the census's 3 s and 1.7 s frames), and three
    /// turns folded and three open, set against each other (a folded turn cost about 8 times an open one).
    func testProfileFoldAndUnfold() throws {
        guard ProcessInfo.processInfo.environment["OURO_DUO_POSTURE_DIR"] != nil else {
            throw XCTSkip("The fold needs the Duo's hinge: run in a hinge shard (TEST_RUNNER_OURO_DUO_POSTURE_DIR)")
        }
        let hinge = try OuroDuoHinge()
        self.hinge = hinge
        guard launch(profiles: true) else { return }
        let threeTurns = {
            for _ in 0..<3 {
                self.tap(at: CGVector(dx: 0.93, dy: 0.5))
                RunLoop.current.run(until: Date().addingTimeInterval(1.5))
            }
        }
        profile("three turns folded (tap, profiled)", threeTurns)
        settle("folded turns")
        for _ in 0..<2 {
            profile("unfold (Duo hinge, profiled)", tail: 4) { try? hinge.set(.open) }
            settle("unfolded")
            profile("three turns open (tap, profiled)", threeTurns)
            settle("open turns")
            profile("fold (Duo hinge, profiled)", tail: 4) { try? hinge.set(.closed) }
            settle("folded")
        }
    }

    /// Logs and profiles `action`, printing its frames as a `HITCH` line and its profile as `HITCH-PROFILE` lines,
    /// and attaching the profile.
    private func profile(_ name: String, tail: TimeInterval = HitchUITests.tail, _ action: () -> Void) {
        let (times, profile) = clock.profile(tail: tail, during: action)
        guard let times else { print("HITCH \(device) | \(name) | the app's frame log did not answer"); return }
        lastPeak = FrameHitches.peakRatio(times: times, window: 1)
        record(name, FrameHitches.analyze(times: times))
        guard let profile else { print("HITCH-PROFILE \(device) | \(name) | no profile written"); return }
        for line in profile.split(separator: "\n") { print("HITCH-PROFILE \(device) | \(name) | \(line)") }
        let attachment = XCTAttachment(string: profile)
        attachment.name = "profile \(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Opens Contents from the controls and jumps to a chapter in it, alternating near and far rows.
    func testContentsJump() {
        guard launch() else { return }
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        for i in 0..<4 {
            guard let contents = controlsUp(then: "reader.contents") else { return }
            measure("Contents opens") { tap(point: contents) }
            guard readsUntil(reads: 150, { rows.firstMatch.exists }) else { XCTFail("the Contents list is up"); return }
            _ = readsUntil(reads: 10) { false }  // The sheet comes to rest.
            guard let row = shownRow(of: rows, last: i % 2 == 0) else { XCTFail("a row is in view"); return }
            measure("Contents jump") { tap(point: row) }
            _ = readsUntil(reads: 150) { !rows.firstMatch.exists }
            settle("contents jump")
        }
    }

    /// Searches the book and jumps to a result, a different one each time.
    func testSearchJump() {
        guard launch() else { return }
        let results = app.buttons.matching(identifier: "search.result")
        for i in 0..<4 {
            guard let search = controlsUp(then: "reader.search") else { return }
            measure("search opens") { tap(point: search) }
            if !readsUntil(reads: 20, { results.firstMatch.exists }) {
                let field = app.searchFields.firstMatch
                guard field.waitForExistence(timeout: 30) else { XCTFail("the search field is up"); return }
                field.tap()
                field.typeText("Darcy")
            }
            guard readsUntil(reads: 300, { results.firstMatch.exists }) else { XCTFail("search found Darcy"); return }
            _ = readsUntil(reads: 10) { false }  // The list comes to rest.
            let shown = results.allElementsBoundByIndex.map(\.frame).filter { inWindow($0) }
            guard !shown.isEmpty else { XCTFail("a result is in view"); return }
            let pick = shown[min(i, shown.count - 1)]
            measure("search jump") { tap(point: CGPoint(x: pick.midX, y: pick.midY)) }
            _ = readsUntil(reads: 150) { ((el("reader.jumpLanding").value as? String) ?? "").hasPrefix("search: ") }
            settle("search jump")
        }
    }

    /// Unfolds the Duo and folds it again with its real hinge (Device Hub, `hinge: true` shards), and turns pages on
    /// the open Duo. Each fold's log runs while Device Hub moves the hinge and lets the simulator settle (about 8 s),
    /// so its peak second (`peak1s`) says more than its ratio over the whole log.
    func testFoldAndUnfold() throws {
        guard ProcessInfo.processInfo.environment["OURO_DUO_POSTURE_DIR"] != nil else {
            throw XCTSkip("The fold needs the Duo's hinge: run in a hinge shard (TEST_RUNNER_OURO_DUO_POSTURE_DIR)")
        }
        let hinge = try OuroDuoHinge()
        self.hinge = hinge
        guard launch() else { return }
        for _ in 0..<3 {
            measure("unfold (Duo hinge)") { try? hinge.set(.open) }
            settle("unfolded")
            for _ in 0..<3 { measure("turn forward, Duo open (tap)") { tap(at: CGVector(dx: 0.93, dy: 0.5)) }; settle("open turn") }
            measure("fold (Duo hinge)") { try? hinge.set(.closed) }
            settle("folded")
        }
    }

    /// A book opened from the shelf for the first time opens at its cover, a picture with no words (screenshots in
    /// probe run 46293998698), so its page is ready and the words probe rightly stays empty. Waits for the page, then
    /// turns past the picture pages to words, so the next open lands where he was reading.
    private func pastTheCover(_ what: String) {
        let ready = el("reader.pageReady")
        guard readsUntil(reads: 600, { (ready.value as? String) == "1" }) else { XCTFail("\(what): the page came up"); return }
        var turns = 0
        while app.readerVisibleText.isEmpty, turns < 4 {
            tap(at: CGVector(dx: 0.93, dy: 0.5))
            turns += 1
            readsUntil(reads: 20) { !app.readerVisibleText.isEmpty }
        }
        if turns > 0 { print("HITCH \(what): turned \(turns) past the cover to words") }
        settle(what)
    }

    // MARK: Measuring

    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.model }

    /// Logs the app's frames through `action` and the tail after it, or nil when the app's log never answered.
    private func log(_ action: () -> Void) -> FrameHitches? {
        guard let times = clock.frames(tail: Self.tail, during: action) else {
            print("HITCH \(device) | the app's frame log did not answer")
            return nil
        }
        lastPeak = FrameHitches.peakRatio(times: times, window: 1)
        return FrameHitches.analyze(times: times)
    }

    private var lastPeak = 0.0

    private func measure(_ name: String, _ action: () -> Void) {
        if let h = log(action) { record(name, h) }
    }

    private func record(_ name: String, _ h: FrameHitches) {
        let peak = lastPeak
        if let i = moves.firstIndex(where: { $0.name == name }) {
            moves[i].all.append(h)
            moves[i].peaks.append(peak)
        } else {
            moves.append((name, [h], [peak]))
        }
        print(String(format: "HITCH %@ | %@ | #%d | ratio %.1f ms/s | peak1s %.1f ms/s | longest %.0f ms at %.2f s | hitch %.0f ms in %.2f s | hitches %d | frames %d | refresh %.1f ms",
                     device, name, moves.first { $0.name == name }?.all.count ?? 0, h.ratio, peak, h.longestMs, h.longestAt,
                     h.hitchMs, h.seconds, h.hitches, h.frames, h.refreshMs))
    }

    // MARK: The app

    private func launch(at spot: String = "0.31", openBook: Bool = true, profiles: Bool = false, more: [String] = []) -> Bool {
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum"]
            + (openBook ? ["-GatefoldOpenBook", Self.book, "-GatefoldGoTo", spot] : []) + more
        app.launchEnvironment.merge(clock.environment(profiles: profiles)) { $1 }
        app.launch()
        guard openBook else { return true }
        guard ReaderReads.opened(app, "the book", say: { print("HITCH \($0)") }) != nil else { return false }
        // Counted first: the page count runs on the main thread after the open, and would land in the first moves.
        _ = ReaderReads.counted(app, "the book", say: { print("HITCH \($0)") })
        settle("opened")
        return true
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private var shownFile: String { String(((el("reader.shownPlace").value as? String) ?? "").split(separator: "@").first ?? "") }

    private func settle(_ what: String) {
        _ = ReaderReads.settle(app, what, say: { print("HITCH \($0)") })
    }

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

    private func tap(at offset: CGVector) { app.coordinate(withNormalizedOffset: offset).tap() }

    private func tap(point: CGPoint) {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    /// Brings the controls up and returns where `id` is, found before any log starts.
    private func controlsUp(then id: String) -> CGPoint? {
        let button = el(id)
        if !button.exists { tap(at: Self.onThePage) }
        guard button.waitForExistence(timeout: 30) else { XCTFail("\(id) is offered"); return nil }
        _ = readsUntil(reads: 5) { false }  // The controls come to rest.
        let f = button.frame
        return CGPoint(x: f.midX, y: f.midY)
    }

    private func inWindow(_ f: CGRect) -> Bool {
        let window = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 60)
        return !f.isEmpty && window.contains(f)
    }

    /// The place of the first or last Contents row wholly in view.
    private func shownRow(of rows: XCUIElementQuery, last: Bool) -> CGPoint? {
        let list = app.collectionViews.firstMatch
        let shown = list.exists ? list.frame : app.windows.firstMatch.frame
        let frames = rows.allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty && shown.contains($0) }
            .sorted { $0.minY < $1.minY }
        guard let f = last ? frames.last : frames.dropFirst().first ?? frames.first else { return nil }
        return CGPoint(x: f.midX, y: f.midY)
    }
}

/// The test's side of the app's frame log (`FrameLog`): a directory the simulator app can write and the runner read,
/// and the Darwin notifications that start and stop a log (`FrameLogNames`).
@MainActor
struct FrameClock {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("gatefold-frames-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    /// The launch environment that turns the app's log on; `profiles` also has each log profile main
    /// (`StackProfile`), which costs main a little each sample, so a profiled log is not a hitch reading.
    func environment(profiles: Bool = false) -> [String: String] {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return [FrameLogNames.directoryVariable: directory.path]
            .merging(profiles ? [FrameLogNames.profileVariable: "1"] : [:]) { $1 }
    }

    /// The app's frame times from just before `action` to `tail` seconds after it, or nil if the app did not start a
    /// log within 30 s or write it within 30 s of the stop.
    func frames(tail: TimeInterval, during action: () -> Void) -> [Double]? {
        run(tail: tail, profiled: false, during: action).times
    }

    /// The frame log's text from just before `action` to `tail` seconds after it, for a caller that reads more than
    /// the frame times (a turn's span, `FrameHitches.turnFrames`); nil as `frames`.
    func log(tail: TimeInterval, during action: () -> Void) -> String? {
        run(tail: tail, profiled: false, during: action).text
    }

    /// As `frames`, with the profile of main the app wrote after them (`StackProfile.text`), for a launch with
    /// `environment(profiles: true)`.
    func profile(tail: TimeInterval, during action: () -> Void) -> (times: [Double]?, profile: String?) {
        let got = run(tail: tail, profiled: true, during: action)
        return (got.times, got.profile)
    }

    private func run(tail: TimeInterval, profiled: Bool, during action: () -> Void)
        -> (times: [Double]?, profile: String?, text: String?) {
        let files = FileManager.default
        let started = directory.appendingPathComponent(FrameLogNames.startedFile)
        let written = directory.appendingPathComponent(FrameLogNames.framesFile)
        let profile = directory.appendingPathComponent(FrameLogNames.profileFile)
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        for url in [started, written, profile] { try? files.removeItem(at: url) }
        post(FrameLogNames.startNotification)
        guard wait(for: started, timeout: 30) else { return (nil, nil, nil) }
        action()
        RunLoop.current.run(until: Date().addingTimeInterval(tail))
        post(FrameLogNames.stopNotification)
        guard wait(for: written, timeout: 30), let text = try? String(contentsOf: written, encoding: .utf8) else {
            return (nil, nil, nil)
        }
        let times = FrameHitches.parse(text).times
        guard profiled, wait(for: profile, timeout: 60) else { return (times, nil, text) }
        return (times, try? String(contentsOf: profile, encoding: .utf8), text)
    }

    /// Has the reader open `sheet` (one of `FrameLogNames.sheets`) as its button would, without XCTest reading the
    /// app: a tap, even by its point, has XCTest describe the app's screen on main first.
    func open(_ sheet: String) { post(FrameLogNames.openNotification(sheet)) }

    private func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString),
                                             nil, nil, true)
    }

    private func wait(for url: URL, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: url.path) {
            if Date() >= deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return true
    }
}

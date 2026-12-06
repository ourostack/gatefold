import XCTest

/// The page curl on a Metal layer (gatefold#1048). SwiftUI's curl displays its layer on main about
/// once a frame for the whole of every turn, 190 ms a tap's turn and 615 ms a swipe's on CI's iPad (#1048 step 0, run
/// 47566085465). The Metal curl must draw every turn, the first included, with no RenderBox display on main while it
/// shows (`-GatefoldRBTurnProbe`), and draw the same pixels as SwiftUI's (`-GatefoldCheckMetalCurl`).
@MainActor
final class MetalCurlUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// The numbers in a tally mark, in order; none before the app first marks it.
    private func counts(_ id: String) -> [Int] {
        let mark = el(id)
        guard mark.exists else { return [] }
        return ((mark.value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    /// A mark's text; "none" before the app first marks it (a SwiftUI launch never marks the Metal curl's). Read only once
    /// it exists: reading a missing element's value fails the test (the A/B's first run, 47651445745).
    private func value(_ id: String) -> String {
        let mark = el(id)
        return mark.exists ? mark.value as? String ?? "none" : "none"
    }

    private func launch(_ extra: [String], theme: String = "daylight", metal: Bool = true, waitsForPipeline: Bool = true) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldMetalCurl", metal ? "YES" : "NO", "-GatefoldPageTurn", "curl",
            "-GatefoldTheme", theme, "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
        ] + extra
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("METALCURL \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("METALCURL \($0)") }.words.isEmpty,
                       "the opened page showed words")
        // Every turn of a Metal launch is Metal's: the first turn waits for the pipeline. Cold, a simulator's first
        // compile took 27 to 40 s; the system keeps it, and later launches took 2.2 to 2.8 s (#1059's verify).
        if metal, waitsForPipeline { XCTAssertNotEqual(pipeline(), "none", "the curl's pipeline was made") }
    }

    private func tapForward(landing n: Int) {
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        waitForLandings(n)
    }

    /// The path every reader takes on a first launch: he turns while the curl's pipeline compiles and gets SwiftUI's
    /// curl, then it is made and his next turn is Metal's. Named to run first in its class, so on a cold simulator the
    /// compile is the real one (27 to 40 s); the pipeline is also held back until his first turn has landed
    /// (`-GatefoldMetalCurlHeldTurns`), so a warm simulator turns before it too. Every turn's frames are whole, its
    /// first leaf at the corner and none blank; the counts' tally says SwiftUI drew the first and Metal the next two;
    /// and each Metal turn's pixels match SwiftUI's drawing of the same curl.
    func testABeforeItsPipelineATurnIsSwiftUIsAndAfterItMetalsWithEveryFrameWhole() {
        launch(["-GatefoldJudgeTurns", "YES", "-GatefoldMetalCurlHeldTurns", "1", "-GatefoldCheckMetalCurl", "YES"],
               waitsForPipeline: false)
        let madeAtFirstTurn = value("reader.metalPipeline")
        tapForward(landing: 1)
        let made = pipeline()
        Thread.sleep(forTimeInterval: 2)
        tapForward(landing: 2)
        Thread.sleep(forTimeInterval: 2)
        tapForward(landing: 3)
        _ = waitForJudged(3)
        let judged = value("reader.turnsJudged").components(separatedBy: " | ")
        let drawn = counts("reader.turnsDrawn")
        let line = "METALCURL switch: pipeline at the first turn \(madeAtFirstTurn), then \(made); judged \(judged); drawn (metal swiftui fade) \(value("reader.turnsDrawn")); pixels \(value("reader.metalCurlChecks")); landings \(value("reader.turnLandings"))"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(madeAtFirstTurn, "none", "the first turn came before the pipeline: \(line)")
        XCTAssertEqual(drawn, [2, 1, 0], "SwiftUI drew the first turn and Metal the next two, as the counts count them: \(line)")
        XCTAssertEqual(judged.map { $0.components(separatedBy: " ").first ?? "" }, ["swiftui", "metal", "metal"],
                       "in that order: \(line)")
        for (i, turn) in judged.enumerated() {
            XCTAssertTrue(turn.contains(" whole "), "turn \(i + 1)'s frames were whole: \(turn)")
            XCTAssertTrue(turn.contains(" undrawn 0 "), "no frame of turn \(i + 1) showed its curl undrawn: \(turn)")
            let first = turn.components(separatedBy: " first ").last.flatMap { Double($0.prefix(4)) } ?? 0
            // A tap's turn lifts the corner up and in to 0.8 of the page in 0.12 s (`animatedTurn`); a slow frame can
            // show it partway there, never further.
            XCTAssertGreaterThanOrEqual(first, 0.75, "turn \(i + 1)'s leaf began at the corner, not mid-page: \(turn)")
        }
        let c = counts("reader.metalCurlChecks")
        XCTAssertEqual(c, [4, 0, 0], "both Metal turns matched SwiftUI's pixels, with the leaf and the page beneath: \(line)")
    }

    /// Waits, in reads, until `n` turns have been judged (a turn's judge ends 3 flat frames after it lands).
    private func waitForJudged(_ n: Int) -> Int {
        var reads = 0
        while value("reader.turnsJudged").components(separatedBy: " | ").count < n || value("reader.turnsJudged") == "none",
              reads < 100, appRuns() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        return reads
    }

    /// Waits, in reads and never seconds, for `n` landings (a starved runner's turns take longer, gatefold#166).
    /// Whether the app still runs: a wait stops once it doesn't, so a crash costs a read, not every read the wait has
    /// left. A dead app answers each query only after XCTest's own snapshot timeout: PR 2's probe (run 47644157215)
    /// crashed in its first launch and then waited 55 min.
    private func appRuns() -> Bool {
        let runs = app.state != .notRunning
        if !runs { XCTFail("the app is no longer running") }
        return runs
    }

    private func waitForLandings(_ n: Int) {
        var reads = 0
        while (counts("reader.turnLandings").first ?? 0) < n, reads < 600, appRuns() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
    }

    private func swipe(forward: Bool) {
        let page = el("reader.page")
        let from = page.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.92 : 0.08, dy: 0.8))
        let to = page.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.15 : 0.85, dy: 0.7))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: XCUIGestureVelocity(800), thenHoldForDuration: 0)
    }

    /// A tap, the reader's own 3 turns, 2 swipes forward and 1 back: every turn drawn on Metal, the first included (its
    /// pipeline made off main once launch went quiet), and no RenderBox layer displayed on main while a curl showed.
    func testEveryTurnIsDrawnOnMetalWithNoRenderBoxDisplay() {
        launch(["-GatefoldRBTurnProbe", "YES", "-GatefoldQuietTurns", "3"])
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        // Quiet: no query while the reader turns.
        Thread.sleep(forTimeInterval: 4 * 3)
        waitForLandings(4)
        for (i, forward) in [true, true, false].enumerated() {
            Thread.sleep(forTimeInterval: 2)
            swipe(forward: forward)
            waitForLandings(5 + i)
        }
        // metal, swiftUI
        let drawn = counts("reader.metalCurlTurns")
        // turns, displays while a curl showed, their main ms
        let rb = counts("reader.rbTurns")
        let line = "METALCURL turns \(value("reader.metalCurlTurns")); rb \(value("reader.rbTurns")); landings \(value("reader.turnLandings"))"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, 7, "his tap, the reader's 3 turns and 3 swipes landed: \(line)")
        XCTAssertEqual(drawn.first ?? 0, 7, "every turn was drawn on Metal: \(line)")
        XCTAssertEqual(drawn.dropFirst().first ?? -1, 0, "no turn, the first included, was drawn by SwiftUI: \(line)")
        XCTAssertEqual(rb.first ?? 0, 7, "the probe saw every turn: \(line)")
        XCTAssertEqual(rb.dropFirst().first ?? -1, 0, "no RenderBox layer displayed on main while a curl showed: \(line)")
    }

    /// Waits, in reads, for the curl's pipeline to be made (`reader.metalPipeline`): at most 3 min, as a fresh
    /// simulator's first launch took 27 s to make it, 46.7 s after launch (#1059's verify).
    private func pipeline() -> String {
        var reads = 0
        while !el("reader.metalPipeline").exists, reads < 900, appRuns() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        return value("reader.metalPipeline")
    }

    /// Gatefold#1048's paired A/B: each turn's longest frame and the app's footprint, Metal's curl against SwiftUI's, in
    /// four launches on one simulator ordered SwiftUI, Metal, Metal, SwiftUI, so neither arm has the warmer runner. Each
    /// launch takes the same 7 turns: a tap, the reader's 3 quiet turns, 2 swipes forward and 1 back. A Metal launch waits
    /// for its pipeline first, so every one of its turns is Metal's. Metal's median longest frame may be no worse.
    func testThePairedWorstFrameAB() {
        var worsts: [Bool: [Int]] = [false: [], true: []]
        var footprints: [Bool: [Int]] = [false: [], true: []]
        // The first page's open, launch to its cover lifting (`reader.openLiftAfter`): the pipeline's compile must not
        // slow it.
        var openMs: [Bool: [Int]] = [false: [], true: []]
        for (i, metal) in [false, true, true, false].enumerated() {
            if i > 0 { app.terminate() }
            launch(["-GatefoldQuietTurns", "3"], metal: metal)
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 4 * 3)
            waitForLandings(4)
            for (j, forward) in [true, true, false].enumerated() {
                Thread.sleep(forTimeInterval: 2)
                swipe(forward: forward)
                waitForLandings(5 + j)
            }
            let opened = counts("reader.openLiftAfter").first
            if let opened { openMs[metal]!.append(opened) }
            let turns = counts("reader.turnWorstMs"), drawn = counts("reader.metalCurlTurns")
            let line = "METALCURL ab launch \(i + 1) \(metal ? "metal" : "swiftui"): worst ms \(turns); drawn \(value("reader.metalCurlTurns")); opened in \(opened.map { "\($0) ms" } ?? "unknown"); pipeline \(metal ? value("reader.metalPipeline") : "none"); footprint MB (last, most) \(value("reader.footprintMB")); landings \(value("reader.turnLandings"))"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            XCTAssertEqual(turns.count, 7, "all 7 turns landed and were timed: \(line)")
            if metal { XCTAssertEqual(drawn.first ?? 0, 7, "every turn was Metal's: \(line)") }
            worsts[metal]! += turns
            if let most = counts("reader.footprintMB").last { footprints[metal]!.append(most) }
        }
        func median(_ a: [Int]) -> Double {
            let s = a.sorted()
            guard !s.isEmpty else { return .nan }
            return s.count % 2 == 1 ? Double(s[s.count / 2]) : Double(s[s.count / 2 - 1] + s[s.count / 2]) / 2
        }
        let (m, u) = (worsts[true]!, worsts[false]!)
        let line = "METALCURL ab: longest frame median (max) metal \(median(m)) (\(m.max() ?? 0)) ms, swiftui \(median(u)) (\(u.max() ?? 0)) ms, of \(m.count) and \(u.count) turns; footprint most metal \(footprints[true]!) swiftui \(footprints[false]!) MB; first page opened metal \(openMs[true]!) swiftui \(openMs[false]!) ms"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertLessThanOrEqual(median(m), median(u), "Metal's median longest frame is no worse than SwiftUI's: \(line)")
    }

    /// The Metal curl's pixels against SwiftUI's drawing of the same curl, before it shows and once the page beneath is
    /// in: none more than 1 level apart, with controls that show the check sees the curl and where the leaf is.
    /// ["matched", "differed", "blind"]
    private func checkPixels(_ name: String, theme: String = "daylight", extra: [String] = [], back: Bool = false) {
        launch(["-GatefoldCheckMetalCurl", "YES"] + extra, theme: theme)
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        waitForLandings(1)
        Thread.sleep(forTimeInterval: 2)
        swipe(forward: true)
        waitForLandings(2)
        if back {
            Thread.sleep(forTimeInterval: 2)
            swipe(forward: false)
            waitForLandings(3)
        }
        let turns = back ? 3 : 2
        let c = counts("reader.metalCurlChecks")
        let line = "METALCURL \(name) pixels \(value("reader.metalCurlChecks")); turns \(value("reader.metalCurlTurns")); landings \(value("reader.turnLandings"))"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(counts("reader.metalCurlTurns").first ?? 0, turns, "every turn was drawn on Metal: \(line)")
        XCTAssertEqual(c.reduce(0, +), turns * 2, "each turn was checked with its leaf and with the page beneath: \(line)")
        XCTAssertEqual(c.dropFirst().first ?? -1, 0, "no Metal curl differed from SwiftUI's: \(line)")
        XCTAssertEqual(c.dropFirst(2).first ?? -1, 0, "every check's controls saw the curl and where the leaf was: \(line)")
    }

    func testAPagesPixelsMatchSwiftUIsForwardAndBack() {
        checkPixels("page", back: true)
    }

    func testADarkPagesPixelsMatchSwiftUIs() {
        checkPixels("dark page", theme: "midnight")
    }

    func testASpreadsPixelsMatchSwiftUIs() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        checkPixels("spread", extra: ["-GatefoldForcePosture", "spread"], back: true)
    }
}

import XCTest

/// The page curl on a Metal layer (gatefold#1048, `-GatefoldMetalCurl`). SwiftUI's curl displays its layer on main about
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

    private func value(_ id: String) -> String { el(id).value as? String ?? "none" }

    private func launch(_ extra: [String], theme: String = "daylight", metal: Bool = true) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldMetalCurl", metal ? "YES" : "NO", "-GatefoldPageTurn", "curl",
            "-GatefoldTheme", theme, "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
        ] + extra
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("METALCURL \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("METALCURL \($0)") }.words.isEmpty,
                       "the opened page showed words")
    }

    /// Waits, in reads and never seconds, for `n` landings (a starved runner's turns take longer, gatefold#166).
    private func waitForLandings(_ n: Int) {
        var reads = 0
        while (counts("reader.turnLandings").first ?? 0) < n, reads < 600 {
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
        while !el("reader.metalPipeline").exists, reads < 900 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        return value("reader.metalPipeline")
    }

    /// Gatefold#1048's PR 2, a probe: how long the curl's pipeline takes on this simulator's first launch, its second
    /// and its third, and whether it honours a binary archive of it. The first launch makes it as always and harvests
    /// the archive; the second makes it from the archive alone (a miss fails) before as always; the third as always,
    /// with whatever the system's own cache kept. Run first in its job, so the first launch is the simulator's first.
    func testThePipelinesTimeOnAFreshSimulatorAndFromAnArchive() {
        var said: [String] = []
        for (i, archive) in ["harvest", "use", "none"].enumerated() {
            if i > 0 { app.terminate() }
            launch(["-GatefoldMetalCurlArchive", archive])
            let made = pipeline()
            said.append("launch \(i + 1) (\(archive)): \(made)")
            print("METALCURL pipeline \(said.last!)")
            XCTAssertNotEqual(made, "none", "the pipeline was made within 3 min of launch \(i + 1)")
        }
        let line = "METALCURL pipeline " + said.joined(separator: " | ")
        XCTContext.runActivity(named: line) { _ in }
    }

    /// Gatefold#1048's paired A/B: each turn's longest frame and the app's footprint, Metal's curl against SwiftUI's, in
    /// four launches on one simulator ordered SwiftUI, Metal, Metal, SwiftUI, so neither arm has the warmer runner. Each
    /// launch takes the same 7 turns: a tap, the reader's 3 quiet turns, 2 swipes forward and 1 back. A Metal launch waits
    /// for its pipeline first, so every one of its turns is Metal's. Metal's median longest frame may be no worse.
    func testThePairedWorstFrameAB() {
        var worsts: [Bool: [Int]] = [false: [], true: []]
        var footprints: [Bool: [Int]] = [false: [], true: []]
        for (i, metal) in [false, true, true, false].enumerated() {
            if i > 0 { app.terminate() }
            launch(["-GatefoldQuietTurns", "3"], metal: metal)
            if metal { XCTAssertNotEqual(pipeline(), "none", "launch \(i + 1)'s pipeline was made") }
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 4 * 3)
            waitForLandings(4)
            for (j, forward) in [true, true, false].enumerated() {
                Thread.sleep(forTimeInterval: 2)
                swipe(forward: forward)
                waitForLandings(5 + j)
            }
            let turns = counts("reader.turnWorstMs"), drawn = counts("reader.metalCurlTurns")
            let line = "METALCURL ab launch \(i + 1) \(metal ? "metal" : "swiftui"): worst ms \(turns); drawn \(value("reader.metalCurlTurns")); footprint MB (last, most) \(value("reader.footprintMB")); landings \(value("reader.turnLandings"))"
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
        let line = "METALCURL ab: longest frame median (max) metal \(median(m)) (\(m.max() ?? 0)) ms, swiftui \(median(u)) (\(u.max() ?? 0)) ms, of \(m.count) and \(u.count) turns; footprint most metal \(footprints[true]!) swiftui \(footprints[false]!) MB"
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

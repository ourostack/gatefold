import XCTest

/// A turn's leaf picture is made before the turn, once the page has landed and settled, so the turn's first frame
/// doesn't wait for it. Taken at the turn's start, it held main 21 to 67 ms in each of CI's iPad turns, inside the
/// turn's frames, and the curl's first frame came 51 to 100 ms after the tap (probe run 47498499264). And a leaf made
/// early never shows a page that has since changed: each turn whose leaf was ready also pictures the page as it starts
/// and compares the two (`-GatefoldCheckLeaf`). Counts only, never words.
@MainActor
final class LeafReadyUITests: XCTestCase {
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

    private func launch(_ extra: [String]) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldCheckLeaf", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
        ] + extra
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("LEAFREADY \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("LEAFREADY \($0)") }.words.isEmpty,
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

    /// The order verify run 47510405476 hints at: a highlights change starts a leaf, the late image's picture arrives
    /// only after that leaf was pictured, and the leaf is kept or let go after the page says it moved. The next turn's
    /// leaf must still show the picture.
    func testALatePictureArrivingAsItsLeafIsMadeIsInTheNextTurnsLeaf() {
        launch(["-GatefoldLateImage", "YES", "-GatefoldLateImageOrder", "YES"])
        var reads = 0
        while (el("reader.lateImage").value as? String) != "arrived", reads < 150 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        XCTAssertEqual(el("reader.lateImage").value as? String, "arrived", "the late image's picture arrived inside a leaf")
        Thread.sleep(forTimeInterval: 2)
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        waitForLandings(1)
        let checks = counts("reader.leafChecks")
        let line = "LEAFREADY order leaf \(el("reader.leafReady").value as? String ?? "none"); checks \(el("reader.leafChecks").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, 1, "the turn landed: \(line)")
        XCTAssertEqual(checks.first ?? 0, 1, "the turn's leaf was ready and checked: \(line)")
        XCTAssertEqual(checks.dropFirst().first ?? 0, 0, "the turn's leaf showed the late picture: \(line)")
    }

    /// The gap between a picture's load and its paint: a large late picture, which WebKit decodes after its load event,
    /// and a leaf pictured as soon as the page says it moved after that load. The next turn's leaf must show it.
    func testALargeLatePictureDecodedAfterItsLoadIsInTheNextTurnsLeaf() {
        launch(["-GatefoldLateImage", "YES", "-GatefoldLateImageDecode", "YES"])
        var reads = 0
        while (el("reader.lateImage").value as? String) != "arrived", reads < 150 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        XCTAssertEqual(el("reader.lateImage").value as? String, "arrived", "the large late picture arrived")
        Thread.sleep(forTimeInterval: 3)
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        waitForLandings(1)
        let checks = counts("reader.leafChecks")
        let line = "LEAFREADY decode leaf \(el("reader.leafReady").value as? String ?? "none"); checks \(el("reader.leafChecks").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, 1, "the turn landed: \(line)")
        XCTAssertEqual(checks.first ?? 0, 1, "the turn's leaf was ready and checked: \(line)")
        XCTAssertEqual(checks.dropFirst().first ?? 0, 0, "the turn's leaf showed the large late picture: \(line)")
    }

    /// The same gap, forced: at the large picture's load event, before its decode resolves, the ready leaf is let go and
    /// the next pictured at once. The page must let that leaf go once the picture paints, or the leaf must show it: the
    /// turn's leaf matches its page either way. Without a move once the picture is decoded, the leaf kept lacks it.
    func testALeafPicturedAtALargePicturesLoadIsLetGoOrShowsIt() {
        launch(["-GatefoldLateImage", "YES", "-GatefoldLateImageDecode", "YES", "-GatefoldLateImageGapLeaf", "YES"])
        var reads = 0
        func story() -> String { el("reader.gapLeaf").value as? String ?? "" }
        while !(story().contains("kept") || story().contains("dropped") || story().contains("not pictured")), reads < 150 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        XCTAssertEqual(el("reader.lateImage").value as? String, "arrived", "the large late picture arrived")
        Thread.sleep(forTimeInterval: 3)
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        waitForLandings(1)
        let checks = counts("reader.leafChecks")
        let line = "LEAFREADY gap leaf \(el("reader.leafReady").value as? String ?? "none"); checks \(el("reader.leafChecks").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none"); gap leaf: \(story())"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertTrue(story().contains("before decode"), "the leaf was asked for inside the gap: \(line)")
        XCTAssertTrue(story().contains("pictured, its decode not yet resolved"), "the leaf was pictured inside the gap: \(line)")
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, 1, "the turn landed: \(line)")
        XCTAssertEqual(checks.dropFirst().first ?? 0, 0, "the turn's leaf showed the large late picture: \(line)")
        XCTAssertTrue(story().contains("dropped: page changed") || story().contains("checked at the turn: matched"),
                      "the gap's leaf was let go, or matched its page: \(line)")
    }

    /// Probe (not for main): the leaf pictured at a large picture's load six times, on its own.
    func testGapLeafRepeated() {
        for _ in 0..<6 { testALeafPicturedAtALargePicturesLoadIsLetGoOrShowsIt() }
    }

    /// Probe (not for main): the late picture ten times and the quiet turns three, for how often a ready leaf differs.
    func testLeafChecksRepeated() {
        for _ in 0..<10 { testALatePictureIsInTheNextTurnsLeaf() }
        for _ in 0..<3 { testEachQuietTurnFindsItsLeafReady() }
        for _ in 0..<3 { testALatePictureArrivingAsItsLeafIsMadeIsInTheNextTurnsLeaf() }
        for _ in 0..<3 { testALargeLatePictureDecodedAfterItsLoadIsInTheNextTurnsLeaf() }
        for _ in 0..<5 { testALeafPicturedAtALargePicturesLoadIsLetGoOrShowsIt() }
    }

    /// The quiet method: one tap, then the reader's own seven turns, each 1.5 s after the last landed. Each of those
    /// seven finds its leaf ready, and every ready leaf showed the page its turn started on.
    func testEachQuietTurnFindsItsLeafReady() {
        let quiet = 7
        launch(["-GatefoldQuietTurns", "\(quiet)"])
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        // Quiet: no query while the reader turns.
        Thread.sleep(forTimeInterval: Double(quiet + 1) * 3)
        waitForLandings(quiet + 1)
        // ready, taken, stale, kept, dropped
        let leaf = counts("reader.leafReady")
        // matched, differed
        let checks = counts("reader.leafChecks")
        let line = "LEAFREADY leaf \(el("reader.leafReady").value as? String ?? "none"); checks \(el("reader.leafChecks").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        XCTAssertGreaterThanOrEqual(leaf.first ?? 0, quiet, "each of the reader's \(quiet) turns found its leaf ready: \(line)")
        XCTAssertEqual(checks.first ?? 0, leaf.first ?? 0, "each ready leaf was checked against the page: \(line)")
        XCTAssertEqual(checks.dropFirst().first ?? 0, 0, "no ready leaf differed from the page its turn started on: \(line)")
    }

    /// A picture that arrives after the page settled (`-GatefoldLateImage`: a red square in a box laid out before it)
    /// repaints the page without moving it. The next turn's leaf shows the square: a leaf made before the picture came
    /// is dropped, never shown.
    func testALatePictureIsInTheNextTurnsLeaf() {
        launch(["-GatefoldLateImage", "YES"])
        var reads = 0
        while (el("reader.lateImage").value as? String) != "arrived", reads < 150 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        XCTAssertEqual(el("reader.lateImage").value as? String, "arrived", "the late image's picture arrived")
        // The page hears its picture arrive and settles again.
        Thread.sleep(forTimeInterval: 2)
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        waitForLandings(1)
        let checks = counts("reader.leafChecks")
        let line = "LEAFREADY late leaf \(el("reader.leafReady").value as? String ?? "none"); checks \(el("reader.leafChecks").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, 1, "the turn landed: \(line)")
        XCTAssertEqual(checks.first ?? 0, 1, "the turn's leaf was made before it, after the picture arrived, and checked: \(line)")
        XCTAssertEqual(checks.dropFirst().first ?? 0, 0, "the turn's leaf showed the late picture, not the page before it: \(line)")
    }
}

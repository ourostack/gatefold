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

    /// The leaf kept as its web view's own picture (gatefold#1044) draws the turn's curl, at its first frame and mid-curl,
    /// the same as the whole page drawn on the paper: no byte more than 1 level apart (`-GatefoldCheckTopFrame`), with
    /// controls that show the check sees the curl and where the leaf sits. ["matched", "differed", "whole", "blind"]
    private func checkTopFrames(_ name: String, extra: [String]) -> (counts: [Int], line: String) {
        let quiet = 3
        launch(["-GatefoldCheckTopFrame", "YES", "-GatefoldQuietTurns", "\(quiet)"] + extra)
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        // Quiet: no query while the reader turns.
        Thread.sleep(forTimeInterval: Double(quiet + 1) * 3)
        waitForLandings(quiet + 1)
        let line = "LEAFREADY \(name) top frames \(el("reader.topFrameChecks").value as? String ?? "none"); leaf \(el("reader.leafReady").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        let c = counts("reader.topFrameChecks")
        XCTAssertEqual(c.count, 4, "each turn's curl was checked: \(line)")
        XCTAssertEqual(c.dropFirst().first ?? -1, 0, "no turn's curl at its leaf's frame differed from the whole page: \(line)")
        XCTAssertEqual(c.dropFirst(3).first ?? -1, 0, "every check's controls saw the curl and where the leaf sat: \(line)")
        return (c, line)
    }

    func testATurnsCurlIsTheSameAtItsLeafsFrame() {
        let (c, line) = checkTopFrames("page", extra: [])
        XCTAssertGreaterThanOrEqual(c.first ?? 0, 3, "the reader's turns' leaves were kept at their frames and checked: \(line)")
    }

    func testASpreadsCurlIsTheSameAtItsLeafsFrame() {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let (c, line) = checkTopFrames("spread", extra: ["-GatefoldForcePosture", "spread"])
        // A spread's leaf may be the whole page (two web views are drawn again on the paper); either way none differs.
        XCTAssertGreaterThanOrEqual((c.first ?? 0) + (c.dropFirst(2).first ?? 0), 3, "the reader's turns were checked: \(line)")
    }

    /// Probe (gatefold#1044): RBLayer displays on main in each turn (`-GatefoldRBTurnProbe`), the leaf at its frame
    /// against the leaf as the whole page, arms in the order framed, wholeleaf, wholeleaf, framed; the curl's pixels
    /// checked each turn as well.
    func testRBDisplaysPerTurnFramedAgainstWhole() {
        for arm in ["framed", "wholeleaf", "wholeleaf", "framed"] {
            app.terminate()
            launch(["-GatefoldRBTurnProbe", "YES", "-GatefoldTurnPicturesArm", arm, "-GatefoldCheckTopFrame", "YES",
                    "-GatefoldQuietTurns", "5"])
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 6 * 3)
            waitForLandings(6)
            let line = "LEAFREADY rb \(arm) top frames \(el("reader.topFrameChecks").value as? String ?? "none"); leaf \(el("reader.leafReady").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, 6, "his turn and the reader's 5 landed: \(line)")
        }
    }

    /// Probe (gatefold#1048 step 0): the curl's RBLayer displays and CurlOverlay body evaluations in each turn, split into
    /// before the curl, dragged or lifted, and landing, with the UI tests' `LeafEdgeProbe` off and on (off, on, on, off).
    /// Each launch: a tap and the reader's own 3 turns, then 3 swipes dragged across the page.
    func testCurlDisplaysWithTheEdgeProbeOffAndOn() {
        for probe in ["off", "on", "on", "off"] {
            app.terminate()
            launch(["-GatefoldRBTurnProbe", "YES", "-GatefoldQuietTurns", "3"] + (probe == "off" ? ["-GatefoldNoLeafEdgeProbe", "YES"] : []))
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 4 * 3)
            waitForLandings(4)
            for swipe in 1...3 {
                Thread.sleep(forTimeInterval: 2)
                let page = el("reader.page")
                page.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.8))
                    .press(forDuration: 0.1, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.7)),
                           withVelocity: XCUIGestureVelocity(800), thenHoldForDuration: 0)
                waitForLandings(4 + swipe)
            }
            let line = "LEAFREADY rbstep0 edge probe \(probe) landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, 7, "his tap, the reader's 3 turns and 3 swipes landed: \(line)")
        }
    }

    /// On demand, not in a shard (`scripts/ci-shards.unrun`): the late picture ten times, for how often a ready leaf
    /// differs from its page. A probe's dispatch runs it with `only_tests`.
    func testALatePictureTenTimes() {
        for _ in 0..<10 { testALatePictureIsInTheNextTurnsLeaf() }
    }
}

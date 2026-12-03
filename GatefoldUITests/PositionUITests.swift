import XCTest

/// The reader keeps your place: rotation, posture and type changes never lose the words you were on.
/// The app exposes a hidden probe, `reader.anchorCheck`, which reads "anchor-visible" once a reflow
/// settles with the first words of the page you were on still on screen.
///
/// The tests don't depend on how the device starts: each launch forces the posture it needs
/// (`-GatefoldForcePosture`) and checks the reader's `reader.posture` probe before going on, so a Duo
/// left open, half open or folded runs them the same way.
@MainActor
final class PositionUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(posture: String = "single", _ extra: [String] = []) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
            "-GatefoldTheme", "vellum", "-GatefoldForcePosture", posture, "-GatefoldPostureSwitches", "YES",
        ] + extra
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].waitForExistence(timeout: 30))
        expectPosture(posture)
        // Wait until the book has laid out and the reader has a place (the first words on the page).
        // An unfolded Duo can reflow before the first place is taken, so the number may not be 0.
        waitForProbe(prefix: "ready", timeout: 90, what: "first page")
        // The first place can be taken seconds before the open's cover lifts (the launch jump held it 7 s past it on
        // main run 47153574164), and a tap on the cover brings up the controls instead of turning: wait for the lift.
        let lifted = app.descendants(matching: .any)["reader.pageReady"]
        let (shown, value, timing) = poll(lifted, value: true, timeout: 60) { $0 == "1" }
        XCTAssertTrue(shown, "the open's cover lifts: reader.pageReady reads \(value)\(timing)")
        // Turn a page so the place is the reader's own.
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        sleep(2)
    }

    /// Reads `element`'s label until `ok` holds or `timeout` passes, timing each read: a read that
    /// takes seconds means the app's main thread was busy, not that the reader was in the wrong state.
    private func poll(_ element: XCUIElement, value: Bool = false, timeout: TimeInterval, until ok: (String) -> Bool) -> (Bool, String, String) {
        let start = Date()
        var label = "", slowest = 0.0, reads = 0
        while true {
            let t = Date()
            label = value ? (element.exists ? (element.value as? String) ?? "" : "") : element.label
            slowest = max(slowest, Date().timeIntervalSince(t)); reads += 1
            if ok(label) {
                if slowest > 1 { print(String(format: "probe timing: %d reads in %.1f s, slowest %.1f s", reads, Date().timeIntervalSince(start), slowest)) }
                return (true, label, "")
            }
            if Date().timeIntervalSince(start) > timeout { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return (false, label, String(format: " (%d reads in %.0f s, slowest %.1f s)", reads, Date().timeIntervalSince(start), slowest))
    }

    private func waitForProbe(prefix: String, timeout: TimeInterval, what: String, file: StaticString = #filePath, line: UInt = #line) {
        let (ok, label, timing) = poll(probe, timeout: timeout) { $0.hasPrefix(prefix + " ") }
        XCTAssertTrue(ok, "\(what): probe says \(label)\(timing)", file: file, line: line)
    }

    private var probe: XCUIElement { app.descendants(matching: .any)["reader.anchorCheck"] }

    /// The posture switches sit at the top of the page, where the controls' bar lies when it is up: with it up, a
    /// switch's tap went to the page beneath (main run 47153574164). A tap mid-page puts the controls down.
    private func putControlsDown(file: StaticString = #filePath, line: UInt = #line) {
        let close = app.descendants(matching: .any)["reader.close"]
        guard close.exists else { return }
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let (down, _, timing) = poll(close, value: true, timeout: 10) { _ in !close.exists }
        XCTAssertTrue(down, "the controls go down before a posture switch\(timing)", file: file, line: line)
    }

    /// The layout the reader is showing, whatever the device's own posture.
    private func expectPosture(_ posture: String, file: StaticString = #filePath, line: UInt = #line) {
        let (ok, label, timing) = poll(app.descendants(matching: .any)["reader.posture"], timeout: 20) { $0 == posture }
        XCTAssertTrue(ok, "posture: probe says \(label), wanted \(posture)\(timing)", file: file, line: line)
    }

    /// The probe reads "<state> <reflow number>". Returns the reflow number now on screen.
    private func reflowNumber() -> Int {
        Int(probe.label.split(separator: " ").last ?? "") ?? 0
    }

    /// Runs `action`, then waits for the reflows it causes to settle and checks the anchor is on screen.
    private func expectAnchorKept(_ what: String, file: StaticString = #filePath, line: UInt = #line, after action: () -> Void) {
        let before = reflowNumber()
        action()
        // Counted in reads of the probe, not seconds: on a starved runner one read took 22 s, so a 40 s
        // deadline saw a reflow twice and called it stuck (main at 379fda7, "settling 2").
        // Done once the new reflow's verdict has read the same 5 times in a row (2 s of 0.5 s beats).
        var last = ""
        var same = 0
        // A backstop, not the verdict: a runner that slow is broken, whatever the probe says.
        let cap = Date().addingTimeInterval(600)
        for _ in 0..<80 where Date() < cap {
            let label = probe.label
            if label != last { last = label; same = 0 } else { same += 1 }
            let n = Int(label.split(separator: " ").last ?? "") ?? 0
            if n > before, !label.hasPrefix("settling"), same >= 4 { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(last.hasPrefix("anchor-visible"), "\(what): probe says \(last) (was reflow \(before)) — \(probe.value as? String ?? "")", file: file, line: line)
    }

    /// Posture changes on a screen where a reader can see them. A folded Duo's 466 pt cover screen can
    /// never show a spread (`ReaderLayout.minimumSpreadWidth` is 700), and forcing one there, two
    /// 233 pt pages, failed most runs on a layout no reader reaches. The real hinge (folded cover to
    /// the 951 pt inner screen and back) is judged by the Real unfold workflow on every reader change.
    /// An upright screen never lays out a spread, forced or not (gatefold#303), so the iPad walks them on
    /// its side.
    func testEveryPostureKeepsThePlace() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch()
        let size = app.windows.firstMatch.frame.size
        try XCTSkipIf(size.width < 700 || size.width <= size.height,
                      "a \(Int(size.width)) x \(Int(size.height)) pt screen can't show a spread; the Real unfold workflow moves the Duo's hinge")
        for posture in ["spread", "tabletop", "single", "spread", "single"] {
            putControlsDown()
            expectAnchorKept("into \(posture)") { app.buttons["debug.posture.\(posture)"].tap() }
            expectPosture(posture)
        }
    }

    /// The launch's turn and the posture switches need the open's cover gone. The page's first place ("ready" on
    /// `reader.anchorCheck`) can be taken seconds before the cover lifts: on main run 47153574164 the launch jump held
    /// the cover 7 s past it, the launch's turn tap landed on the cover and brought up the controls, and a posture
    /// switch's tap later went to the page beneath them. The cover is held here, 40 s past the first place, so a test
    /// that reads "ready" always does so under the cover (CI's launch alone can take 30 s before the first read).
    func testAPostureWalkAfterACoverThatLiftsLateStillSwitches() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch(["-GatefoldHoldOpeningCover", "40"])
        let size = app.windows.firstMatch.frame.size
        try XCTSkipIf(size.width < 700 || size.width <= size.height,
                      "a \(Int(size.width)) x \(Int(size.height)) pt screen can't show a spread")
        XCTAssertFalse(app.descendants(matching: .any)["reader.close"].exists,
                       "the launch's turn tap reached the page, not the opening cover: the controls are down")
        for posture in ["spread", "tabletop", "single"] {
            putControlsDown()
            app.buttons["debug.posture.\(posture)"].tap()
            expectPosture(posture)
        }
    }

    func testRotationKeepsThePlace() throws {
        launch()
        let before = app.windows.firstMatch.frame.size
        let reflows = reflowNumber()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        if app.windows.firstMatch.frame.size == before && reflowNumber() == reflows {
            throw XCTSkip("This display does not rotate (the folded Duo's cover screen is portrait only)")
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        expectAnchorKept("rotate to landscape") { XCUIDevice.shared.orientation = .landscapeLeft }
        expectAnchorKept("rotate back to portrait") { XCUIDevice.shared.orientation = .portrait }
    }

    /// gatefold#686: on a starved Duo a text-size change's restore spent its budget with every jump on the page before
    /// his, and the cover lifted there, his words off screen. Here every jump of the restore lands a page short
    /// (`-GatefoldRestoreLandsShort`); once its budget is spent, his words are gone back to where they are now.
    func testATextSizeChangeWhoseRestoreLandsShortKeepsThePlace() {
        launch(["-GatefoldRestoreLandsShort", "YES"])
        let centre = app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for _ in 0..<3 where !app.buttons["reader.appearance"].exists {
            centre.tap()
            _ = app.buttons["reader.appearance"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.buttons["reader.appearance"].exists)
        app.buttons["reader.appearance"].tap()
        let larger = app.buttons["appearance.larger"]
        XCTAssertTrue(larger.waitForExistence(timeout: 10))
        expectAnchorKept("larger text, its restore landing short") { larger.tap() }
    }

    func testFontChangeKeepsThePlace() {
        // Your Page opens after the turn that makes the place his: opened at launch, the turn's tap in
        // the page's margin would close it (a tap outside a panel closes it and turns nothing).
        launch()
        // A centre tap shows the controls; one that lands before the page takes taps is tried again.
        let centre = app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for _ in 0..<3 where !app.buttons["reader.appearance"].exists {
            centre.tap()
            _ = app.buttons["reader.appearance"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.buttons["reader.appearance"].exists)
        app.buttons["reader.appearance"].tap()
        let larger = app.buttons["appearance.larger"]
        XCTAssertTrue(larger.waitForExistence(timeout: 10))
        expectAnchorKept("larger text") { larger.tap() }
        expectAnchorKept("much larger text") {
            larger.tap()
            larger.tap()
        }
        expectAnchorKept("smaller text") { app.buttons["appearance.smaller"].tap() }
    }

    /// Taps an element once its frame is usable. Asked of a deck still laying out after a resize, `tap()` can read an
    /// infinite activation point and abort with "point.x != INFINITY" (run 44677657545, which was red on main for it).
    private func tapSettled(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.frame
        for _ in 0..<50 {
            if let f = HitCheck.frame(of: element), let usable = HitCheck.usable(f, within: window) {
                HitCheck.tap(usable, in: app)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("\(element) never had a usable frame to tap", file: file, line: line)
    }

    func testTabletopDeckTurnsAndResizes() {
        launch()
        expectAnchorKept("into tabletop") { app.buttons["debug.posture.tabletop"].tap() }
        expectPosture("tabletop")
        // The deck comes up with the rest of the controls (a tap on the page), never stands over the page by itself.
        let larger = app.buttons["deck.larger"]
        let centre = app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        for _ in 0..<3 where !larger.exists {
            centre.tap()
            _ = larger.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(larger.waitForExistence(timeout: 10))
        expectAnchorKept("tabletop, larger text") { tapSettled(larger) }
        tapSettled(app.buttons["deck.next"])
        tapSettled(app.buttons["deck.previous"])
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].exists)
    }

    /// Every control in the top bar does its own job, wherever the camera sits (on the folded Duo's
    /// cover screen Bookmark moves beside Close, clear of the camera and status column).
    func testBookmarkInTheTopBarBookmarks() {
        launch()
        let page = app.descendants(matching: .any)["reader.page"]
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let bookmark = app.buttons["reader.bookmark"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        XCTAssertTrue(bookmark.isHittable)
        bookmark.tap()
        let marked = NSPredicate(format: "value == %@", "Bookmarked")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: marked, evaluatedWith: bookmark)], timeout: 5), .completed,
                       "tapping the top bar's bookmark bookmarks the page")
        XCTAssertEqual(bookmark.label, "Remove Bookmark")
    }
}

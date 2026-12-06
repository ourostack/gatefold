import XCTest

/// He turns a few pages and leaves at once, and iOS ends Gatefold before the write of his last turn has
/// landed (gatefold#301: build 25's review reopened pages before where he left). The reopen chains linger
/// before leaving, so their writes always land first. Here the write under way is held for good
/// (`-GatefoldHoldTurnWrites`), so the reopen shows only what leaving itself kept. Judged by the place
/// Readium names (file and progression in it), in reads, never in seconds.
@MainActor
final class QuickLeaveUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldNoLatency", "YES"]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// A probe's value, or nil while the probe isn't there: reading `value` on a missing element fails the test at once,
    /// and on a cold, slow runner the reader can still be coming up when a read starts (ReaderReads.ready; main run
    /// 46176287643, RotationRepro, "Failed to get matching snapshot" for reader.pageReady at 37 s).
    private func probe(_ id: String) -> String? { let e = el(id); return e.exists ? e.value as? String : nil }

    private var words: String { probe("reader.visibleText") ?? "" }
    /// The page Readium last reported, as "file@progression": set as the report arrives, before any write.
    private var shown: String { (el("reader.shownPlace").value as? String) ?? "" }

    /// Reads of the app until `done`, each at least 0.2 s apart (a starved runner makes reads slower, not
    /// fewer). The hang guard ends it only on a runner that has stopped answering.
    private func reads(_ limit: Int, hangGuard: TimeInterval = 900, until done: () -> Bool) -> Bool {
        let hung = Date().addingTimeInterval(hangGuard)
        for _ in 0..<limit {
            if done() { return true }
            if Date() > hung { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return done()
    }

    /// The page's words once they have stopped changing for 2.5 s. (Not after a held turn: the words probe
    /// follows each write; the turns are read by the place Readium names.)
    private func settle(_ timeout: TimeInterval = 90) -> String {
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

    /// Three turns, Home as soon as the last one has reached its page, and iOS ends Gatefold: the reopen is
    /// on the page of his last turn. On iPad and Duo alike.
    func testTurnsThenAQuickLeaveReopenOnTheLastTurnsPage() {
        app.launchArguments = base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldHoldTurnWrites", "YES",
                                      "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book opened")
        XCTAssertFalse(settle(120).isEmpty, "the page never came up")
        XCTAssertTrue(reads(300) { probe("reader.pageReady") == "1" }, "the page never became ready for a turn")
        let opened = shown
        var last = opened
        for turn in 1...3 {
            let before = shown
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            XCTAssertTrue(reads(75) { let now = shown; return !now.isEmpty && now != before },
                          "turn \(turn) never reached its page (still \(before))")
            last = shown
        }
        XCTAssertNotEqual(last, opened, "the turns never moved the page")
        print("QUICKLEAVE opened \(opened) last turn \(last)")
        // He leaves at once: no wait for his words or for the write.
        XCUIDevice.shared.press(.home)
        // A Duo simulator up for a day can miss the Home press (ReopenLandingUITests).
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        app.quit()
        // The reopen meets CI's starved iPad (gatefold#310): the page answers no script for 400 looks (at least 20 s),
        // past the cover's own 11.5 s, and a place with no words opens on its file's first page.
        app.launchArguments = base + ["-GatefoldReopenOnChapterStart", "YES", "-GatefoldStallOpenScripts", "400"]
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book reopened")
        XCTAssertFalse(settle(120).isEmpty, "the reopened page never came up")
        // Judged as the cover lifts: the page itself is on his last turn's page. His saved place offered and taken,
        // or put right after the page showed, is not a landing (gatefold#310).
        XCTAssertTrue(reads(1200) { probe("reader.pageReady") == "1" }, "the reopened page never showed")
        let landed = reads(4) { shown == last }
        if app.buttons["banner.jump"].exists { print("QUICKLEAVE reopened \(shown) with his saved place offered") }
        print("QUICKLEAVE reopened \(shown)")
        XCTAssertTrue(landed, "the reopen is on \(shown), not the page of his last turn (\(last)); opened at \(opened)")
    }

    /// He turns a page and leaves while the turn is still landing, and Readium never heard where the turn took the page
    /// (gatefold#866: App run 46635087840's leave saved Readium's place, the page before the one his last turn showed).
    /// `-GatefoldHoldTapTurnLanding` holds the landing 8 s with the page beneath on screen, `-GatefoldLoseTurnReport` keeps
    /// Readium on the page he turned from, and the turn's own write is held for good: leaving itself must keep the page
    /// shown. Judged by the place the reopen names: past the opened page in its file, never the opened page again.
    func testAQuickLeaveWhileATurnLandsReopensOnItsPage() {
        app.launchArguments = base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldHoldTurnWrites", "YES",
                                      "-GatefoldHoldTapTurnLanding", "8", "-GatefoldLoseTurnReport", "YES",
                                      "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book opened")
        XCTAssertFalse(settle(120).isEmpty, "the page never came up")
        XCTAssertTrue(reads(300) { probe("reader.pageReady") == "1" }, "the page never became ready for a turn")
        let opened = shown
        let (file, at) = place(opened)
        XCTAssertFalse(file.isEmpty, "the opened page names no place (\(opened))")
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        // Within the 8 s hold: the page beneath is on screen, the leaf not yet landed. Readium still names the opened page.
        _ = reads(10) { false }
        print("QUICKLEAVE held opened \(opened), Readium names \(shown) as he leaves")
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        app.quit()
        app.launchArguments = base
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book reopened")
        XCTAssertFalse(settle(120).isEmpty, "the reopened page never came up")
        XCTAssertTrue(reads(1200) { probe("reader.pageReady") == "1" }, "the reopened page never showed")
        let past = reads(20) { let (f, p) = self.place(self.shown); return f == file && p > at + 0.001 }
        print("QUICKLEAVE held reopened \(shown)")
        XCTAssertTrue(past, "the reopen is on \(shown), not past the opened page (\(opened)): the leave kept the page he turned from")
    }

    /// He leaves the app with his book open and comes straight back: leaving reflows none of his book. In the background
    /// iOS lays the app out for the app switcher's pictures, in dark appearance and, on a phone or a Duo, at the other
    /// orientation too. The folded Duo's reader followed it into a spread and back: two posture reflows and two resizes
    /// on main while he left, and main held 1.1 to 2 s (probe run 47620339567). A picture of the page as he left it is
    /// all the switcher needs. Judged by the reader's count of reflows before he left and once he is back.
    func testLeavingTheAppReflowsNothing() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad's switcher pictures keep its size (probe run 47620339567)")
        app.launchArguments = base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                      "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book opened")
        XCTAssertTrue(reads(1200) { probe("reader.pageReady") == "1" }, "the page never showed")
        XCTAssertFalse(settle(120).isEmpty, "the page never came up")
        let before = reflows
        XCUIDevice.shared.press(.home)
        // A Duo simulator up for a day can miss the Home press (ReopenLandingUITests).
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "the app never left")
        // iOS takes the switcher's pictures within 2 s of the leave (probe run 47620339567); 5 s, in reads.
        _ = reads(25) { false }
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60), "the app never came back")
        XCTAssertTrue(reads(600) { probe("reader.pageReady") == "1" }, "the page never showed again")
        // A reflow the return began would show within 2 s.
        _ = reads(10) { false }
        let after = reflows
        print("QUICKLEAVE reflows before leaving \(before), once back \(after)")
        XCTAssertEqual(after, before, "leaving the app and coming back reflowed his book \(after - before) times")
    }

    /// The system turns dark while he is away (Automatic appearance at sunset), and his page matches the system, as it
    /// does unless he turns that off: back in the app, the page is dark in the first screenshot, never light for a
    /// moment first. Holding the book still for the switcher's pictures (`testLeavingTheAppReflowsNothing`) mustn't
    /// leave it in the appearance he left in. Judged by the screen's median brightness.
    func testBackAfterTheSystemTurnedDarkThePageIsDarkAtOnce() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the appearance is the scene's alike on both; the Duo's run checks it")
        // The page matches the system, as it does until he picks a theme: back after the system turned dark it's dark.
        let (before, shots) = backAfterTheSystemTurnedDark(extra: [])
        print("QUICKLEAVE brightness before leaving \(before), back after the system turned dark \(shots)")
        XCTAssertLessThan(shots[0], 0.4, "the first screenshot back shows the page light (\(shots)) though the system turned dark")
        XCTAssertTrue(shots.allSatisfy { $0 < 0.4 }, "the page went light again after coming back dark (\(shots))")
    }

    func testBackAfterTheSystemTurnedDarkAThemeHePickedStaysPut() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the appearance is the scene's alike on both; the Duo's run checks it")
        // Linen, picked by him (which turns matching the system off): the system turning dark leaves it as it is.
        let (before, shots) = backAfterTheSystemTurnedDark(extra: ["-GatefoldTheme", "vellum"])
        print("QUICKLEAVE picked Linen: brightness before leaving \(before), back after the system turned dark \(shots)")
        XCTAssertTrue(shots.allSatisfy { $0 > 0.6 }, "the page he picked Linen for went dark with the system (\(shots))")
    }

    func testTheSystemTurningDarkWhileHeReadsDarkensThePage() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the appearance is the scene's alike on both; the Duo's run checks it")
        // Dark Mode turned on from Control Center with his book open: a page matching the system follows it.
        XCUIDevice.shared.appearance = .light
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        app.launchArguments = base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                      "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book opened")
        XCTAssertTrue(reads(1200) { probe("reader.pageReady") == "1" }, "the page never showed")
        XCTAssertFalse(settle(120).isEmpty, "the page never came up")
        let before = Self.brightness(XCUIScreen.main.screenshot().image)
        XCUIDevice.shared.appearance = .dark
        var after = before
        let dark = reads(15) { after = Self.brightness(XCUIScreen.main.screenshot().image); return after < 0.4 }
        print("QUICKLEAVE reading when the system turned dark: brightness \(before), then \(after)")
        XCTAssertTrue(dark, "the page stayed light (\(before), then \(after)) for 3 s after the system turned dark")
    }

    /// Opens the book with the system light, leaves, turns the system dark while away and comes back: the page's
    /// brightness before leaving, then eight screenshots a quarter of a second apart from the moment it's back.
    private func backAfterTheSystemTurnedDark(extra: [String]) -> (Double, [Double]) {
        XCUIDevice.shared.appearance = .light
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        app.launchArguments = base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                      "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"] + extra
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book opened")
        XCTAssertTrue(reads(1200) { probe("reader.pageReady") == "1" }, "the page never showed")
        XCTAssertFalse(settle(120).isEmpty, "the page never came up")
        let leaving = XCUIScreen.main.screenshot()
        keep(leaving, "before leaving")
        let before = Self.brightness(leaving.image)
        XCTAssertGreaterThan(before, 0.6, "the page wasn't light before he left (\(before))")
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10), "the app never left")
        // The switcher's pictures are taken within 2 s of the leave (probe run 47620339567); then the system turns dark.
        _ = reads(15) { false }
        XCUIDevice.shared.appearance = .dark
        _ = reads(5) { false }
        let home = XCUIScreen.main.screenshot()
        keep(home, "home after the system turned dark")
        print("QUICKLEAVE the system's appearance now \(XCUIDevice.shared.appearance.rawValue), the home screen's brightness \(Self.brightness(home.image))")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60), "the app never came back")
        var shots: [Double] = []
        for i in 0..<8 {
            let shot = XCUIScreen.main.screenshot()
            if i == 0 { keep(shot, "first screenshot back") }
            shots.append(Self.brightness(shot.image))
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return (before, shots)
    }

    /// The screenshot, kept in the run's results, for the pull request's proof.
    private func keep(_ shot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The median brightness of the screen's middle (half its width and height), 0 black to 1 white, over a
    /// 32 by 32 grid of its pixels: the page there, and the page's own picture while the system zooms the app back.
    private static func brightness(_ image: UIImage) -> Double {
        guard let whole = image.cgImage,
              let cg = whole.cropping(to: CGRect(x: whole.width / 4, y: whole.height / 4, width: whole.width / 2, height: whole.height / 2))
        else { return -1 }
        let w = 32, h = 32
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.interpolationQuality = .none
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let lumas = stride(from: 0, to: px.count, by: 4).map {
            (0.2126 * Double(px[$0]) + 0.7152 * Double(px[$0 + 1]) + 0.0722 * Double(px[$0 + 2])) / 255
        }.sorted()
        return lumas[lumas.count / 2]
    }

    /// The reader's reflows so far: the number its reflow probe begins with, 0 before the first.
    private var reflows: Int { Int((probe("reader.reflow") ?? "").prefix { $0.isNumber }) ?? 0 }

    /// "file@progression" as its file and progression, ("", -1) when it isn't one.
    private func place(_ tag: String) -> (String, Double) {
        let parts = tag.split(separator: "@")
        guard parts.count == 2, let p = Double(parts[1]) else { return ("", -1) }
        return (String(parts[0]), p)
    }

    /// He leaves while a reopen's cover is still held for his place (gatefold#310), after the 12 s reflow watchdog
    /// has shown the page beneath it as it is: he never saw that page, so the reopen after keeps his saved place
    /// (gatefold#366). On the iPad's side the reopen begins a rotation's reflow, whose restore waits on the page's
    /// scripts, held here for 800 looks (at least 40 s): the watchdog fires at 12 s, inside the cover's 900-look hold.
    func testALeaveUnderTheReopensCoverAfterTheWatchdogKeepsHisPlace() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the reopen's rotation reflow is the iPad's")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        // His place, saved bare as a quick leave keeps it: a place with no words, so the stalled reopen opens on its
        // file's first page, a page he never chose.
        app.launchArguments = base + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldHoldTurnWrites", "YES",
                                      "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book opened")
        XCTAssertTrue(reads(1200) { probe("reader.pageReady") == "1" }, "the page never became ready for a turn")
        for turn in 1...3 {
            let before = shown
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            XCTAssertTrue(reads(75) { let now = shown; return !now.isEmpty && now != before },
                          "turn \(turn) never reached its page (still \(before))")
        }
        leave()
        app.launchArguments = base + ["-GatefoldReopenOnChapterStart", "YES", "-GatefoldStallOpenScripts", "800"]
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book reopened")
        let saved = (el("reader.savedPlace").value as? String) ?? ""
        XCTAssertFalse(saved.isEmpty, "the reopen had a saved place")
        let watchdog = el("reader.shownUnsettled")
        XCTAssertTrue(reads(600) { ((watchdog.value as? String).flatMap(Int.init) ?? 0) > 0 },
                      "the watchdog never showed the page under the reopen's cover")
        // The case itself: the cover still up as the watchdog fires. A cover already lifted is another case.
        XCTAssertEqual(el("reader.pageReady").value as? String, "0", "the cover lifted before the watchdog fired")
        leave()
        app.launchArguments = base
        app.relaunch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 120), "the book reopened again")
        let kept = (el("reader.savedPlace").value as? String) ?? ""
        print("QUICKLEAVE under the cover: saved \(saved) kept \(kept)")
        XCTAssertEqual(kept, saved, "a leave under the reopen's cover kept a page he never saw")
    }

    /// Home, then iOS ends Gatefold: no wait for any write.
    private func leave() {
        XCUIDevice.shared.press(.home)
        // A Duo simulator up for a day can miss the Home press (ReopenLandingUITests).
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        app.quit()
    }
}

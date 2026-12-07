import UIKit
import XCTest

/// Quiet words read (WCAG AA): every word in the reader's panels and on the shelf reads at 4.5:1 or better against
/// what is behind it, or 3:1 for large text, in every reading theme and in light and dark. Each screen is measured in
/// its screenshot (`WordContrast`), because a panel's quiet grey is drawn over glass, and then audited for contrast
/// by XCTest. Every reading is printed (`QUIETWORDS`) and each screen kept as proof, so a new quiet style that reads
/// too faint fails here by name.
@MainActor
final class QuietWordsReadUITests: XCTestCase {
    private var app: XCUIApplication!
    private var readings: [WordContrast.Reading] = []

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
    }

    func testDaylight() { readerPanels("daylight") }
    func testLinen() { readerPanels("vellum") }
    func testFog() { readerPanels("fog") }
    func testSage() { readerPanels("sage") }
    func testDusk() { readerPanels("dusk") }
    func testMidnight() { readerPanels("midnight") }
    func testShelfLight() { shelf(dark: false) }
    func testShelfDark() { shelf(dark: true) }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    @discardableResult
    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 1...reads {
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func launch(_ extra: [String]) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldNoLatency", "YES",
        ] + extra
        app.launch()
    }

    private func readerPanels(_ theme: String) {
        launch(["-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.27", "-GatefoldTheme", theme])
        _ = ReaderReads.settle(app, "the opened page") { print("QUIETWORDS \($0)") }

        // The controls, with the page bookmarked so Bookmarks lists it.
        let contents = el("reader.contents")
        for _ in 0..<4 where !contents.exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            readsUntil(reads: 10) { contents.exists }
        }
        XCTAssertTrue(contents.exists, "\(theme): the controls are up")
        let bookmark = el("reader.bookmark")
        if bookmark.exists, bookmark.value as? String != "Bookmarked" { bookmark.tap() }
        // The controls are pictures (Search, Contents, Your Page), so only the audit has anything to say of them.
        measure("\(theme) controls", panel: nil, expectsWords: false)

        // Your Page.
        el("reader.appearance").tap()
        if readsUntil(reads: 30, { el("appearance.close").isHittable }) {
            settleSheet()
            measure("\(theme) your-page", panel: "appearance.close")
            el("appearance.close").tap()
            readsUntil(reads: 30) { !el("appearance.close").exists }
        } else { XCTFail("\(theme): Your Page opened") }

        // Contents, Bookmarks and Highlights.
        for _ in 0..<4 where !contents.isHittable {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            readsUntil(reads: 10) { contents.isHittable }
        }
        contents.tap()
        if readsUntil(reads: 30, { el("contents.close").isHittable }) {
            settleSheet()
            measure("\(theme) contents", panel: "contents.close")
            for tab in ["Bookmarks", "Highlights"] {
                let button = app.buttons[tab].firstMatch
                button.tap()
                readsUntil(reads: 15) { button.isSelected }
                if tab == "Highlights" { readsUntil(reads: 150) { app.buttons["highlights.row"].firstMatch.exists } }
                settleSheet()
                measure("\(theme) \(tab.lowercased())", panel: "contents.close")
            }
            el("contents.close").tap()
            readsUntil(reads: 30) { !el("contents.close").exists }
        } else { XCTFail("\(theme): Contents opened") }

        // Search, empty and with results.
        for _ in 0..<4 where !el("reader.search").isHittable {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            readsUntil(reads: 10) { el("reader.search").isHittable }
        }
        el("reader.search").tap()
        let field = app.searchFields.firstMatch
        if readsUntil(reads: 50, { field.exists && el("search.close").isHittable }) {
            settleSheet()
            measure("\(theme) search", panel: "search.close")
            field.tap()
            field.typeText("Darcy\n")
            readsUntil(reads: 300) { app.buttons.matching(identifier: "search.result").firstMatch.exists }
            readsUntil(reads: 25) { app.keyboards.count == 0 }
            settleSheet()
            measure("\(theme) search-results", panel: "search.close")
        } else { XCTFail("\(theme): Search opened") }

        judge()
    }

    private func shelf(dark: Bool) {
        launch(["-GatefoldInterfaceStyle", dark ? "dark" : "light"])
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 60), "the shelf")
        readsUntil(reads: 150) { el("library.syncHealth").exists }
        // The shelf as he reads it, once launch is over: every book behind it has its page up and our own launch work
        // is done. Until then those pages load in their own processes, flat out, and the audit could not finish its
        // walk of the shelf (the dark shelf, run 47740888622: "Audit failed to complete in time").
        let warm = el("library.warmReady")
        let warmed = readsUntil(reads: 300) {
            let parts = ((warm.value as? String) ?? "").components(separatedBy: " of ").compactMap { Int($0) }
            return parts.count == 2 && parts[1] > 0 && parts[0] == parts[1]
        }
        let launched = readsUntil(reads: 150) { el("launch.ownWork").exists }
        print("QUIETWORDS shelf settled: pages behind \(warm.value as? String ?? "none") (\(warmed)), launch work over \(launched)")
        settleSheet()
        measure(dark ? "shelf dark" : "shelf light", panel: nil)
        judge()
    }

    /// A sheet's arrival and its glass settle within a second; the measure needs its final colours.
    private func settleSheet() { RunLoop.current.run(until: Date().addingTimeInterval(1.5)) }

    /// Measures every element of the panel holding `panel` (or the whole screen) in one screenshot, keeps the
    /// screenshot, and audits the screen's contrast. A screen with words must show the measure some.
    private func measure(_ screen: String, panel: String?, expectsWords: Bool = true) {
        guard let root = try? app.snapshot() else { XCTFail("\(screen): the app's tree"); return }
        let shot = XCUIScreen.main.screenshot()
        keep(shot, screen)
        guard let pixels = WordContrast.Pixels(shot, pointsWide: root.frame.width) else {
            XCTFail("\(screen): the screenshot's pixels"); return
        }
        let scope: XCUIElementSnapshot
        if let panel {
            guard let found = WordContrast.panel(holding: panel, in: root) else { XCTFail("\(screen): the panel"); return }
            scope = found
        } else {
            scope = root
        }
        let screenRect = root.frame
        let words = WordContrast.words(scope)
        // Only words wholly in view: not cut by the panel's edge or off it, and not under another word or the panel's
        // header (a row scrolled up under the header's tabs and Close is covered, not quiet).
        let visible = scope.frame.intersection(screenRect).insetBy(dx: -1, dy: -1)
        // A panel's header ends at the bottom of its Close; a list's row whose top is above that has scrolled under it.
        let headerEnds = panel.flatMap { find($0, in: scope)?.frame.maxY }
        var unseen: [CGRect] = []
        var measured: [WordContrast.Reading] = []
        for (i, (leaf, inList)) in words.enumerated() {
            let overWord = words.indices.contains { j in
                j != i && leaf.frame.intersection(words[j].word.frame).width > 2
                    && leaf.frame.intersection(words[j].word.frame).height > 2
            }
            let underHeader = inList && headerEnds.map { leaf.frame.minY < $0 } ?? false
            if !visible.contains(leaf.frame) || overWord || underHeader {
                unseen.append(leaf.frame)
                if visible.contains(leaf.frame), underHeader {
                    print("QUIETWORDS under \(screen) | \(WordContrast.name(leaf)) \(leaf.frame) | under the header, "
                        + "which ends at \(headerEnds ?? 0)")
                }
                continue
            }
            let field = WordContrast.fields.contains(leaf.elementType)
            guard leaf.frame.width >= 4, leaf.frame.height >= 4,
                  let reading = WordContrast.read(
                      pixels, rect: field ? WordContrast.inside(field: leaf) : leaf.frame,
                      skip: field ? WordContrast.drawings(in: leaf) : [],
                      screen: screen, element: WordContrast.name(leaf), frame: leaf.frame)
            else { continue }
            measured.append(reading)
            print("QUIETWORDS \(reading.passes ? "ok  " : "LOW ") \(reading.line)")
        }
        readings += measured
        print("QUIETWORDS \(screen): \(measured.count) elements with words, panel \(scope.frame)")
        if expectsWords { XCTAssertGreaterThan(measured.count, 0, "\(screen): the measure found words") }
        audit(screen, visible: visible, unseen: unseen, measured: measured)
    }

    /// XCTest's own contrast audit of the screen, every issue printed. It judges what the measure would: not a word out
    /// of view or covered (it audits rows scrolled off the panel too), nor a UI test's probe, a label a point or two
    /// across that nobody sees. Where the audit and the screenshot disagree about a word the measure read, the
    /// screenshot's reading stands, printed beside the audit's: the audit says "Contrast failed" of words the
    /// screenshot reads at 8:1 (Midnight's Contents page numbers) and 19:1 (a black chapter title), while its "nearly
    /// passed" agrees with the screenshot wherever both read a word. An issue on anything the measure didn't read fails.
    private func audit(_ screen: String, visible: CGRect, unseen: [CGRect], measured: [WordContrast.Reading]) {
        func same(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
        }
        do {
            try app.performAccessibilityAudit(for: .contrast) { issue in
                let frame = issue.element?.frame
                let inView = frame.map { f in
                    f.width >= 4 && f.height >= 4 && visible.contains(f) && !unseen.contains { same($0, f) }
                } ?? true
                let reading = frame.flatMap { f in measured.first { same($0.frame, f) } }
                let judged = inView && !(reading?.passes ?? false)
                let verdict = !inView ? "out of view"
                    : reading.map { String(format: "%@ (the screenshot reads %.2f:1, needs %.1f)",
                                           $0.passes ? "overruled" : "judged", $0.ratio, $0.needed) } ?? "judged"
                let where_ = issue.element.map { "\($0.elementType.rawValue) \($0.identifier) '\($0.label)' \($0.frame)" }
                print("QUIETWORDS audit \(screen): \(verdict) \(issue.compactDescription) on "
                    + "\(where_ ?? "an unnamed element"): \(issue.detailedDescription)")
                return !judged
            }
        } catch {
            XCTFail("\(screen): the contrast audit found an issue: \(error)")
        }
    }

    private func find(_ id: String, in node: XCUIElementSnapshot) -> XCUIElementSnapshot? {
        if node.identifier == id { return node }
        for child in node.children { if let found = find(id, in: child) { return found } }
        return nil
    }

    private func judge() {
        let low = readings.filter { !$0.passes }
        XCTAssertTrue(low.isEmpty, "words read too faint:\n" + low.map(\.line).joined(separator: "\n"))
    }

    private func keep(_ shot: XCUIScreenshot, _ screen: String) {
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"],
              let jpeg = shot.image.jpegData(compressionQuality: 0.85) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? jpeg.write(to: URL(fileURLWithPath: dir).appendingPathComponent(
            "quiet-\(screen.replacingOccurrences(of: " ", with: "-")).jpg"))
    }
}

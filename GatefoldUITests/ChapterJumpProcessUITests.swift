import UIKit
import XCTest

/// A Contents jump to another chapter loads that chapter in the web view the old chapter was in, so its page process is
/// already running. With a new web view for each chapter, the chapter waited on a cold page process before it was even
/// asked for: on the iPad simulator, 0.9 to 1 s to launch it and 2.9 to 4.9 s more, and the jump arrived 4.5 to 7.9 s
/// after it began (run 46342268336). Judged by which web view shows the page (`reader.pageWebView`), not by time; the
/// time is printed for the record. The web view is the one shown just before the tap: a reflow can replace the page's
/// navigator after the open, and with it the web view.
@MainActor
final class ChapterJumpProcessUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var webViewProbe: String { (el("reader.pageWebView").value as? String) ?? "" }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if done() { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads, false)
    }

    /// "<file> in web view <n>" split in two.
    private func parts(_ probe: String) -> (file: String, webView: String)? {
        let halves = probe.components(separatedBy: " in web view ")
        return halves.count == 2 ? (halves[0], halves[1]) : nil
    }

    func testAJumpToAnotherChapterKeepsItsWebView() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52",
        ]
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("CHAPTERJUMP \($0)") }
        let shown = readsUntil(reads: 60) { parts(webViewProbe) != nil }
        XCTAssertTrue(shown.ok, "the page said which web view shows it\(shown.hung ? " (hang guard)" : "")")
        print("CHAPTERJUMP opened on \(webViewProbe)")

        for jump in 1...2 {
            for _ in 0..<4 where !app.buttons["reader.contents"].exists {
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                _ = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
            }
            XCTAssertTrue(app.buttons["reader.contents"].exists, "the controls came up for jump \(jump)")
            app.buttons["reader.contents"].tap()
            let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
            let up = readsUntil(reads: 60) { rows.firstMatch.exists }
            XCTAssertTrue(up.ok, "Contents opened for jump \(jump)\(up.hung ? " (hang guard)" : "")")
            let window = app.windows.firstMatch.frame
            // A row well inside the list, a few chapters from his: another file, never his own.
            let inView = rows.allElementsBoundByIndex.filter { window.insetBy(dx: 0, dy: 120).contains($0.frame) }
            guard let row = jump == 1 ? inView.last : inView.first else { XCTFail("a chapter row in view for jump \(jump)"); return }
            let was = webViewProbe
            let tapped = Date()
            row.tap()
            let arrived = readsUntil(reads: 300) { webViewProbe != was && parts(webViewProbe)?.file != parts(was)?.file }
            let seconds = Date().timeIntervalSince(tapped)
            print("CHAPTERJUMP jump \(jump): \(was) -> \(webViewProbe), \(String(format: "%.1f", seconds)) s after the tap")
            XCTAssertTrue(arrived.ok, "jump \(jump) arrived in another chapter\(arrived.hung ? " (hang guard)" : "")")
            XCTAssertEqual(parts(webViewProbe)?.webView, parts(was)?.webView,
                           "jump \(jump) to \(parts(webViewProbe)?.file ?? "?") kept the web view of the chapter it left")
            _ = ReaderReads.settle(app, "jump \(jump)'s page") { print("CHAPTERJUMP \($0)") }
        }
    }

    /// A search jump within the chapter he reads puts up no veil, and the keys turn on after it, as after a search into
    /// another chapter, which keeps its veil. Ten search jumps inside the chapter on screen never laid the chapter out
    /// again (probe run 46685892098), yet each held the screen behind a veil for 1.0 to 1.5 s, most of it picturing the
    /// old page and the new. Opened at 0.27, inside h-4 (Chapters XVII-XVIII), searching "Wickham": 41 of its first 55
    /// results are in h-4. Keys are checked first after each jump, so a jump that leaves no one holding them shows as such.
    func testASearchWithinItsChapterShowsNoVeilAndTheKeysTurnOn() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.27", "-GatefoldForcePosture", "single",
        ]
        app.launch()
        let ready = readsUntil(reads: 600) { el("reader.pageReady").exists && (el("reader.pageReady").value as? String) == "1" }
        XCTAssertTrue(ready.ok, "the page came up\(ready.hung ? " (hang guard)" : "")")
        _ = ReaderReads.settle(app, "the opened page") { print("CHAPTERJUMP \($0)") }
        let chapter = shownFile()
        XCTAssertTrue(chapter.contains("h-4"), "opened in h-4, not \(chapter)")
        searchJump(inChapter: chapter, within: true, "a search within the chapter")
        // With no veil, what it hid must not show: every frame from the jump's start to 0.5 s after it is done shows
        // words, the chapter is never laid out again, no picture of the page comes back blank, and the page moves once,
        // from the old page to the new (`reader.jumpScreen`, `JumpScreen`).
        let screen = el("reader.jumpScreen")
        let judged = readsUntil(reads: 100) { (screen.value as? String ?? "").hasPrefix("jump ") }
        let shown = screen.value as? String ?? ""
        print("CHAPTERJUMP screen through the jump: \(shown)")
        XCTAssertTrue(judged.ok, "the screen through the jump was judged: \(shown)")
        XCTAssertTrue(shown.contains("clean yes"), "a search within the chapter showed what its veil hid: \(shown)")
        keyTurns(.rightArrow, "an arrow after a search within the chapter")
        keyTurns(.leftArrow, "an arrow back")
        XCTAssertEqual(el("reader.jumpVeiled").value as? String, "unveiled", "a search within the chapter on screen put up a veil")
        searchJump(inChapter: shownFile(), within: false, "a search into another chapter")
        keyTurns(.rightArrow, "an arrow after a search into another chapter")
        XCTAssertEqual(el("reader.jumpVeiled").value as? String, "veiled", "a search into another chapter put up no veil")
    }

    /// The file on screen, from the app's report (`reader.shownPlace`: "file@progression").
    private func shownFile() -> String {
        String(((el("reader.shownPlace").value as? String) ?? "").split(separator: "@").first ?? "")
    }

    /// The turns that have landed, from the app's report (`reader.turnPlacement`: "landed N …").
    private func landed() -> Int {
        let words = el("reader.turnPlacement").label.split(separator: " ")
        return words.first == "landed" && words.count > 1 ? Int(words[1]) ?? 0 : 0
    }

    /// Sends one key and waits for its turn to land and the page to settle: exactly one turn. A key that starts no turn
    /// fails within 300 reads; a turn under way gets as long as its own wait for the page beneath.
    private func keyTurns(_ key: XCUIKeyboardKey, _ what: String) {
        let before = landed()
        let turning = { (self.el("reader.turning").value as? String) == "1" }
        app.typeKey(key, modifierFlags: [])
        XCTAssertTrue(readsUntil(reads: 300) { landed() > before || turning() }.ok, "\(what): no turn began, landed \(landed()), had \(before)")
        XCTAssertTrue(readsUntil(reads: ReaderReads.turnLandReads) { landed() > before && !turning() }.ok, "\(what): landed \(landed()), had \(before)")
        _ = ReaderReads.settle(app, what) { print("CHAPTERJUMP \($0)") }
        XCTAssertEqual(landed(), before + 1, "\(what): one key, one turn")
    }

    /// Searches "Wickham" and jumps to a result in `chapter` (`within`), ten past its first there so the jump leaves
    /// the page, or to the first result in another file; waits for it to land on its match and the page to settle.
    private func searchJump(inChapter chapter: String, within: Bool, _ what: String) {
        let search = el("reader.search")
        for _ in 0..<4 where !search.exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 10) { search.exists }
        }
        XCTAssertTrue(search.exists, "\(what): the controls offer Search")
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "\(what): the search field is up")
        let results = app.buttons.matching(identifier: "search.result")
        if !readsUntil(reads: 20, { results.firstMatch.exists }).ok {
            field.tap()
            field.typeText("Wickham")
        }
        XCTAssertTrue(readsUntil(reads: 300) { results.firstMatch.exists }.ok, "\(what): search found Wickham")
        let inChapter = NSPredicate(format: "value CONTAINS %@", chapter)
        let target: XCUIElement
        if within {
            var first: Int?
            for _ in 0..<12 where first == nil {
                first = results.matching(inChapter).allElementsBoundByIndex
                    .compactMap { ($0.value as? String)?.split(separator: "#").last.flatMap { Int($0) } }.min()
                if first == nil { app.swipeUp() }
            }
            guard let first else { return XCTFail("\(what): a result in \(chapter)") }
            target = results.matching(NSPredicate(format: "value ENDSWITH %@", "\(chapter)#\(first + 10)")).firstMatch
        } else {
            target = results.matching(NSCompoundPredicate(notPredicateWithSubpredicate: inChapter)).firstMatch
        }
        let window = app.windows.firstMatch.frame
        var swipes = 0
        while !(target.exists && target.isHittable && window.contains(target.frame)), swipes < 14 {
            if target.exists, target.frame.minY < window.midY { app.swipeDown() } else { app.swipeUp() }
            swipes += 1
        }
        XCTAssertTrue(target.exists && target.isHittable, "\(what): the result is in view")
        target.tap()
        let landing = el("reader.jumpLanding")
        XCTAssertTrue(readsUntil(reads: 600) { (landing.value as? String ?? "").hasPrefix("search: ") }.ok,
                      "\(what): the jump landed and marked its match")
        XCTAssertEqual(landing.value as? String, "search: lifted on its page", "\(what): it landed on its match's page")
        _ = ReaderReads.settle(app, what) { print("CHAPTERJUMP \($0)") }
    }
}

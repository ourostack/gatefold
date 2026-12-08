import UIKit
import XCTest

/// A Contents jump to another chapter loads that chapter in a web view made before the jump, so its page process is
/// already running: the old chapter's, or the one kept ready beside it (ourostack/swift-toolkit#46), which may hold the
/// very chapter he jumps to. With a new web view for each chapter, the chapter waited on a cold page process before it
/// was even asked for: on the iPad simulator, 0.9 to 1 s to launch it and 2.9 to 4.9 s more, and the jump arrived 4.5
/// to 7.9 s after it began (run 46342268336). Judged by the web view showing the page (`reader.pageWebView`): numbered
/// no higher than the web views seen on the page or beside it before the tap (`reader.webViewsSeen`). Not by time; the
/// time is printed for the record.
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
    /// How long each of the page's chapter requests waited to reach the server, in ms, in order (`reader.requestWaits`).
    private var requestWaits: [Int] {
        ((el("reader.requestWaits").value as? String) ?? "").split(separator: ",").compactMap { Int($0) }
    }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { return (false, read, true) }
            if done() { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads, false)
    }

    /// "<file> in web view <n>, documents <k>" split in three.
    private func parts(_ probe: String) -> (file: String, webView: String, documents: Int)? {
        let halves = probe.components(separatedBy: " in web view ")
        let view = halves.count == 2 ? halves[1].components(separatedBy: ", documents ") : []
        guard view.count == 2, let documents = Int(view[1]) else { return nil }
        return (halves[0], view[0], documents)
    }

    /// How long a jump's chapter request, and the request of the chapter then kept beside it, may take to reach the
    /// server, in ms: guards on gatefold#94's gain, well under what each took before it. The goal is 150 (gatefold#1155).
    private static let jumpRequestBar = 800
    private static let besideRequestBar = 1000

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
            let seenBefore = Int((el("reader.webViewsSeen").value as? String) ?? "") ?? 0
            let waitsBefore = requestWaits.count
            let tapped = Date()
            row.tap()
            let arrived = readsUntil(reads: 300) { webViewProbe != was && parts(webViewProbe)?.file != parts(was)?.file }
            let seconds = Date().timeIntervalSince(tapped)
            print("CHAPTERJUMP jump \(jump): \(was) -> \(webViewProbe), \(String(format: "%.1f", seconds)) s after the tap")
            XCTAssertTrue(arrived.ok, "jump \(jump) arrived in another chapter\(arrived.hung ? " (hang guard)" : "")")
            // The web view kept ready beside his may hold the chapter he jumps to, its only document (Duo, run
            // 47859647557: h-8 to h-9 in web view 2, documents 1), so neither its number nor its documents tell.
            let landed = Int(parts(webViewProbe)?.webView ?? "") ?? .max
            XCTAssertLessThanOrEqual(landed, seenBefore,
                                     "jump \(jump) loaded in a web view made after the tap, \(seenBefore) seen before it: \(webViewProbe)")
            // A jump onto the chapter kept beside his lands in that web view, which already holds it: no request is made,
            // and the neighbours it needs are already loaded (Duo, probe run 47891351044: h-8 to h-9 in web view 2, no
            // request). A chapter's page shows only once its document is served, so a load's request has reached the
            // server by the time the jump arrives.
            guard requestWaits.count > waitsBefore else {
                print("CHAPTERJUMP jump \(jump): landed in the web view kept beside his, which held its chapter: no request")
                _ = ReaderReads.settle(app, "jump \(jump)'s page") { print("CHAPTERJUMP \($0)") }
                continue
            }
            // The jump's chapter request reaches the server soon: the web view it loads in waits for it in the window
            // (ourostack/swift-toolkit's WebViewPark). Out of the window, its page process lost its visibility, and the
            // request waited 591 to 972 ms, 3539 ms once (gatefold#94). With it, 164 to 745 ms on the iPad and 183 to 246
            // ms on the Duo (probe run 47891351044). These bars guard that gain; 150 ms is the goal (gatefold#1155).
            let wait = requestWaits[waitsBefore]
            print("CHAPTERJUMP jump \(jump): its request reached the server \(wait) ms after it was made; waits \(requestWaits)")
            XCTAssertLessThanOrEqual(wait, Self.jumpRequestBar, "jump \(jump)'s chapter request waited to reach the server (gatefold#94)")
            // So does the chapter then kept ready beside it: it loads in the web view of the one kept beside his old page.
            // In a web view of its own, it waited on a new page process, 4.4 to 7.1 s (run 47864659471); with it, 57 to
            // 359 ms (probe run 47891351044).
            let beside = readsUntil(reads: 100) { requestWaits.count > waitsBefore + 1 }
            let besideWait = beside.ok ? requestWaits[waitsBefore + 1] : nil
            print("CHAPTERJUMP jump \(jump): the chapter kept beside it reached the server \(besideWait.map { "\($0) ms" } ?? "never") after it was asked for")
            XCTAssertLessThanOrEqual(besideWait ?? .max, Self.besideRequestBar, "jump \(jump)'s chapter kept beside it waited to reach the server (gatefold#94)")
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
        // The page's web view held the keys as the sheet opened when the tap that brought up the controls gave them to
        // it; a tap no longer does (ourostack/swift-toolkit#36). Handed back to it as the sheet closed, it took them in
        // the middle of the jump, a WebKit round trip under main's hold. The reader takes them as the sheet closes and
        // keeps them: every key the page answers is the reader's own (`ReaderKeys`), and a long press, which selects
        // words, gives the page the keys itself.
        keysKeptByTheReader("a search within the chapter", pageHeldThem: false)
        keyTurns(.rightArrow, "an arrow after a search within the chapter")
        keyTurns(.leftArrow, "an arrow back")
        keyTurns(.space, "space after a search within the chapter")
        keyTurns(.space, "shift-space after a search within the chapter", modifiers: .shift)
        keyKeepsThePage("f", "command-F after a search within the chapter", modifiers: .command)
        XCTAssertEqual(el("reader.jumpVeiled").value as? String, "unveiled", "a search within the chapter on screen put up a veil")
        searchJump(inChapter: shownFile(), within: false, "a search into another chapter")
        keysKeptByTheReader("a search into another chapter", pageHeldThem: false)
        keyTurns(.rightArrow, "an arrow after a search into another chapter")
        XCTAssertEqual(el("reader.jumpVeiled").value as? String, "veiled", "a search into another chapter put up no veil")
        // A long press selects words, which gives the page the keys, and command-C copies them.
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).press(forDuration: 1.2)
        XCTAssertTrue(readsUntil(reads: 100) { app.menuItems["Highlight"].exists || app.buttons["Highlight"].exists }.ok,
                      "a long press after the search selected words")
        XCTAssertEqual(el("reader.keysHolder").value as? String, "page", "the long press gave the page the keys")
        let copies = el("reader.copies")
        let before = Int(copies.value as? String ?? "") ?? 0
        app.typeKey("c", modifierFlags: .command)
        XCTAssertTrue(readsUntil(reads: 25) { (Int(copies.value as? String ?? "") ?? 0) > before }.ok,
                      "command-C copied the selection: \(copies.value as? String ?? ""), had \(before)")
    }

    /// Who held the keys through a search jump: the page as its sheet opened (`pageHeldThem`: a tap no longer gives the page
    /// the keys, so only a long press before the search would have), the reader as it was done, and still the reader once its page has
    /// settled.
    private func keysKeptByTheReader(_ what: String, pageHeldThem: Bool) {
        let before = el("reader.keysBeforeSearch").value as? String ?? ""
        let atArrival = el("reader.keysAtArrival").value as? String ?? ""
        let now = el("reader.keysHolder").value as? String ?? ""
        print("CHAPTERJUMP keys, \(what): as the sheet opened \(before), as the jump was done \(atArrival), settled \(now)")
        if pageHeldThem { XCTAssertEqual(before, "page", "\(what): the page held the keys as the search sheet opened") }
        XCTAssertEqual(atArrival, "reader", "\(what): the reader held the keys through the jump, not the page")
        XCTAssertEqual(now, "reader", "\(what): the reader still holds the keys once the page has settled")
    }

    /// Sends one key and checks no turn follows it.
    private func keyKeepsThePage(_ key: String, _ what: String, modifiers: XCUIElement.KeyModifierFlags = []) {
        let before = landed()
        let turning = { (self.el("reader.turning").value as? String) == "1" }
        app.typeKey(key, modifierFlags: modifiers)
        XCTAssertFalse(readsUntil(reads: 30) { landed() > before || turning() }.ok, "\(what): the page stays")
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
    private func keyTurns(_ key: XCUIKeyboardKey, _ what: String, modifiers: XCUIElement.KeyModifierFlags = []) {
        let before = landed()
        let turning = { (self.el("reader.turning").value as? String) == "1" }
        app.typeKey(key, modifierFlags: modifiers)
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

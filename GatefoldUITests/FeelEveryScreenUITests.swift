import OuroFeel
import OuroFeelCore
import XCTest

/// Ouro Feel over every screen a reader meets, upright and on its side: no words and no control sit under the clock, a
/// bar or a floating button, and words are whole, keep a margin from the sides and are meant for people.
/// `.github/workflows/feel-phones.yml` runs it on every current iPhone, largest to smallest; `FeelReaderUITests` has the checks that need the reader's own rules, on the Duo.
///
/// Poopalz's screens ran under the clock and its tab rail on Ari's phone while its tests passed on another
/// (2026-12-22). One test per group of screens, so a red names where it is and one slow launch costs one group.
@MainActor
final class FeelEveryScreenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = true }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    private static let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldNoLatency", "YES"]
    private static let signedIn = base + ["-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES"]
    private static let book = signedIn + ["-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.12"]

    func testWelcomeAndSignIn() {
        launch(Self.base)
        guard shown("welcome.signIn", "the welcome") else { return }
        check("Welcome")
        el("welcome.signIn").tap()
        guard shown("signIn.email", "the sign-in") else { return }
        check("Sign in")
    }

    func testShelfAndAddingBooks() {
        launch(Self.signedIn)
        guard shown("library.grid", "the shelf") else { return }
        check("Shelf")
        for (item, sign, name) in [("library.import.appleBooks", "appleBooks.guide", "Books from Apple Books"),
                                   ("library.import.catalogs", "catalogs.add", "Catalogs")] {
            launch(Self.signedIn)
            guard shown("library.import", "the shelf's add button") else { continue }
            el("library.import").tap()
            guard shown(item, "the add menu's \(name)") else { continue }
            el(item).tap()
            guard shown(sign, name) else { continue }
            check(name)
        }
    }

    func testEmptyShelf() {
        launch(Self.signedIn + ["-GatefoldFakeScenario", "empty"])
        guard shown("library.empty", "the empty shelf") else { return }
        check("Empty shelf")
    }

    func testReading() {
        for (mode, name) in [("curl", "Reading, paged"), ("scroll", "Reading, scrolling")] {
            guard openBook(["-GatefoldPageTurn", mode]) else { continue }
            check(name, clock: false)
        }
    }

    func testReaderControls() {
        guard openBook(["-GatefoldPageTurn", "curl", "-GatefoldShowChrome", "YES", "-GatefoldLineFramesProbe", "YES"]),
              shown("reader.close", "the reader's controls") else { return }
        // Accessibility gives the chapter's other pages a place at this page's edge, under the buttons (iPhone 17e, run
        // 51339209438), so the two top buttons are judged against the lines on screen instead.
        check("Reader controls", ignoring: Self.topButtons, clock: false) { self.topButtonsClearTheLines($0) }
    }

    /// As a person meets the controls: a bare page, then a tap in the middle. No line moves and neither top button covers
    /// one (a first line under Close on an upright iPhone 17e, anyhoo#1299).
    func testTappingForTheControls() {
        guard openBook(["-GatefoldPageTurn", "curl", "-GatefoldLineFramesProbe", "YES"]), let bare = settledLines("bare") else { return }
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "A bare page, upright"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertFalse(el("reader.close").exists, "the page opened with its controls up, so the tap was not checked")
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        guard shown("reader.close", "the reader's controls after a tap"), let up = settledLines("after the tap") else { return }
        XCTAssertEqual(up, bare, "the tap moved the page's lines")
        topButtonsClearTheLines("after a tap, upright")
    }

    func testReaderSheets() {
        for (sheet, sign, name) in [("contents", "contents.header", "Contents"), ("search", "", "Search"),
                                    ("appearance", "appearance.panel", "Your Page"), ("customize", "appearance.fonts", "Fine-Tune")] {
            guard openBook(["-GatefoldPageTurn", "curl", "-GatefoldSheet", sheet]) else { continue }
            if sign.isEmpty {
                guard app.searchFields.firstMatch.waitForExistence(timeout: 30) || app.textFields.firstMatch.exists else {
                    XCTFail("\(name) never came up, so it was not checked")
                    continue
                }
            } else {
                guard shown(sign, name) else { continue }
            }
            // The text settings lie over the page on purpose, so only what is on them is judged.
            check(name, on: ["appearance", "customize"].contains(sheet) ? "appearance.panel" : nil, clock: false)
        }
    }

    func testTheEndOfABook() {
        guard openBook(["-GatefoldPageTurn", "curl", "-GatefoldShowEnd", "YES"]), shown("endLeaf", "the end of the book") else { return }
        check("The end of a book", clock: false)
    }

    private static let topButtons = ["reader.close", "reader.bookmark"]

    /// The page's lines on screen, once they stop changing (`reader.lineFrames`, as `ControlsOverPageUITests` reads it).
    /// Nil, with the test failed, when they were never read.
    private func settledLines(_ pose: String) -> [CGRect]? {
        let probe = el("reader.lineFrames")
        var last = "", same = 0
        for read in 0..<100 where same < 3 {
            if AppGone.ended(app, "the lines' settle", read: read) { return nil }
            let now = (probe.value as? String) ?? ""
            same = now == last && now.hasPrefix("pass 3: ") ? same + 1 : 0
            last = now
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let lines = last.dropFirst("pass 3: ".count).split(separator: ";").compactMap { item -> CGRect? in
            let n = item.split(separator: ",").compactMap { Double($0) }
            return n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
        }
        guard same >= 3, lines.count > 3 else {
            XCTFail("Reader controls, \(pose): the page's lines were never read (\(last.prefix(80))), so the buttons were not checked")
            return nil
        }
        return lines
    }

    /// Neither top button stands on a line of the page.
    private func topButtonsClearTheLines(_ pose: String) {
        guard let lines = settledLines(pose) else { return }
        // The turn's cover, the old page whole, has gone by now; the first picture can catch it on a slow Mac.
        let settled = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        settled.name = "Reader controls, \(pose), once settled"
        settled.lifetime = .keepAlways
        add(settled)
        for id in Self.topButtons {
            let button = el(id)
            guard button.exists else { XCTFail("Reader controls, \(pose): \(id) was not on screen, so it was not checked"); continue }
            // Accessibility gives the icon's frame; the glass around it is 44 pt.
            let icon = button.frame
            let glass = CGRect(x: icon.midX - 22, y: icon.midY - 22, width: 44, height: 44)
            // Half a point of overlap is the rounding in an accessibility frame (a button that ends at 106.0000006 over a
            // line that starts at 106, iPhone 18 Pro Max, run 51381984657), not a covered word.
            let under = lines.filter { $0.intersects(glass.insetBy(dx: 0.5, dy: 0.5)) }
            print("LINES: \(pose), \(id) at \(glass), \(under.count) of \(lines.count) lines under it; first line \(lines.min { $0.minY < $1.minY } ?? .zero)")
            XCTAssertTrue(under.isEmpty, "Reader controls, \(pose): \(id) at \(glass) covers \(under)")
        }
    }

    // MARK: The walk

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func launch(_ arguments: [String]) {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
    }

    /// False, with the test failed, when the screen never came up: a screen that wasn't there was not checked.
    private func shown(_ id: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        if el(id).waitForExistence(timeout: 60) { return true }
        XCTFail("\(what) never came up (\(id)), so it was not checked", file: file, line: line)
        return false
    }

    private func openBook(_ also: [String]) -> Bool {
        launch(Self.book + also)
        guard el("reader.page").waitForExistence(timeout: 120) else {
            XCTFail("the book never opened (\(also.joined(separator: " "))), so it was not checked")
            return false
        }
        let ready = el("reader.pageReady")
        for read in 0..<240 {
            if AppGone.ended(app, "the page's settle", read: read) { return false }
            if ready.exists, ready.value as? String == "1" { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        XCTFail("the page never settled (\(also.joined(separator: " "))), so it was not checked")
        return false
    }

    /// Every look-only check, upright and on its side, with a picture of each, then whether the clock can be read as the screen
    /// scrolls (Poopalz's clock went black on brown, 2026-12-24). `clock`: false in a book, whose pages hide the clock on a shut Duo. `panel`: only what is on it, for one meant to cover the page.
    private func check(_ screen: String, on panel: String? = nil, ignoring: [String] = [], clock: Bool = true, file: StaticString = #filePath, line: UInt = #line, also: ((String) -> Void)? = nil) {
        for (turned, at) in [(UIDeviceOrientation.portrait, "upright"), (.landscapeLeft, "on its side")] {
            XCUIDevice.shared.orientation = turned
            RunLoop.current.run(until: Date().addingTimeInterval(2.5))
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "\(screen), \(at)"
            shot.lifetime = .keepAlways
            add(shot)
            let feel = OuroFeel(app)
            for result in feel.look(on: panel, floating: ignoring) {
                feel.record(result, name: "\(screen), \(at): \(result.check)")
                if !result.passed { XCTFail("\(screen), \(at), \(result.check):\n\(result.text)", file: file, line: line) }
                print("FEEL: \(screen), \(at), \(result.check) \(result.passed ? "passed" : "FAILED")")
            }
            also?(at)
        }
        XCUIDevice.shared.orientation = .portrait
        guard clock else { return }
        // Last, since it scrolls the screen.
        RunLoop.current.run(until: Date().addingTimeInterval(2.5))
        let feel = OuroFeel(app), result = feel.clockStaysReadable()
        feel.record(result, name: "\(screen), upright: \(result.check)")
        if !result.passed { XCTFail("\(screen), upright, \(result.check):\n\(result.text)", file: file, line: line) }
        print("FEEL: \(screen), upright, \(result.check) \(result.passed ? "passed" : "FAILED")")
    }
}

import XCTest

/// A launch straight into a book, asked for (Shortcuts, `-GatefoldOpenBook`) or reopened where he left it, opens it in a
/// page process that has already loaded QuickLook (gatefold#94). WebKit loads QuickLook at the first XHTML page in each
/// process, 0.5 to 1.9 s on that process's main thread on CI, before the page's response can go on; a new process at
/// the open paid that, and its own start-up, inside the 5 to 6 s from the open to the first page (probe run
/// 47703029979). The launch's warm-up loads an XHTML page in its web view for that, but was skipped whenever a book
/// was already opening. `reader.warmPage` says where the first spread's web view came from and whether its warm page
/// had loaded when the spread took it (`ReaderHostController.firstSpreadWarmth`).
@MainActor
final class WarmOpenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
    }

    private let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                          "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES"]

    /// The first spread's web view, read once the first page is ready.
    private func warmPage(_ what: String) -> String {
        let marker = app.descendants(matching: .any)["reader.warmPage"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 120), "\(what): the first page was ready")
        return marker.value as? String ?? "-"
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// `element` exists within `reads` reads at least 0.2 s apart; `HangGuard` only catches a hang.
    private func appears(_ element: XCUIElement, reads: Int) -> Bool {
        let hung = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "appears", read: read) { return false }
            if element.exists { return true }
            if Date() > hung { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func backToShelf() {
        let close = app.buttons["reader.close"].firstMatch
        for _ in 0..<4 where !(close.exists && close.isHittable) {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = appears(close, reads: 15)
        }
        close.tap()
        XCTAssertTrue(appears(el("library.grid"), reads: 100), "back on the shelf")
    }

    private func tapOnShelf(_ id: String) {
        let cover = el("book.\(id)")
        for _ in 0..<8 where !(cover.exists && cover.isHittable) { el("library.grid").swipeUp(); sleep(1) }
        XCTAssertTrue(cover.exists, "\(id) is on the shelf")
        cover.tap()
    }

    /// The reader comes up over the shelf at once after the book's parse: the open used to wait for the warm page
    /// before it made the reader, and the shelf stood still for 3.7 s more (median, main run 47729087291; before #1111
    /// the reader's host loaded 0.3 s after the parse). The page itself still waits for the warm page.
    func testALaunchStraightIntoABookShowsTheReaderAtOnceAfterTheParse() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice"]
        app.launch()
        XCTAssertEqual(warmPage("the asked-for book"), "made_ahead, loaded first")
        let up = Int(el("reader.upAfterParse").value as? String ?? "") ?? -1
        XCTAssertTrue((0...500).contains(up), "the reader came up \(up) ms after the parse")
    }

    /// A book tapped while Reading Now's books wait open behind the shelf opens in the web view the first of them hands
    /// on as they close, its page process through its start-up and QuickLook. The open's warm-up started before they
    /// closed and took the one kept slot, so the book waited 4 to 6 s for a new process's page (main run 47729087291,
    /// duo-reviewer-numbers: "web warm-up starts for the open", then "close: a web view kept for the next book").
    func testABookTappedWhileOthersWarmOpensInTheWebViewTheyHandOn() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-emma"]
        app.launch()
        _ = warmPage("the first book")
        backToShelf()
        // Reading Now's books open behind the shelf, each once the one before has its page.
        sleep(8)
        tapOnShelf("gutenberg-alice-in-wonderland")
        XCTAssertTrue(warmPage("a book not on Reading Now").hasPrefix("handed_on"), "its web view: \(el("reader.warmPage").value as? String ?? "-")")
    }

    func testALaunchStraightIntoABookOpensItInAWarmPageProcess() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice"]
        app.launch()
        XCTAssertEqual(warmPage("the asked-for book"), "made_ahead, loaded first")
    }

    func testAReopenAtLaunchOpensInAWarmPageProcess() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldAllowReopen", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.4"]
        app.launch()
        _ = warmPage("the first open")
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        sleep(4)
        app.quit()
        app.launchArguments = common + ["-GatefoldAllowReopen", "YES"]
        app.relaunch()
        XCTAssertEqual(warmPage("the reopen"), "made_ahead, loaded first")
    }
}

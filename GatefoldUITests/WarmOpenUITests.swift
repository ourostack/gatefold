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

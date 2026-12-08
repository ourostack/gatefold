import XCTest

/// A book's page loading over the shelf builds none of the shelf beneath it: the shelf can't be seen, and each build
/// was its whole content's, on main. A reopen's page load built it once, 0.3 to 0.4 s after the open settled
/// (ipad-rotate-restore dispatch 47951272886, reader.log's "shelf build" lines), as the open began his reading session;
/// that build landing in the iPad's turn put `ReopenPictureTurnUITests` over its count (main run 47925560180).
/// Counted by the app from the moment the reader's page begins to load, by when each build was built
/// (`ShelfBuilds.sinceLoad`), so a build of the launch counted late is not the load's.
@MainActor
final class ShelfBeneathUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Seconds after the page is ready that builds are still counted: the session's build came 0.3 to 0.4 s after
    /// the open settled.
    private static let after: TimeInterval = 4

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func value(_ id: String) -> String { el(id).valueText(missing: "-") }

    /// Reads of the app until `done`, each at least 0.2 s apart.
    private func readsUntil(seconds: TimeInterval, _ done: () -> Bool) -> Bool {
        let ends = Date().addingTimeInterval(seconds)
        while Date() < ends {
            if done() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return done()
    }

    func testAReopensPageLoadBuildsNoShelfBeneathIt() {
        // His book, read once and left, so the next launch reopens it over the shelf.
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.5"]
        app.launch()
        XCTAssertTrue(readsUntil(seconds: 90) { value("reader.pageReady") == "1" }, "his book opened")
        sleep(3)
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        sleep(4)
        app.quit()

        app.launchArguments = common
        app.relaunch()
        XCTAssertTrue(readsUntil(seconds: 60) { value("reader.pageReady") == "1" }, "the reopen's page is ready")
        RunLoop.current.run(until: Date().addingTimeInterval(Self.after))
        let sinceLoad = value("reader.shelfBuildsSinceLoad")
        let all = value("reader.shelfBuilds")
        print("SHELFBENEATH reopen | shelf builds since the page began to load \(sinceLoad), all \(all)")
        XCTAssertEqual(sinceLoad, "0", "the reopen's page load built the shelf beneath it \(sinceLoad) times")
    }
}

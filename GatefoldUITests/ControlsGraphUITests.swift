import XCTest

/// Probe: what one controls toggle makes SwiftUI evaluate, and whether the page's frame or the web view's insets move.
/// The reader opens at 0.31, settles, and the controls go up and down six times, 2.5 s apart; a last tap logs the
/// counts for the toggle before it. The app logs "CONTROLSGRAPH" lines (`BodyCount`, `-GatefoldCountBodies`).
@MainActor
final class ControlsGraphUITests: XCTestCase {
    func testWhatAControlsToggleEvaluates() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                               "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
                               "-GatefoldCountBodies", "YES"]
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("CONTROLSGRAPH \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("CONTROLSGRAPH \($0)") }.words.isEmpty, "the opened page showed words")
        Thread.sleep(forTimeInterval: 3)
        let page = app.descendants(matching: .any)["reader.page"].firstMatch
        for _ in 0..<7 {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 2.5)
        }
        app.terminate()
    }
}

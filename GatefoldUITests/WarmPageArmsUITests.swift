import XCTest

/// Probe only. The web warm-up with its page load (`page`, main's) and without (`nopage`, this change), in A B B A
/// order after one launch to warm the simulator. Read from reader.log by label: our own work in the 5 s after the first
/// frame, each piece's wall and CPU time (`launch: our own work ...`), and the first chapter asked of the book after
/// his tap (`open: the first chapter was asked ...`).
@MainActor
final class WarmPageArmsUITests: XCTestCase {
    private var app: XCUIApplication!
    private static let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES"]
    private static let arms = ["page", "nopage"]
    private static func order(_ rounds: Int) -> [String] {
        (0..<rounds).flatMap { $0.isMultiple(of: 2) ? arms : arms.reversed() }
    }

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { app?.terminate() }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func launch(_ label: String, arm: String, _ args: [String]) {
        app = XCUIApplication()
        app.launchArguments = Self.base + args + ["-GatefoldWarmPage", arm == "page" ? "YES" : "NO", "-GatefoldLaunchLabel", label]
        app.launch()
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 120), "\(label): the shelf")
    }

    /// A fresh shelf with Reading Now's books opening behind it, as LaunchHoldUITests launches: 12 launches an arm.
    func testHoldsOnAShelfWithWarmReaders() {
        launch("holds warmup", arm: "nopage", [])
        Thread.sleep(forTimeInterval: 7)
        app.terminate()
        for (i, arm) in Self.order(24).enumerated() {
            let label = "holds \(arm) \(i)"
            launch(label, arm: arm, [])
            Thread.sleep(forTimeInterval: 6)
            let marker = el("launch.ownWork")
            let shown = marker.waitForExistence(timeout: 30)
            print("LAUNCHWORK \(label) | \(shown ? marker.value as? String ?? "?" : "not shown")")
            app.terminate()
        }
    }

    /// A shelf with no book open behind it; he taps one 1.5 s after the shelf shows: 8 launches an arm.
    func testFirstChapterAfterATap() {
        launch("tap warmup", arm: "nopage", ["-GatefoldNoWarmReaders", "YES"])
        Thread.sleep(forTimeInterval: 7)
        app.terminate()
        for (i, arm) in Self.order(16).enumerated() {
            let label = "tap \(arm) \(i)"
            launch(label, arm: arm, ["-GatefoldNoWarmReaders", "YES"])
            Thread.sleep(forTimeInterval: 1.5)
            let cover = el("book.gutenberg-emma")
            XCTAssertTrue(cover.waitForExistence(timeout: 30), "\(label): Emma's cover")
            cover.tap()
            let page = el("reader.page").waitForExistence(timeout: 120)
            print("LAUNCHTAP \(label) | page \(page)")
            Thread.sleep(forTimeInterval: 3)
            app.terminate()
        }
    }
}

import XCTest

/// Probe only. When the web warm-up starts, three ways, four launches each in A B C C B A order after one launch to
/// warm the simulator: 600 ms after the first frame (`launch`, today's), once the shelf has gone quiet (`quiet`), and
/// never (`none`). Two bars, read from reader.log by label: our own work in the 5 s after the first frame at most
/// 100 ms (`launch: our own work ...`), and the first chapter asked of the book within 1 s of his tap (`open: the
/// first chapter was asked ...`).
@MainActor
final class LaunchWarmupArmsUITests: XCTestCase {
    private var app: XCUIApplication!
    private static let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES"]
    private static let arms = ["launch", "quiet", "none"]
    private static var order: [String] { arms + arms.reversed() + arms + arms.reversed() }

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { app?.terminate() }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func launch(_ label: String, arm: String, _ args: [String]) {
        app = XCUIApplication()
        app.launchArguments = Self.base + args + ["-GatefoldWebWarmup", arm, "-GatefoldLaunchLabel", label]
        app.launch()
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 120), "\(label): the shelf")
    }

    private func readOwnWork(_ label: String) {
        let marker = el("launch.ownWork")
        let shown = marker.waitForExistence(timeout: 30)
        print("LAUNCHWORK \(label) | \(shown ? marker.value as? String ?? "?" : "not shown")")
    }

    /// A fresh shelf with Reading Now's books opening behind it.
    func testHoldsOnAShelfWithWarmReaders() {
        launch("holds warmup", arm: "launch", [])
        Thread.sleep(forTimeInterval: 7)
        app.terminate()
        for (i, arm) in Self.order.enumerated() {
            let label = "holds \(arm) \(i)"
            launch(label, arm: arm, [])
            Thread.sleep(forTimeInterval: 6)
            readOwnWork(label)
            app.terminate()
        }
    }

    /// A shelf with no book open behind it; he taps one 1.5 s after the shelf shows.
    func testFirstChapterAfterATap() {
        launch("tap warmup", arm: "launch", ["-GatefoldNoWarmReaders", "YES"])
        Thread.sleep(forTimeInterval: 7)
        app.terminate()
        for (i, arm) in Self.order.enumerated() {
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

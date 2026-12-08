import XCTest

/// Probe only (gatefold#94): when the chapter kept beside an opened page is ready, by where its spread sits while it
/// loads (`-GatefoldKeptProbe`): beside the page off screen as on main, over the page in view, under the page in view
/// and covered by it, or off screen with its load sent only once its web view is in a window. The arms take turns, so
/// the runner's drift falls on each alike. WebKit's own lines are in webkit.log.
@MainActor
final class KeptChapterProbeUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    func testRound1AOffScreen() { open("offScreen") }
    func testRound1BInView() { open("inView") }
    func testRound1CCovered() { open("covered") }
    func testRound1DLoadInWindow() { open("loadInWindow") }
    func testRound2AOffScreen() { open("offScreen") }
    func testRound2BInView() { open("inView") }
    func testRound2CCovered() { open("covered") }
    func testRound2DLoadInWindow() { open("loadInWindow") }
    func testRound3AOffScreen() { open("offScreen") }
    func testRound3BInView() { open("inView") }
    func testRound3CCovered() { open("covered") }
    func testRound3DLoadInWindow() { open("loadInWindow") }

    private func open(_ arm: String) {
        let app = XCUIApplication()
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52", "-GatefoldKeptProbe", arm,
        ]
        app.launch()
        defer { app.terminate() }
        _ = ReaderReads.settle(app, "the opened page") { print("KEPTPROBE \(arm) \($0)") }
        let mark = app.descendants(matching: .any)["reader.openNeighbourReady"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 60), "the open's chapter kept beside the page loaded")
        let parts = ((mark.value as? String) ?? "").split(separator: ",").compactMap { Int($0) }
        print("KEPTPROBE arm \(arm) ready \(parts.first ?? -1) ms after the open, \(parts.count > 1 ? parts[1] : -1) ms after his page showed")
    }
}

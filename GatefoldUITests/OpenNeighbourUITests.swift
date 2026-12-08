import XCTest

/// After an open, the chapter kept beside his page is ready to turn into soon after his page shows (gatefold#94). Judged
/// by when the reader says it has loaded (`reader.openNeighbourReady`: ms after the open, then ms after his page
/// showed), not by its request's wait from when its load was first seen, which holding the load back would shorten
/// without readying it any sooner.
///
/// On main, over 237 opens on the iPad, it was ready a median 7.7 s after his page showed: 10th percentile 5.6 s, 75th
/// 10.5 s (main run 48011051883's iPad shards and verify run 48042246070, from `reader.log`). Its page process launches
/// beside the counters': in 48042246070 it took 2.4 s to launch against 1.2 s for each of the other three, and its
/// request reached the server 6235 ms after its load was first seen.
@MainActor
final class OpenNeighbourUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Ms after his page showed by which the kept chapter must be ready: under main's 10th percentile (5.6 s), and over
    /// only 2 of its 237 opens; room for one page process's launch (1.2 to 1.3 s in 48042246070) and its load.
    private static let bar = 4000

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    func testTheChapterKeptBesideAnOpenedPageIsReadySoonAfterThePageShows() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52",
        ]
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("OPENNEIGHBOUR \($0)") }
        let mark = app.descendants(matching: .any)["reader.openNeighbourReady"].firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 60), "the open's chapter kept beside the page loaded")
        let parts = ((mark.value as? String) ?? "").split(separator: ",").compactMap { Int($0) }
        XCTAssertEqual(parts.count, 2, "the mark gives ms after the open and after the page showed: \(parts)")
        let fromOpen = parts.first ?? .max, fromShown = parts.count > 1 ? parts[1] : .max
        print("OPENNEIGHBOUR the open's chapter kept beside the page was ready \(fromOpen) ms after the open, \(fromShown) ms after his page showed")
        XCTAssertGreaterThanOrEqual(fromShown, 0, "his page showed before the chapter beside it was ready")
        XCTAssertLessThan(fromShown, Self.bar, "the open's chapter kept beside the page was ready this long after his page showed (gatefold#94)")
    }
}

import XCTest

/// Nothing the shelf animates keeps going under the reader, where nobody sees it but it still costs the battery.
/// Suspected in shards whose taps each waited 60 s for the app's animations to end (#667's run 46221294840), but not
/// their cause: probe run 46233327396 timed a 2.7 s tap with the sync line's arrows still turning under the reader.
///
/// The app lists every animation in its windows and its own repeating SwiftUI ones (`app.animations`,
/// `-GatefoldAnimationCensus`). One still there on every one of a dozen reads, 3 s apart in all, is one that doesn't
/// end. Judged in reads, never seconds, except the tap's wait, which is XCTest's own.
@MainActor
final class NothingAnimatesUnseenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
        "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldNoLatency", "YES", "-GatefoldAnimationCensus", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var census: String { (el("app.animations").value as? String) ?? "" }

    /// The animations on every one of `reads` reads of the census.
    private func lasting(reads: Int = 12, _ what: String) -> [String] {
        var common: [String]?
        for read in 1...reads {
            let now = census
            let running = now.components(separatedBy: " running: ").dropFirst().first?.components(separatedBy: "; ") ?? []
            print("ANIMATIONS \(what) read \(read): \(now)")
            common = common.map { $0.filter(running.contains) } ?? running
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return common ?? []
    }

    /// XCTest's own wait for the app to settle, before a tap at `point` of the screen: seconds.
    private func tapWait(at point: CGVector, _ what: String) -> TimeInterval {
        let began = Date()
        app.coordinate(withNormalizedOffset: point).tap()
        let waited = Date().timeIntervalSince(began)
        print("ANIMATIONS a tap \(what) took \(String(format: "%.1f", waited)) s")
        return waited
    }

    /// Under the reader, the shelf's repeating animations stop: a cover still on its way (its light moving across
    /// the cloth) and the sync line checking the Cloud (its arrows turning), both held up for good here. Before, they
    /// went on under the reader's full-screen cover, where nothing draws them and nothing ends them.
    func testNothingAnimatesUnderTheReader() {
        app.launchArguments = common + ["-GatefoldHoldCovers", "YES", "-GatefoldHoldSyncCheck", "YES"]
        app.launch()
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 60), "the shelf")
        var reads = 0
        while reads < 240, !(census.contains("pending cover's light") && census.contains("sync line's turning arrows")) {
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        print("ANIMATIONS on the shelf, held: \(census)")
        XCTAssertTrue(census.contains("pending cover's light") && census.contains("sync line's turning arrows"),
                      "the shelf shows a pending cover and the sync check, so this test sets up the case (\(census))")
        let cover = el("book.gutenberg-pride-and-prejudice")
        XCTAssertTrue(cover.waitForExistence(timeout: 30), "the book on the shelf")
        cover.tap()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 60), "the book opened")
        reads = 0
        while reads < 1200, !census.hasPrefix("counted 1") {
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(census.hasPrefix("counted 1"), "the book's pages were counted within \(reads) reads (\(census))")
        let left = lasting("under the reader")
        print("ANIMATIONS under the reader, on every read: \(left)")
        // Only the shelf's own: Readium's spinners and UIKit's refresh control are listed for the log, not judged here.
        XCTAssertEqual(left.filter { $0.hasPrefix("SwiftUI ") }, [], "the shelf's animations stopped under the reader")
        XCTAssertLessThan(tapWait(at: CGVector(dx: 0.5, dy: 0.5), "under the reader"), 20,
                          "a tap in the reader waited on no animation (\(census))")
    }
}

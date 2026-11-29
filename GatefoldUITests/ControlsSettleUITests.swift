import XCTest

/// The reader's controls settle every time they come up, so a tap after them waits on no animation. XCTest waits for
/// the app's animations to end before each tap; in the shards that hung, that wait stopped ending just as the
/// controls came up, and every tap after waited its 60 s:
/// - SingleColumnUITests, a top-centre tap (#706's run 46236533019, and #667's run 46221294840)
/// - SwallowedTapUITests, a centre tap with the Cloud slip up (46221294840)
/// - FineTuneTapUITests, a centre tap, then Appearance (#682's runs 46207990515 and 46214445306)
///
/// XCTest waits on the UIKit animations a UIKit animation block starts, each until it stops (`ViewAnimationLedger` in
/// the app keeps the same ledger). Here the review's steps go round a dozen times: a turn, a top-centre tap that brings
/// the controls up, a centre tap that puts them away, then a centre tap up and one down. Two seconds after each, no
/// such animation is still open 5 s on (the app's own last under a second), and no tap waits 45 s. The census
/// (`app.animations`, `-GatefoldAnimationCensus`), also in the app's log, says which are open and whose they are.
@MainActor
final class ControlsSettleUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
        "-GatefoldAllowReopen", "YES", "-GatefoldTheme", "vellum", "-GatefoldAnimationCensus", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var page: XCUIElement { el("reader.page") }
    private var census: String { (el("app.animations").value as? String) ?? "" }

    private func pause(reads: Int) {
        for _ in 0..<reads { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
    }

    /// The age of the oldest UIKit animation XCTest waits on, from the census ("XCTest waits on 2, oldest 0.3 s").
    private func oldestOpen(in census: String) -> Double {
        guard let match = census.firstMatch(of: /XCTest waits on \d+, oldest (\d+\.\d) s/) else { return 0 }
        return Double(match.1) ?? 0
    }

    /// Taps `at` on the page (offset by `down` points) and returns XCTest's wait for the app to settle, in seconds.
    private func timedTap(_ what: String, at point: CGVector, down: CGFloat = 0) -> TimeInterval {
        let began = Date()
        page.coordinate(withNormalizedOffset: point).withOffset(CGVector(dx: 0, dy: down)).tap()
        let waited = Date().timeIntervalSince(began)
        print("CONTROLS \(what) took \(String(format: "%.1f", waited)) s")
        return waited
    }

    func testTheControlsSettleEveryTimeTheyComeUp() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        XCTAssertTrue(page.waitForExistence(timeout: 60), "the book opened")
        var reads = 0
        while reads < 450, !el("reader.anchorCheck").label.hasPrefix("ready") {
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(el("reader.anchorCheck").label.hasPrefix("ready"), "the first page is ready within \(reads) reads")
        XCTAssertTrue(census.contains("XCTest waits on"), "the app keeps XCTest's ledger (\(census.prefix(200)))")

        let steps: [(String, CGVector, CGFloat)] = [
            ("a turn", CGVector(dx: 0.93, dy: 0.5), 0),
            ("a top-centre tap, the controls up", CGVector(dx: 0.5, dy: 0), 26),
            ("a centre tap, the controls away", CGVector(dx: 0.5, dy: 0.5), 0),
            ("a centre tap, the controls up", CGVector(dx: 0.5, dy: 0.5), 0),
            ("a centre tap, the controls away again", CGVector(dx: 0.5, dy: 0.5), 0),
        ]
        for round in 1...12 {
            for (what, point, down) in steps {
                let waited = timedTap("round \(round), \(what)", at: point, down: down)
                if waited >= 45 {
                    // Still stuck: what moves now, read as the test reads it (each read waits on nothing).
                    print("CONTROLS stuck after round \(round), \(what): \(census)")
                    XCTFail("round \(round), \(what): the tap waited \(Int(waited)) s for an animation that never ends (\(census))")
                    return
                }
                pause(reads: 8)
                let now = census
                if what.hasSuffix("the controls up") { print("CONTROLS up, round \(round): \(now)") }
                let oldest = oldestOpen(in: now)
                if oldest >= 5 {
                    print("CONTROLS held after round \(round), \(what): \(now)")
                    XCTFail("round \(round), \(what): a UIKit animation XCTest waits on is still open \(oldest) s on (\(now))")
                    return
                }
            }
        }
    }
}

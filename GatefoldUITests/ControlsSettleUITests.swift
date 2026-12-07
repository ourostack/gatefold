import XCTest

/// The reader's controls settle every time they come up, so a tap after them waits on no animation. XCTest waits for
/// the app's animations to end before each tap; in the shards that hung, that wait stopped ending just as the
/// controls came up, and every tap after waited its 60 s:
/// - SingleColumnUITests, a top-centre tap (#706's run 46236533019, and #667's run 46221294840)
/// - SwallowedTapUITests, a centre tap with the Cloud slip up (46221294840)
/// - FineTuneTapUITests, a centre tap, then Appearance (#682's runs 46207990515 and 46214445306)
///
/// XCTest waits on the UIKit animations a UIKit animation block starts, each until it stops (`ViewAnimationLedger` in
/// the app keeps the same ledger). Here the review's steps go round six times: a turn, a top-centre tap that brings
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
            if AppGone.ended(app, "the anchor check", read: reads) { break }
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(el("reader.anchorCheck").label.hasPrefix("ready"), "the first page is ready within \(reads) reads")
        XCTAssertNotNil(CoverLift.lifted(app, "the book"), "the opening cover lifts before the test taps the page")
        XCTAssertTrue(census.contains("XCTest waits on"), "the app keeps XCTest's ledger (\(census.prefix(200)))")

        let steps: [(String, CGVector, CGFloat)] = [
            ("a turn", CGVector(dx: 0.93, dy: 0.5), 0),
            ("a top-centre tap, the controls up", CGVector(dx: 0.5, dy: 0), 26),
            ("a centre tap, the controls away", CGVector(dx: 0.5, dy: 0.5), 0),
            ("a centre tap, the controls up", CGVector(dx: 0.5, dy: 0.5), 0),
            ("a centre tap, the controls away again", CGVector(dx: 0.5, dy: 0.5), 0),
        ]
        for round in 1...6 {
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

    /// UIKit started one of its block animations twice and stopped it once, then freed its layer, in the Search sheet
    /// in main runs 46643836298 and 46676547102 (gatefold#856). XCTest's count of open animations stayed one above none
    /// with nothing left to stop it, so every tap after it waited 60 s and the idle guard failed the test. Here the app
    /// does the same a second after the test's first tap (`-GatefoldStrandAnIdleCount`): by then XCTest counts the
    /// app's animations. The taps after it wait on nothing, the census says the count was put back ("balanced 1"), and
    /// the idle guard passes: what the app wrote of it is no hold.
    func testACountUIKitStrandedOnAFreedLayerHoldsNoTap() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldStrandAnIdleCount", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        XCTAssertTrue(page.waitForExistence(timeout: 60), "the book opened")
        var reads = 0
        while reads < 450, !el("reader.anchorCheck").label.hasPrefix("ready") {
            if AppGone.ended(app, "the anchor check", read: reads) { break }
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(el("reader.anchorCheck").label.hasPrefix("ready"), "the first page is ready within \(reads) reads")
        XCTAssertNotNil(CoverLift.lifted(app, "the book"), "the opening cover lifts before the test taps the page")
        _ = timedTap("the first tap, the controls up (the app strands the count a second after it)", at: CGVector(dx: 0.5, dy: 0.5))
        // The strand shows in the census as one open on no layer, until the count is put back; 30 s past it at most.
        var since: Int?
        reads = 0
        while reads < 400, !census.contains("balanced 1") {
            if AppGone.ended(app, "the animation census", read: reads) { break }
            reads += 1
            if since == nil, census.contains("position 0.38 s") { since = reads }
            if let since, reads - since >= 120 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        print("CONTROLS stranded count after \(reads) reads (seen at \(since.map(String.init) ?? "none")): \(census)")

        let steps: [(String, CGVector)] = [
            ("a centre tap, the controls away", CGVector(dx: 0.5, dy: 0.5)),
            ("a centre tap, the controls up again", CGVector(dx: 0.5, dy: 0.5)),
            ("a centre tap, the controls away again", CGVector(dx: 0.5, dy: 0.5)),
        ]
        for (what, point) in steps {
            let waited = timedTap(what, at: point)
            XCTAssertLessThan(waited, 30, "\(what) waited \(Int(waited)) s on XCTest's stranded count (\(census))")
        }
        XCTAssertTrue(census.contains("balanced 1"), "the census says the stranded count was put back (\(census))")
    }
}

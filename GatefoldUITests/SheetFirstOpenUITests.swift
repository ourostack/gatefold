import GatefoldCore
import UIKit
import XCTest

/// A sheet opens as fast the first time in a launch as after: he mostly opens one once a reading session, so the first
/// open is the one he feels. Search's first open held the screen 520 to 903 ms on CI's iPad, its repeats 132 to 289 ms,
/// whichever sheet came first (probe run 47688605866). An empty sheet's first open took 114 to 174 ms, so the cost is
/// Search's own, not the first sheet's: a profile of the first open spent 204 ms in Swift's protocol conformance
/// lookups alone, none in the repeat's.
///
/// Each open is timed by the app's frame clock (`FrameLog`), opened by notification so nothing of XCTest's is timed,
/// after the reader has been quiet a few seconds, as when he has read a while before he searches.
@MainActor
final class SheetFirstOpenUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()

    /// How much longer than the slowest repeat the first open may hold the screen. Search's repeats in one launch
    /// differed by at most 49 ms, Contents' by up to 176 ms (probe run 47688605866).
    static let overRepeatsMs = 150.0
    /// The longest any open may hold the screen, on any runner.
    static let ceilingMs = 1000.0
    private static let opens = 3
    /// Seconds of frames after the open: the sheet's rise takes about half a second.
    private static let tail: TimeInterval = 2.5
    /// Seconds the reader is left quiet before the first open.
    private static let quiet: TimeInterval = 3

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if done() { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads, false)
    }

    func testSearchOpensAsFastTheFirstTime() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
        app.launchEnvironment = clock.environment()
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("FIRSTOPEN \($0)") }

        var held: [Double] = []
        for open in 1...Self.opens {
            var shown = (ok: false, reads: 0, hung: false)
            for _ in 0..<4 where !app.buttons["reader.search"].exists {
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                shown = readsUntil(reads: 10) { app.buttons["reader.search"].exists }
                if shown.hung { break }
            }
            guard app.buttons["reader.search"].exists else {
                XCTFail("open \(open): the controls came up\(shown.hung ? " (hang guard)" : "")")
                return
            }
            // Quiet before each open, so the controls' own rise is not timed, and longest before the first.
            RunLoop.current.run(until: Date().addingTimeInterval(open == 1 ? Self.quiet : 1))
            // Nothing reads the app between the open and the frames' end: a read, a tap's included, has the app
            // describe its screen on main, which would be counted as the open's.
            let times = clock.frames(tail: Self.tail) { clock.open("search") }
            guard let times else {
                XCTFail("open \(open): the app's frame log did not answer")
                return
            }
            let hitches = FrameHitches.analyze(times: times)
            print(String(format: "FIRSTOPEN search | open %d | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | frames %d",
                         open, hitches.longestMs, hitches.longestAt, hitches.hitchMs, hitches.seconds, hitches.frames))
            XCTAssertTrue(hitches.measured, "open \(open): frames were logged")
            XCTAssertLessThanOrEqual(hitches.longestMs, Self.ceilingMs,
                                     "open \(open): the screen held \(Int(hitches.longestMs)) ms as Search came up")
            held.append(hitches.longestMs)

            let close = app.buttons["search.close"].firstMatch
            let up = readsUntil(reads: 30) { close.exists }
            XCTAssertTrue(up.ok, "open \(open): Search came up\(up.hung ? " (hang guard)" : "")")
            close.tap()
            let gone = readsUntil(reads: 30) { !close.exists }
            XCTAssertTrue(gone.ok, "open \(open): Search closed")
        }
        guard held.count == Self.opens, let first = held.first, let slowest = held.dropFirst().max() else { return }
        XCTAssertLessThanOrEqual(first, slowest + Self.overRepeatsMs,
                                 "the first open held the screen \(Int(first)) ms, the repeats at most \(Int(slowest)) ms")
    }
}

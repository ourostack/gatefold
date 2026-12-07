import GatefoldCore
import UIKit
import XCTest

/// Contents opens as fast in a long book as in a short one, and never holds the screen 1 s. On main the list built
/// every row twice as the sheet came up: 122 rows for Pride and Prejudice's 61 entries and 800 for a 400-entry contents,
/// and the 400-entry book's first open held the screen 1320 ms (run 47662117402). A list that builds only the rows it
/// shows builds the same 84 in both books (run 47663289841).
///
/// What he feels is the longest gap between two frames the app drew while the sheet came up (`FrameLog`, the hitch
/// census's clock); each test reads it for three opens of one book, both against the same bound. The rows built are
/// read after. The long book is Pride and Prejudice's contents grown to 400 entries (`LaunchOptions.syntheticContents`).
@MainActor
final class ContentsOpenUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()

    /// The longest frame gap an open may take, in either book. Main's opens, tapped: 578 to 808 ms in Pride and
    /// Prejudice and 366 to 1320 ms in the 400-entry book (run 47662117402). Building only the rows on screen, tapped:
    /// 349 to 1236 ms, but each tap had XCTest describe the app's screen on main inside the timed window, 343 to 457 ms
    /// of each open (probe run 47674427561). Opened by notification, so nothing of XCTest's is timed: 317 to 566 ms in
    /// either book (run 47685072290), and 362 to 649 ms over four more launches (probe run 47688605866), where an
    /// empty sheet with the same detents took 68 to 174 ms. The bound allows a runner half again as slow; it comes down
    /// as the list's layout does.
    static let holdLimitMs = 1000.0
    /// At most this many rows built in an open, in any book: building only the rows on screen built 84 in both books
    /// (the top of the list, then his chapter's, each twice), where main built 122 and 800.
    static let rowsLimit = 100
    private static let opens = 3
    /// Seconds of frames after the open: the sheet's rise takes about half a second.
    private static let tail: TimeInterval = 2.5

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
    private var contentsRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR identifier BEGINSWITH %@", "contents.current", "contents.entry."))
    }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { return (false, read, true) }
            if done() { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads, false)
    }

    func testContentsOpensWithoutHoldingTheScreen() {
        opensWithoutHolding(entries: nil, "Pride and Prejudice")
    }

    func testContentsOfALongBookOpensAsFast() {
        opensWithoutHolding(entries: 400, "a 400-entry contents")
    }

    private func opensWithoutHolding(entries: Int?, _ book: String) {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
            + (entries.map { ["-GatefoldSyntheticContents", String($0)] } ?? [])
        app.launchEnvironment = clock.environment()
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("CONTENTSOPEN \($0)") }

        for open in 1...Self.opens {
            var shown = (ok: false, reads: 0, hung: false)
            for _ in 0..<4 where !app.buttons["reader.contents"].exists {
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                shown = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
                if shown.hung { break }
            }
            guard app.buttons["reader.contents"].exists else {
                XCTFail("open \(open) of \(book): the controls came up\(shown.hung ? " (hang guard)" : "")")
                return
            }
            // Nothing reads the app between the open and the frames' end: a read, a tap's included, has the app
            // describe its screen on main, which would be counted as the open's. So Contents opens by notification,
            // as its button would (`FrameClock.open`), with the controls up as when he taps it.
            let times = clock.frames(tail: Self.tail) { clock.open("contents") }
            let up = readsUntil(reads: 60) { contentsRows.firstMatch.exists }
            XCTAssertTrue(up.ok, "open \(open) of \(book): Contents came up within \(up.reads) reads\(up.hung ? " (hang guard)" : "")")
            let rows = Int(el("contents.rowsBuilt").value as? String ?? "") ?? -1
            let shownRows = contentsRows.count
            guard let times else {
                XCTFail("open \(open) of \(book): the app's frame log did not answer")
                return
            }
            let hitches = FrameHitches.analyze(times: times)
            print(String(format: "CONTENTSOPEN %@ | open %d | longest %.0f ms | hitch %.0f ms in %.1f s | frames %d | rows built %d | rows on screen %d",
                         book, open, hitches.longestMs, hitches.hitchMs, hitches.seconds, hitches.frames, rows, shownRows))
            XCTAssertTrue(hitches.measured, "open \(open) of \(book): frames were logged")
            XCTAssertLessThanOrEqual(hitches.longestMs, Self.holdLimitMs,
                                     "open \(open) of \(book): the screen held \(Int(hitches.longestMs)) ms as Contents came up")
            XCTAssertGreaterThan(rows, 0, "open \(open) of \(book): the rows-built marker read")
            XCTAssertLessThanOrEqual(rows, Self.rowsLimit, "open \(open) of \(book): \(rows) rows built for a screen of \(shownRows)")

            let close = app.buttons["contents.close"].firstMatch
            XCTAssertTrue(close.exists, "open \(open) of \(book): Contents' close button")
            close.tap()
            let gone = readsUntil(reads: 30) { !contentsRows.firstMatch.exists }
            XCTAssertTrue(gone.ok, "open \(open) of \(book): Contents closed")
        }
    }
}

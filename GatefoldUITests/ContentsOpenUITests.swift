import GatefoldCore
import UIKit
import XCTest

/// Contents opens without holding the screen, and no longer in a long book than in a short one. On the iPad, each open
/// held main 0.5 to 0.9 s (probe runs 47652368664 and 47654202694): the sheet's presentation laid out the whole list,
/// building every row twice (all 61 of Pride and Prejudice's, run 47655869626) before the sheet came up. A list that
/// builds only the rows it shows builds about as many for 400 entries as for 61, and the open takes as long.
///
/// What he feels is the longest gap between two frames the app drew while the sheet came up (`FrameLog`, the hitch
/// census's clock); each test reads it for three opens of one book. The rows built are the cause's count, read after.
/// The long book is Pride and Prejudice's contents grown to about 400 entries (`LaunchOptions.syntheticContents`).
@MainActor
final class ContentsOpenUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()

    /// The longest frame gap an open may take. Main held 0.5 to 0.9 s on each open before the change.
    static let holdLimitMs = 250.0
    /// At most this many rows built in an open: a screen of rows and some to spare, in any book.
    static let rowsLimit = 120
    private static let opens = 3
    /// Seconds of frames after the tap: the sheet's rise takes about half a second.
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

    /// A tap on `element` where it is now, by its point on the screen: tapping the element itself has XCTest resolve it
    /// first, describing the app's screen on main, which would be counted as the open's.
    private func tapper(_ element: XCUIElement) -> () -> Void {
        let f = element.frame
        let at = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY))
        return { at.tap() }
    }

    /// Probe: the same opens of the other two sheets, unprofiled, to see what any sheet costs.
    func testOtherSheetsOpen() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
        app.launchEnvironment = clock.environment()
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("CONTENTSOPEN \($0)") }
        for (sheet, closeID) in [("probe.emptySheet", "empty.close"), ("reader.search", "search.close"), ("reader.appearance", "appearance.close"),
                                 ("reader.contents", "contents.close"), ("probe.emptySheet", "empty.close")] {
            for open in 1...Self.opens {
                // The controls up for every sheet, the empty one's button included, so each open starts alike.
                for _ in 0..<4 where !app.buttons["reader.contents"].exists {
                    el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    _ = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
                }
                let button = app.buttons[sheet]
                guard button.exists else { print("CONTENTSOPEN \(sheet) no button"); continue }
                let tap = tapper(button)
                let times = clock.frames(tail: Self.tail) { tap() }
                let h = FrameHitches.analyze(times: times ?? [])
                print(String(format: "CONTENTSOPEN at %.2f s | sheet %@ | open %d | longest %.0f ms | hitch %.0f ms in %.1f s | frames %d",
                             h.longestAt, sheet, open, h.longestMs, h.hitchMs, h.seconds, h.frames))
                let close = app.buttons[closeID].firstMatch
                _ = readsUntil(reads: 30) { close.exists }
                close.tap()
                _ = readsUntil(reads: 30) { !close.exists }
            }
        }
    }

    private func opensWithoutHolding(entries: Int?, _ book: String) {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
            + (entries.map { ["-GatefoldSyntheticContents", String($0)] } ?? [])
        app.launchEnvironment = clock.environment(profiles: true)
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("CONTENTSOPEN \($0)") }

        for open in 1...Self.opens {
            var shown = (ok: false, reads: 0, hung: false)
            for _ in 0..<4 where !app.buttons["reader.contents"].exists {
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                shown = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
                if shown.hung { break }
            }
            let button = app.buttons["reader.contents"]
            guard button.exists else {
                XCTFail("open \(open) of \(book): the controls came up\(shown.hung ? " (hang guard)" : "")")
                return
            }
            // Nothing reads the app between the tap and the frames' end: a read has the app describe its screen on
            // main, which would be counted as the open's.
            let tap = tapper(button)
            let (times, profile) = clock.profile(tail: Self.tail) { tap() }
            for line in (profile ?? "no profile").split(separator: "\n") { print("CONTENTSPROFILE \(book) | open \(open) | \(line)") }
            let up = readsUntil(reads: 60) { contentsRows.firstMatch.exists }
            XCTAssertTrue(up.ok, "open \(open) of \(book): Contents came up within \(up.reads) reads\(up.hung ? " (hang guard)" : "")")
            let rows = Int(el("contents.rowsBuilt").value as? String ?? "") ?? -1
            let shownRows = contentsRows.count
            guard let times else {
                XCTFail("open \(open) of \(book): the app's frame log did not answer")
                return
            }
            let hitches = FrameHitches.analyze(times: times)
            print(String(format: "CONTENTSOPEN at %.2f s | %@ | open %d | longest %.0f ms | hitch %.0f ms in %.1f s | frames %d | rows built %d | rows on screen %d",
                         hitches.longestAt, book, open, hitches.longestMs, hitches.hitchMs, hitches.seconds, hitches.frames, rows, shownRows))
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

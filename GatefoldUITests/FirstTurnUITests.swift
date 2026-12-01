import GatefoldCore
import XCTest

/// The first turn after a launch is no slower than the turns after it. Every launch's first curl paid about a second
/// that later turns didn't: on CI's iPad its longest frame ran 403 to 905 ms against 197 to 353 ms for the turns after
/// it, and 837 to 917 ms against 134 to 326 ms on the folded Duo. Judged by `FirstTurnBar`, against the same launch's
/// later turns, since a simulator's frame times don't carry over to a device. Frames come from the app's own log
/// (`FrameLog`, as the hitch census reads them, `HitchUITests`), and a `FIRSTTURN` line gives the figures.
@MainActor
final class FirstTurnUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()
    private static let book = "gutenberg-pride-and-prejudice"
    private static let laterTurns = 3

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testTheFirstTurnOfALaunchIsNoSlowerThanTheTurnsAfterIt() {
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum",
                               "-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31"]
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        guard ReaderReads.opened(app, "the book", say: say) != nil else { return XCTFail("the book opened") }
        // Counted first: the page count runs on the main thread after the open, and would land in the first turn.
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        guard let first = turn("the first turn") else { return }
        var later: [FrameHitches] = []
        for n in 1...Self.laterTurns {
            guard let h = turn("later turn \(n)") else { return }
            later.append(h)
        }
        let bar = FirstTurnBar(first: first, later: later)
        print("FIRSTTURN \(device) | \(bar.summary)")
        XCTAssertTrue(bar.passes, "the first turn after launch is no slower than the turns after it: \(bar.summary)")
    }

    /// A book warm behind the shelf has lifted its cover before it is tapped, so its reader can't draw the curl under
    /// it: it draws it behind the shelf, on its turn once the shelf is quiet. Tapped after that, its first turn is no
    /// slower than the turns after it either.
    func testTheFirstTurnOfABookWarmBehindTheShelfIsNoSlowerThanTheTurnsAfterIt() {
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum"]
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 60), "the shelf")
        // Every book behind the shelf has its page up, then the primer's turn: the shelf quiet after the warm-up's.
        let warm = app.descendants(matching: .any)["library.warmReady"].firstMatch
        let primed = app.descendants(matching: .any)["library.curlPrimed"].firstMatch
        var looks = 0
        while true {
            let parts = ((warm.value as? String) ?? "").components(separatedBy: " of ").compactMap { Int($0) }
            if parts.count == 2, parts[1] > 0, parts[0] == parts[1], primed.exists, (primed.value as? String) == "yes" { break }
            looks += 1
            // As long as the shelf's own test waits for its pages: a slow host took 14 to 67 s for one (gatefold#113).
            guard looks < 600 else {
                return XCTFail("the pages behind the shelf up and the curl drawn: \(warm.value as? String ?? "none"), primed \(primed.value as? String ?? "none")")
            }
            usleep(300_000)
        }
        // The book most likely to be tapped: the first behind the shelf.
        let books = (app.descendants(matching: .any)["library.warmBooks"].firstMatch.value as? String) ?? ""
        guard let book = books.split(separator: ",").first else { return XCTFail("a book behind the shelf") }
        say("warm \(warm.value as? String ?? "") (\(books)) and the curl drawn after \(looks) looks; tapping \(book)")
        let cover = app.descendants(matching: .any)["book.\(book)"].firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 30), "the book's cover")
        cover.tap()
        guard ReaderReads.opened(app, "the book", say: say) != nil else { return XCTFail("the book opened") }
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        guard let first = turn("the first turn") else { return }
        var later: [FrameHitches] = []
        for n in 1...Self.laterTurns {
            guard let h = turn("later turn \(n)") else { return }
            later.append(h)
        }
        let bar = FirstTurnBar(first: first, later: later)
        print("FIRSTTURN warm \(device) | \(bar.summary)")
        XCTAssertTrue(bar.passes, "the first turn of a book warm behind the shelf is no slower than the turns after it: \(bar.summary)")
    }

    /// A tap at the right edge, its frames logged through the turn and 2.5 s past it, then the page settled.
    private func turn(_ what: String) -> FrameHitches? {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        guard let times = clock.frames(tail: 2.5, during: { edge.tap() }) else {
            XCTFail("\(what): the app's frame log answered")
            return nil
        }
        let h = FrameHitches.analyze(times: times)
        print(String(format: "FIRSTTURN %@ | %@ | longest %.0f ms at %.2f s | hitch %.0f ms | frames %d", device, what,
                     h.longestMs, h.longestAt, h.hitchMs, h.frames))
        settle(what)
        return h
    }

    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.model }

    private func say(_ line: String) { print("FIRSTTURN \(line)") }

    private func settle(_ what: String) { _ = ReaderReads.settle(app, what, say: say) }
}

import GatefoldCore
import XCTest

/// The first turn after an install is no slower than the turns after it. SwiftUI builds the curl's Metal pipelines the
/// first time it draws it, on main; with the shader cache cold (a new install or update) the first turn paid for them:
/// its longest frame ran 264 to 929 ms on CI's folded Duo and up to 873 ms on its iPad against 107 to 257 ms for the
/// turns after it (probe runs 46609675351, 46638093981). The curl is now drawn once ahead of the turn while the cache
/// is cold (`CurlPrime`). Each test clears the app's shader cache before its launch (`-GatefoldClearMetalCache`), as an
/// install leaves it, then lets the opened page sit as he reads it before turning. Judged by `FirstTurnBar`, against
/// the same launch's later turns, since a simulator's frame times don't carry over to a device. Frames come from the
/// app's own log (`FrameLog`, as the hitch census reads them, `HitchUITests`), and a `FIRSTTURN` line gives the figures.
@MainActor
class FirstTurnUITests: XCTestCase {
    /// Probe only: arguments a subclass adds to every launch.
    var extraArguments: [String] { [] }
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
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum", "-GatefoldClearMetalCache", "YES",
                               "-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31"]
        app.launchArguments += extraArguments
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        guard ReaderReads.opened(app, "the book", say: say) != nil else { return XCTFail("the book opened") }
        // Counted first: the page count runs on the main thread after the open, and would land in the first turn.
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        reads()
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

    /// A book warm behind the shelf, tapped once the shelf is quiet: its first turn is no slower than the turns after
    /// it either.
    func testTheFirstTurnOfABookWarmBehindTheShelfIsNoSlowerThanTheTurnsAfterIt() {
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum", "-GatefoldClearMetalCache", "YES"]
        app.launchArguments += extraArguments
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 60), "the shelf")
        // Every book behind the shelf has its page up.
        let warm = app.descendants(matching: .any)["library.warmReady"].firstMatch
        var looks = 0
        while true {
            let parts = ((warm.value as? String) ?? "").components(separatedBy: " of ").compactMap { Int($0) }
            if parts.count == 2, parts[1] > 0, parts[0] == parts[1] { break }
            looks += 1
            // As long as the shelf's own test waits for its pages: a slow host took 14 to 67 s for one (gatefold#113).
            guard looks < 600 else {
                return XCTFail("the pages behind the shelf up: \(warm.value as? String ?? "none")")
            }
            usleep(300_000)
        }
        // The shelf left to go quiet, as he would look over it before choosing.
        Thread.sleep(forTimeInterval: 8)
        // The book most likely to be tapped: the first behind the shelf.
        let books = (app.descendants(matching: .any)["library.warmBooks"].firstMatch.value as? String) ?? ""
        guard let book = books.split(separator: ",").first else { return XCTFail("a book behind the shelf") }
        say("warm \(warm.value as? String ?? "") (\(books)) after \(looks) looks; tapping \(book)")
        let cover = app.descendants(matching: .any)["book.\(book)"].firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 30), "the book's cover")
        cover.tap()
        guard ReaderReads.opened(app, "the book", say: say) != nil else { return XCTFail("the book opened") }
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        reads()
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

    /// He reads the page he opened before turning it.
    private func reads() { Thread.sleep(forTimeInterval: Self.reading) }
    private static let reading: TimeInterval = 5

    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.model }

    private func say(_ line: String) { print("FIRSTTURN \(line)") }

    private func settle(_ what: String) { _ = ReaderReads.settle(app, what, say: say) }
}

/// Probe only (the red leg): the same tests with nothing drawn ahead of the first turn, as main does.
final class FirstTurnPrimeOffUITests: FirstTurnUITests {
    override var extraArguments: [String] { ["-GatefoldCurlPrime", "none"] }
}

import GatefoldCore
import XCTest

/// The first turn after an install is no slower than the turns after it, with the curl the shipped app draws: Metal's
/// (`LaunchOptions.metalCurl`, PR 2 of gatefold#1048). He turns once his page is ready and read, whether or not the
/// curl's pipeline is made by then, so the test doesn't wait for it either: a turn before it is SwiftUI's fallback, with
/// the RenderBox prepare this curl exists to remove, and every turn of every launch must be Metal's. A launch whose
/// pipeline lost that race fails by name, with when his page was ready and when the pipeline was made
/// (`reader.pageReadyAt`, `reader.metalPipeline`); the fallback's own first-curl cost is the app's telemetry
/// (`first_curl_fallback`), not this bar's. SwiftUI's curl, which every
/// turn was before, builds its Metal pipelines the first time it draws it, on main; with the shader cache cold (a new install or update) the first turn paid for them:
/// its longest frame ran 264 to 929 ms on CI's folded Duo and up to 873 ms on its iPad against 107 to 257 ms for the
/// turns after it (probe runs 46609675351, 46638093981). A curl drawn ahead of the turn in a hidden canvas didn't help
/// once the cache was truly cold: its first turn was slower (median 393 against 266 ms) and it held main itself up to
/// 2722 ms (probe run 47423492860), so the first turn builds them. Each test clears the app's shader cache before its launch (`-GatefoldClearMetalCache`), as an
/// install leaves it, then lets the opened page sit as he reads it before turning. Judged by `FirstTurnBar`, against
/// the same launch's later turns, since a simulator's frame times don't carry over to a device. Frames come from the
/// app's own log (`FrameLog`, as the hitch census reads them, `HitchUITests`), and a `FIRSTTURN` line gives the figures.
/// Three cold launches, judged by their medians: one launch alone failed 1 in 3 on CI's iPad with the curl drawn ahead
/// and without it (probe run 46796136828), a stray frame either way.
@MainActor
final class FirstTurnUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()
    private static let book = "gutenberg-pride-and-prejudice"
    private static let laterTurns = 3
    private static let launches = 3

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testTheFirstTurnOfALaunchIsNoSlowerThanTheTurnsAfterIt() {
        var launches: [FirstTurnBar.Launch] = []
        var lost: [String] = []
        for n in 1...Self.launches {
            guard let launch = coldLaunch(n) else { return }
            launches.append(launch.turns)
            if let race = launch.lost { lost.append(race) }
            print("FIRSTTURN \(device) | launch \(n) | \(FirstTurnBar(first: launch.turns.first, later: launch.turns.later).summary)")
        }
        // Every launch's turns were Metal's: the pipeline was made before his first turn. Judged after all three, so a
        // lost race still reports every launch's race.
        XCTAssertTrue(lost.isEmpty, "every turn was drawn by Metal's curl, its pipeline made before his first turn: \(lost.joined(separator: "; "))")
        let bar = FirstTurnBar(launches: launches)
        print("FIRSTTURN \(device) | \(bar.summary)")
        XCTAssertTrue(bar.passes, "the first turn after launch is no slower than the turns after it: \(bar.summary)")
    }

    /// A launch with the shader cache cleared, as an install leaves it: the opened page read, then the first turn and
    /// the later ones, and whether any turn was SwiftUI's (`lost`, with the race's times).
    private func coldLaunch(_ n: Int) -> (turns: FirstTurnBar.Launch, lost: String?)? {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum", "-GatefoldClearMetalCache", "YES",
                               "-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31", "-GatefoldMetalCurl", "YES"]
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        guard ReaderReads.opened(app, "the book (launch \(n))", say: say) != nil else {
            XCTFail("launch \(n): the book opened")
            return nil
        }
        // Counted first: the page count runs on the main thread after the open, and would land in the first turn.
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        reads()
        let atFirstTurn = mark("reader.metalPipeline")
        guard let first = turn("launch \(n): the first turn") else { return nil }
        var later: [FrameHitches] = []
        for t in 1...Self.laterTurns {
            guard let h = turn("launch \(n): later turn \(t)") else { return nil }
            later.append(h)
        }
        // When the pipeline was made, for the race's report: waited for only after his turns.
        let made = atFirstTurn ?? pipeline() ?? "never, in 900 reads"
        let race = "launch \(n): page ready at \(mark("reader.pageReadyAt") ?? "unknown") s after launch; the curl's pipeline at the first turn \(atFirstTurn ?? "not made"), made \(made)"
        say("\(device) | \(race)")
        let drawn = app.descendants(matching: .any)["reader.turnsDrawn"].firstMatch
        let counts = ((drawn.exists ? drawn.value as? String : nil) ?? "").split(separator: " ").compactMap { Int($0) }
        say("launch \(n): drawn (metal swiftui fade) \(counts)")
        let metalOnly = counts.count == 3 && counts[0] == 1 + Self.laterTurns && counts[1] == 0 && counts[2] == 0
        return (FirstTurnBar.Launch(first: first, later: later), metalOnly ? nil : "\(race); drawn (metal swiftui fade) \(counts)")
    }

    /// A mark's text, or nil before the app makes it: reading a missing element's value fails the test.
    private func mark(_ id: String) -> String? {
        let mark = app.descendants(matching: .any)[id].firstMatch
        return mark.exists ? mark.value as? String : nil
    }

    /// A tap at the right edge, its frames logged through the turn and 2.5 s past it, then the page settled. The turn
    /// is judged by its own frames, from its start until it landed (`FrameHitches.turnFrames`): the log's tail holds
    /// this test's own work after the landing, and its landing check's pictures on main once read as the turn's
    /// longest frame (224 ms against the turn's own 185 ms, main run 47729087291).
    private func turn(_ what: String) -> FrameHitches? {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        guard let text = clock.log(tail: 2.5, during: { edge.tap() }) else {
            XCTFail("\(what): the app's frame log answered")
            return nil
        }
        guard let times = FrameHitches.turnFrames(text) else {
            XCTFail("\(what): the frame log saw the turn start and land within 2.5 s of the tap")
            return nil
        }
        let h = FrameHitches.analyze(times: times)
        let whole = FrameHitches.analyze(times: FrameHitches.parse(text).times)
        print(String(format: "FIRSTTURN %@ | %@ | longest %.0f ms at %.2f s | hitch %.0f ms | frames %d | "
                     + "over the whole log %.0f ms at %.2f s", device, what, h.longestMs, h.longestAt, h.hitchMs,
                     h.frames, whole.longestMs, whole.longestAt))
        settle(what)
        return h
    }

    /// The curl's pipeline once made (`reader.metalPipeline`), waited for in reads after his turns, for the race's report:
    /// at most 3 min, as a fresh simulator's first launch took 27 to 40 s to make it (#1059's verify, probe run
    /// 47644157215). Nil if it never came.
    private func pipeline() -> String? {
        let made = app.descendants(matching: .any)["reader.metalPipeline"].firstMatch
        for read in 1...900 {
            if made.exists { return made.value as? String ?? "made" }
            if AppGone.ended(app, "the curl's pipeline", read: read) { return nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return nil
    }

    /// He reads the page he opened before turning it.
    private func reads() { Thread.sleep(forTimeInterval: Self.reading) }
    private static let reading: TimeInterval = 5

    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.model }

    private func say(_ line: String) { print("FIRSTTURN \(line)") }

    private func settle(_ what: String) { _ = ReaderReads.settle(app, what, say: say) }
}

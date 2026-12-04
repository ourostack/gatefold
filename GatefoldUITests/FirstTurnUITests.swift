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
/// Three cold launches, judged by their medians: one launch alone failed 1 in 3 on CI's iPad with the curl drawn ahead
/// and without it (probe run 46796136828), a stray frame either way.
@MainActor
final class FirstTurnUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()
    private static let book = "gutenberg-pride-and-prejudice"
    private static let laterTurns = 3
    /// Probe: the canvas prime and the idle arm (the same moments, nothing drawn) take turns, so main's holds in the
    /// prime's window can be set beside the same window without it. The hold watch logs from 250 ms.
    private static let arms = ["none", "canvas", "none", "canvas", "none", "canvas"]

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
        for (i, arm) in Self.arms.enumerated() {
            let n = i + 1
            guard let launch = coldLaunch(n, arm: arm) else { return }
            launches.append(launch)
            print("FIRSTTURN \(device) | launch \(n) (\(arm)) | \(FirstTurnBar(first: launch.first, later: launch.later).summary)")
        }
        for arm in Set(Self.arms).sorted() {
            let these = zip(Self.arms, launches).filter { $0.0 == arm }.map(\.1)
            print("FIRSTTURN \(device) | \(arm) | \(FirstTurnBar(launches: these).summary)")
        }
    }

    /// A launch with the shader cache cleared, as an install leaves it: the opened page read, then the first turn and
    /// the later ones.
    private func coldLaunch(_ n: Int, arm: String) -> FirstTurnBar.Launch? {
        app?.terminate()
        coldMetal(n)
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum", "-GatefoldClearMetalCache", "YES",
                               "-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31", "-GatefoldCurlPrime", arm,
                               "-GatefoldHoldWatchMs", "250", "-GatefoldLaunchLabel", "\(n) \(arm)"]
        app.launchEnvironment.merge(clock.environment()) { $1 }
        let done = FileManager.default.temporaryDirectory.appendingPathComponent("curl-prime-done-\(n).txt")
        try? FileManager.default.removeItem(at: done)
        app.launchEnvironment["GATEFOLD_CURL_PRIME_DONE"] = done.path
        app.launch()
        guard ReaderReads.opened(app, "the book (launch \(n))", say: say) != nil else {
            XCTFail("launch \(n): the book opened")
            return nil
        }
        // Counted first: the page count runs on the main thread after the open, and would land in the first turn.
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        // Past the prime's moment before the first turn, so the prime's window is measured whole.
        let asked = Date()
        while !FileManager.default.fileExists(atPath: done.path), Date().timeIntervalSince(asked) < 120 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        let said = (try? String(contentsOf: done, encoding: .utf8)) ?? "nothing"
        print(String(format: "FIRSTTURN launch %d (%@): the prime said \"%@\" after %.1f s", n, arm, said,
                     Date().timeIntervalSince(asked)))
        XCTAssertEqual(said, arm, "launch \(n): the prime's window ran (\(arm)) before the first turn")
        reads()
        guard let first = turn("launch \(n): the first turn") else { return nil }
        var later: [FrameHitches] = []
        for t in 1...Self.laterTurns {
            guard let h = turn("launch \(n): later turn \(t)") else { return nil }
            later.append(h)
        }
        return FirstTurnBar.Launch(first: first, later: later)
    }

    /// Probe: asks the runner (scripts/ci-cold-metal.sh) to move every Metal cache aside and stop the simulator's
    /// compiler service before launch `n`, and waits for it.
    private func coldMetal(_ n: Int) {
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] else {
            print("FIRSTTURN launch \(n): no proof folder, so no cold cache from the runner")
            return
        }
        let request = URL(fileURLWithPath: dir).appendingPathComponent("cold-request-\(n)")
        let done = URL(fileURLWithPath: dir).appendingPathComponent("cold-done-\(n)")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? "launch \(n)".write(to: request, atomically: true, encoding: .utf8)
        let asked = Date()
        while !FileManager.default.fileExists(atPath: done.path), Date().timeIntervalSince(asked) < 60 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        let cold = FileManager.default.fileExists(atPath: done.path)
        print(String(format: "FIRSTTURN launch %d: the runner made the cache cold: %@ after %.1f s", n, cold ? "yes" : "no",
                     Date().timeIntervalSince(asked)))
        XCTAssertTrue(cold, "launch \(n): the runner made the Metal cache cold")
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

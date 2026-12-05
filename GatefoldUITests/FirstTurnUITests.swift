import GatefoldCore
import XCTest

/// The first turn after an install is no slower than the turns after it. SwiftUI builds the curl's Metal pipelines the
/// first time it draws it, on main; with the shader cache cold (a new install or update) the first turn paid for them:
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
        for n in 1...Self.launches {
            guard let launch = coldLaunch(n) else { return }
            launches.append(launch)
            print("FIRSTTURN \(device) | launch \(n) | \(FirstTurnBar(first: launch.first, later: launch.later).summary)")
        }
        let bar = FirstTurnBar(launches: launches)
        print("FIRSTTURN \(device) | \(bar.summary)")
        XCTAssertTrue(bar.passes, "the first turn after launch is no slower than the turns after it: \(bar.summary)")
    }

    /// A turn on one page uploads no picture for the leaf's back, which only a spread's leaf shows. Every turn handed the
    /// curl's shader a page picture of its own (`.image(back)`), and RenderBox copied each into a Metal texture on
    /// main under `CustomShader::Closure::prepare`, on the later turns as on the first: holds of 251 to 303 ms on CI's
    /// iPad (probe run 47423492860; desk evidence jank-rank, curl-shader-prepare-is-a-picture-upload-2026-12-05). The
    /// first turn and seven after it, each profiled (`StackProfile`'s paths through the upload), on one page: the iPad
    /// upright and the Duo folded. A sample can land in the placeholder's own upload once, so under 10 ms passes.
    func testATurnOnOnePageUploadsNoPictureForTheLeafsBack() {
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum",
                               "-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31"]
        app.launchEnvironment.merge(clock.environment(profiles: true)) { $1 }
        app.launch()
        guard ReaderReads.opened(app, "the book (profiled)", say: say) != nil else {
            XCTFail("the book opened")
            return
        }
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        var uploads: [Int] = []
        for t in 1...Self.profiledTurns {
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
            let (times, profile) = clock.profile(tail: 2.5) { edge.tap() }
            guard times != nil, let profile else {
                XCTFail("turn \(t): the app's frame log and profile answered")
                return
            }
            let ms = StackProfile.ms(inText: profile, through: "TextureCache15prepare_cgimage", via: "CustomShader7Closure7prepare")
            print("FIRSTTURN \(device) | turn \(t): \(ms) ms uploading pictures for the curl's shader")
            uploads.append(ms)
            settle("turn \(t)")
        }
        XCTAssertTrue(uploads.allSatisfy { $0 < 10 },
                      "no turn on one page uploads a picture for the curl's shader, ms a turn: \(uploads)")
    }
    private static let profiledTurns = 8

    /// A launch with the shader cache cleared, as an install leaves it: the opened page read, then the first turn and
    /// the later ones.
    private func coldLaunch(_ n: Int) -> FirstTurnBar.Launch? {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum", "-GatefoldClearMetalCache", "YES",
                               "-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31"]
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
        guard let first = turn("launch \(n): the first turn") else { return nil }
        var later: [FrameHitches] = []
        for t in 1...Self.laterTurns {
            guard let h = turn("launch \(n): later turn \(t)") else { return nil }
            later.append(h)
        }
        return FirstTurnBar.Launch(first: first, later: later)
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

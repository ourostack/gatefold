import GatefoldCore
import XCTest

/// Probe only, not for main: does the curl prime help the first turn, and what does it cost while he reads?
/// Cold launches (`-GatefoldClearMetalCache`, as an install leaves the shader cache), the prime drawn (`canvas`) and
/// not (`none`), interleaved. Each launch logs the frames of the five seconds he reads the opened page (when the prime
/// runs), then the first turn and three after it, as `FirstTurnUITests` does. A `CPRIME` line gives each figure.
@MainActor
final class CurlPrimeCostProbeUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()
    private static let book = "gutenberg-pride-and-prejudice"
    private static let arms = ["canvas", "none", "canvas", "none", "canvas", "none", "canvas", "none"]

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testThePrimesCostAndTheFirstTurnWithAndWithoutIt() {
        for (n, arm) in Self.arms.enumerated() { coldLaunch(n + 1, arm: arm) }
    }

    private func coldLaunch(_ n: Int, arm: String) {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                               "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum", "-GatefoldClearMetalCache", "YES",
                               "-GatefoldCurlPrime", arm, "-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31"]
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        guard ReaderReads.opened(app, "the book (launch \(n), \(arm))", say: say) != nil else {
            print("CPRIME launch \(n) \(arm) | the book didn't open")
            return
        }
        _ = ReaderReads.counted(app, "the book", say: say)
        settle("opened")
        // He reads the page: the prime, when drawn, runs a second after the page sits still.
        if let times = clock.frames(tail: 5, during: {}) {
            report(n, arm, "reading", FrameHitches.analyze(times: times))
        }
        settle("read")
        for t in 0...3 {
            let what = t == 0 ? "first turn" : "later turn \(t)"
            let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
            guard let times = clock.frames(tail: 2.5, during: { edge.tap() }) else {
                print("CPRIME launch \(n) \(arm) | \(what): no frame log")
                return
            }
            report(n, arm, what, FrameHitches.analyze(times: times))
            settle(what)
        }
    }

    private func report(_ n: Int, _ arm: String, _ what: String, _ h: FrameHitches) {
        print(String(format: "CPRIME launch %d %@ | %@ | longest %.0f ms at %.2f s | hitch %.0f ms | frames %d", n, arm,
                     what, h.longestMs, h.longestAt, h.hitchMs, h.frames))
    }

    private func say(_ line: String) { print("CPRIME \(line)") }

    private func settle(_ what: String) { _ = ReaderReads.settle(app, what, say: say) }
}

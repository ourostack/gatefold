import GatefoldCore
import XCTest

/// Probe only (not for merging): where the first turn's long frame comes from. Two cold launches (shader cache cleared,
/// as an install leaves it) each turn Pride and Prejudice four times, close it and turn Alice three times; a warm launch
/// then turns Pride and Prejudice three times. The main-thread watch samples every hold of 300 ms or more
/// (`-GatefoldWatchFine`), so reader.log names what main ran.
@MainActor
final class FirstTurnProbeUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { app?.terminate() }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
    private func say(_ line: String) { print("FTPROBE \(line)") }
    private func settle(_ what: String) { _ = ReaderReads.settle(app, what, say: say) }

    func testWhereTheFirstTurnsLongFrameComesFrom() {
        for n in 1...3 {
            let cold = n < 3
            app?.terminate()
            app = XCUIApplication()
            app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                                   "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                                   "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum", "-GatefoldWatchFine", "YES",
                                   "-GatefoldClearMetalCache", cold ? "YES" : "NO",
                                   "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
            app.launchEnvironment.merge(clock.environment()) { $1 }
            app.launch()
            say("launch \(n) \(cold ? "cold" : "warm")")
            guard open("launch \(n) pride") else { continue }
            for t in 0..<(cold ? 4 : 3) { turn("launch \(n) pride turn \(t)") }
            guard cold else { continue }
            // Then another book in the same launch.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap()
            let close = el("reader.close")
            guard close.waitForExistence(timeout: 20) else { XCTFail("launch \(n): the controls came up"); continue }
            close.tap()
            let alice = el("book.gutenberg-alice-in-wonderland")
            guard alice.waitForExistence(timeout: 30) else { XCTFail("launch \(n): the shelf shows Alice"); continue }
            alice.tap()
            guard open("launch \(n) alice") else { continue }
            for t in 0..<3 { turn("launch \(n) alice turn \(t)") }
        }
    }

    private func open(_ what: String) -> Bool {
        guard ReaderReads.opened(app, what, say: say) != nil else { XCTFail("\(what): the book opened"); return false }
        _ = ReaderReads.counted(app, what, say: say)
        settle(what)
        Thread.sleep(forTimeInterval: 5)
        return true
    }

    private func turn(_ what: String) {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5))
        guard let times = clock.frames(tail: 2.5, during: { edge.tap() }) else { XCTFail("\(what): frame log"); return }
        let h = FrameHitches.analyze(times: times)
        say(String(format: "%@ | longest %.0f ms at %.2f s | hitch %.0f ms | frames %d", what, h.longestMs, h.longestAt, h.hitchMs, h.frames))
        settle(what)
    }
}

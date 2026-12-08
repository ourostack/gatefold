import XCTest
import UIKit

/// A switch to Scroll lifts its cover about as soon as a switch back to pages does. On CI's iPad on its side, the switch
/// to Scroll held its cover 10.6 s (main run 47729087291, ipad-place-jumps) while a change of type in pages took 0.4 s
/// at the median and 1.1 s at most (73 reflows in that run): the restore waited the whole 8 s for two columns that
/// Scroll never lays out. Each switch is timed by the app's own clock, from its reflow's start to its page shown
/// (`reader.reflowShown`): the test's own reads add the sheet closing and XCUITest's queries, which on CI's Duo came to
/// 4.3 to 5.7 s around reflows that had settled before the first read (dispatch 47761432830). The bar is the same
/// runner's own switch to pages, plus a margin.
@MainActor
final class ScrollSwitchUITests: XCTestCase {
    private var app: XCUIApplication!

    /// What a switch to Scroll may take beyond the switch back to pages in the same round. Temporary: a switch to Scroll
    /// loads its chapter again in a new spread, and that load's request waited 1.3 s to reach the server (gatefold#94),
    /// so the switch to Scroll took 0.9 to 1.9 s longer than the switch to pages on CI's iPad and Duo (dispatch
    /// 47766501810), against 10.6 s before this fix. Main doesn't meet 1 s yet (gatefold#1156).
    private static let margin: TimeInterval = 2.5

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // The iPad on its side lays out a spread: the two columns Scroll was waited on for.
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    func testTheSwitchToScrollLiftsItsCoverAsSoonAsTheSwitchToPages() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
            "-GatefoldTheme", "daylight", "-GatefoldPageTurn", "curl",
        ]
        app.launch()
        let ready = el("reader.pageReady")
        var reads = 0
        while !(ready.exists && (ready.value as? String) == "1"), reads < ReaderReads.coverReads {
            if AppGone.ended(app, "the opening page", read: reads) { return }
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(ready.exists && (ready.value as? String) == "1", "the page showed")
        _ = ReaderReads.settle(app, "the opening page") { print("SCROLLSWITCH \($0)") }
        var rounds: [(scroll: TimeInterval, pages: TimeInterval)] = []
        for round in 1...3 {
            guard let scroll = timedSwitch(to: "Scroll", "round \(round)'s switch to Scroll"),
                  let pages = timedSwitch(to: "Curl", "round \(round)'s switch to pages") else { return }
            print("SCROLLSWITCH round \(round): covered in Scroll \(Int(scroll * 1000)) ms, in pages \(Int(pages * 1000)) ms")
            rounds.append((scroll, pages))
        }
        for (i, r) in rounds.enumerated() {
            XCTAssertLessThanOrEqual(r.scroll, r.pages + Self.margin,
                                     "round \(i + 1): the switch to Scroll kept its cover \(Int(r.scroll * 1000)) ms, the switch to pages \(Int(r.pages * 1000)) ms; the bar is the switch to pages plus \(Self.margin) s")
        }
    }

    /// Picks `style` in the page turn menu and returns the seconds its reflow kept the page covered, by the app's clock
    /// (`reader.reflowShown`); nil when it never settled (the failure says so).
    private func timedSwitch(to style: String, _ what: String) -> TimeInterval? {
        let contents = app.buttons["reader.contents"]
        var taps = 0
        while !contents.waitForExistence(timeout: 5), taps < 3 {
            taps += 1
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(contents.exists, "\(what): a tap brings up the controls")
        el("reader.appearance").tap()
        let turnStyle = el("appearance.pageTurn")
        XCTAssertTrue(turnStyle.waitForExistence(timeout: 5), "\(what): the look sheet offers the page turn")
        turnStyle.tap()
        let choice = app.buttons[style].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "\(what): the page turn menu offers \(style)")
        let before = ReaderReads.reflowNumber(app)
        let tapped = Date()
        choice.tap()
        let close = app.buttons["appearance.close"].exists ? app.buttons["appearance.close"] : app.buttons["appearance.back"]
        if close.exists { close.tap() } else { el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap() }
        guard ReaderReads.reflowSettled(app, since: before, what, say: { print("SCROLLSWITCH \($0)") }) != nil else {
            XCTFail("\(what): its reflow (newer than \(before)) never settled")
            return nil
        }
        let read = Date().timeIntervalSince(tapped)
        let shown = ((el("reader.reflowShown").value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
        guard shown.count == 2, shown[0] > before else {
            XCTFail("\(what): its reflow settled, but reader.reflowShown names no reflow newer than \(before) (\(shown))")
            return nil
        }
        print("SCROLLSWITCH \(what): reflow \(shown[0]) covered \(shown[1]) ms by the app's clock, read settled \(Int(read * 1000)) ms after the tap")
        _ = ReaderReads.settle(app, "\(what)'s page") { print("SCROLLSWITCH \($0)") }
        return TimeInterval(shown[1]) / 1000
    }
}

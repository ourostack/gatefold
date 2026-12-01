import UIKit
import XCTest

/// PROBE only, never merged: five search jumps within the chapter he reads, each tapped with the keyboard up, as when he
/// has just typed his words. The app logs each jump's time from the tap to its words on screen, and main's gaps after the
/// tap (`PROBE tap` in reader.log). Opens at 0.27, inside h-4 (Chapters XVII-XVIII), and searches "Wickham": 41 of its
/// first 55 results are in h-4 (probe run 46685892098).
@MainActor
final class TapToWordsProbeUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Places in h-4's run of results, from its first: far apart, so each jump leaves the page of the one before.
    private static let steps = [10, 30, 3, 25, 8]

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    func testFiveSearchJumpsWithinTheChapter() { jumps(resignFirst: false) }

    /// The same, with editing ended in the result's tap before the sheet is dismissed.
    func testFiveSearchJumpsWithinTheChapterKeyboardResignedFirst() { jumps(resignFirst: true) }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var shownFile: String { String(((el("reader.shownPlace").value as? String) ?? "").split(separator: "@").first ?? "") }

    @discardableResult
    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 0..<reads {
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func say(_ s: String) { print("TAPTOWORDS \(s)") }

    private func jumps(resignFirst: Bool) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.27",
        ] + (resignFirst ? ["-GatefoldProbeResignFirst", "YES"] : [])
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { say($0) }
        let chapter = shownFile
        say("reading \(chapter), resign first \(resignFirst)")
        guard chapter.contains("h-4") else { return XCTFail("opened in h-4, not \(chapter)") }
        let results = app.buttons.matching(identifier: "search.result")
        let inChapter = NSPredicate(format: "value CONTAINS %@", chapter)
        var jumped = 0
        for (n, step) in Self.steps.enumerated() {
            let search = el("reader.search")
            for _ in 0..<4 where !search.exists {
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                readsUntil(reads: 10) { search.exists }
            }
            guard search.exists else { return XCTFail("jump \(n + 1): the controls offer Search") }
            search.tap()
            let field = app.searchFields.firstMatch
            guard field.waitForExistence(timeout: 30) else { return XCTFail("jump \(n + 1): the search field is up") }
            field.tap()
            if !readsUntil(reads: 10, { results.firstMatch.exists }) { field.typeText("Wickham") }
            guard readsUntil(reads: 300, { results.firstMatch.exists }) else { return XCTFail("jump \(n + 1): search found Wickham") }
            readsUntil(reads: 5) { false }  // The list comes to rest.
            var first: Int?
            for _ in 0..<12 where first == nil {
                first = results.matching(inChapter).allElementsBoundByIndex
                    .compactMap { ($0.value as? String)?.split(separator: "#").last.flatMap { Int($0) } }.min()
                if first == nil { app.swipeUp() }
            }
            guard let first else { return XCTFail("jump \(n + 1): a result in \(chapter)") }
            let want = "\(chapter)#\(first + step)"
            let target = results.matching(NSPredicate(format: "value ENDSWITH %@", want)).firstMatch
            let window = app.windows.firstMatch.frame
            var swipes = 0
            while !(target.exists && target.isHittable && window.contains(target.frame)), swipes < 14 {
                if target.exists, target.frame.minY < window.midY { app.swipeDown() } else { app.swipeUp() }
                swipes += 1
            }
            // The keyboard up at the tap, as when he has just typed: a swipe through the list can put it down.
            if app.keyboards.count == 0 {
                field.tap()
                readsUntil(reads: 5) { app.keyboards.count > 0 }
            }
            guard target.exists, target.isHittable else { say("jump \(n + 1): result \(want) not in reach"); continue }
            readsUntil(reads: 3) { false }
            say("jump \(n + 1): tapping \(want), keyboards \(app.keyboards.count)")
            let tapped = Date()
            target.tap()
            let landing = el("reader.jumpLanding")
            let landed = readsUntil(reads: 300) { (landing.value as? String ?? "").hasPrefix("search: ") }
            say(String(format: "jump %d: landed %@ in %@, %.1f s after the tap (test's clock): %@", n + 1, landed ? "yes" : "no",
                       shownFile, Date().timeIntervalSince(tapped), landing.value as? String ?? ""))
            _ = ReaderReads.settle(app, "jump \(n + 1)'s page") { say($0) }
            if landed { jumped += 1 }
        }
        XCTAssertEqual(jumped, Self.steps.count, "every search jump within the chapter was made")
    }
}

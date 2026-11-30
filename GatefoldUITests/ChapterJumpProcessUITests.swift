import UIKit
import XCTest

/// A Contents jump to another chapter loads that chapter in the web view the old chapter was in, so its page process is
/// already running. With a new web view for each chapter, the chapter waited on a cold page process before it was even
/// asked for: on the iPad simulator, 0.9 to 1 s to launch it and 2.9 to 4.9 s more, and the jump arrived 4.5 to 7.9 s
/// after it began (run 46342268336). Judged by which web view shows the page (`reader.pageWebView`), not by time; the
/// time is printed for the record. The web view is the one shown just before the tap: a reflow can replace the page's
/// navigator after the open, and with it the web view.
@MainActor
final class ChapterJumpProcessUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var webViewProbe: String { (el("reader.pageWebView").value as? String) ?? "" }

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

    /// "<file> in web view <n>" split in two.
    private func parts(_ probe: String) -> (file: String, webView: String)? {
        let halves = probe.components(separatedBy: " in web view ")
        return halves.count == 2 ? (halves[0], halves[1]) : nil
    }

    func testAJumpToAnotherChapterKeepsItsWebView() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52",
        ]
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("CHAPTERJUMP \($0)") }
        let shown = readsUntil(reads: 60) { parts(webViewProbe) != nil }
        XCTAssertTrue(shown.ok, "the page said which web view shows it\(shown.hung ? " (hang guard)" : "")")
        print("CHAPTERJUMP opened on \(webViewProbe)")

        for jump in 1...2 {
            for _ in 0..<4 where !app.buttons["reader.contents"].exists {
                el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                _ = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
            }
            XCTAssertTrue(app.buttons["reader.contents"].exists, "the controls came up for jump \(jump)")
            app.buttons["reader.contents"].tap()
            let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
            let up = readsUntil(reads: 60) { rows.firstMatch.exists }
            XCTAssertTrue(up.ok, "Contents opened for jump \(jump)\(up.hung ? " (hang guard)" : "")")
            let window = app.windows.firstMatch.frame
            // A row well inside the list, a few chapters from his: another file, never his own.
            let inView = rows.allElementsBoundByIndex.filter { window.insetBy(dx: 0, dy: 120).contains($0.frame) }
            guard let row = jump == 1 ? inView.last : inView.first else { XCTFail("a chapter row in view for jump \(jump)"); return }
            let was = webViewProbe
            let tapped = Date()
            row.tap()
            let arrived = readsUntil(reads: 300) { webViewProbe != was && parts(webViewProbe)?.file != parts(was)?.file }
            let seconds = Date().timeIntervalSince(tapped)
            print("CHAPTERJUMP jump \(jump): \(was) -> \(webViewProbe), \(String(format: "%.1f", seconds)) s after the tap")
            XCTAssertTrue(arrived.ok, "jump \(jump) arrived in another chapter\(arrived.hung ? " (hang guard)" : "")")
            XCTAssertEqual(parts(webViewProbe)?.webView, parts(was)?.webView,
                           "jump \(jump) to \(parts(webViewProbe)?.file ?? "?") kept the web view of the chapter it left")
            _ = ReaderReads.settle(app, "jump \(jump)'s page") { print("CHAPTERJUMP \($0)") }
        }
    }
}

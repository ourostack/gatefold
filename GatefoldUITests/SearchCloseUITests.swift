import UIKit
import XCTest

/// The search sheet ends editing before it closes, on a result's tap and on its X (gatefold#871). Closed with the
/// keyboard still up, the sheet laid itself out again as the keyboard started down, and main was held 1.2 to 1.4 s
/// before the jump could move the page. Ending editing first cut the hold's median from 1744 to 1239 ms over five
/// search jumps on CI's iPad (probe run 46855634455). `reader.searchClose` says whether the newest close found the
/// field still editing; it sits on the reader, which stays up after the sheet has gone.
@MainActor
final class SearchCloseUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { return (false, read, true) }
            if done() { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads, false)
    }

    func testTheSearchSheetEndsEditingBeforeItCloses() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.27",
        ]
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("SEARCHCLOSE \($0)") }
        let closed = el("reader.searchClose")
        XCTAssertTrue(closed.exists, "the reader reports the search sheet's closes")

        // A result tapped just after typing, the keyboard still up.
        let results = app.buttons.matching(identifier: "search.result")
        typeInSearch("Wickham", "the result's tap")
        XCTAssertTrue(readsUntil(reads: 300) { results.firstMatch.exists && results.firstMatch.isHittable }.ok, "search found Wickham")
        XCTAssertGreaterThan(app.keyboards.count, 0, "the keyboard is up as the result is tapped")
        results.firstMatch.tap()
        XCTAssertTrue(readsUntil(reads: 600) { ((el("reader.jumpLanding").value as? String) ?? "").hasPrefix("search: ") }.ok,
                      "the result's jump landed")
        XCTAssertEqual(closed.value as? String, "ended", "a result's tap closed the sheet with its field still editing")
        _ = ReaderReads.settle(app, "the result's page") { print("SEARCHCLOSE \($0)") }

        // The X, just after typing.
        typeInSearch("Darcy", "the X")
        XCTAssertGreaterThan(app.keyboards.count, 0, "the keyboard is up as the X is tapped")
        el("search.close").tap()
        XCTAssertTrue(readsUntil(reads: 100) { !el("search.close").exists }.ok, "the X closed the sheet")
        XCTAssertEqual(closed.value as? String, "ended", "the X closed the sheet with its field still editing")
    }

    /// Opens Search from the controls and types `words`, leaving the keyboard up.
    private func typeInSearch(_ words: String, _ what: String) {
        let search = el("reader.search")
        for _ in 0..<4 where !search.exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 10) { search.exists }
        }
        XCTAssertTrue(search.exists, "\(what): the controls offer Search")
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "\(what): the search field is up")
        field.tap()
        XCTAssertTrue(readsUntil(reads: 25) { app.keyboards.count > 0 }.ok, "\(what): the keyboard came up")
        field.typeText(words)
    }
}

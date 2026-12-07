import UIKit
import XCTest

/// Search works by its keyboard and for VoiceOver: the field takes words, Return puts the keyboard away and keeps the
/// results, its clear button empties the field and the list, and an accessibility audit of the sheet finds nothing
/// wrong with its title, field, Close or results. It keeps the sheet's pictures, empty and with results, as a pull
/// request's proof.
@MainActor
final class SearchFieldUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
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

    /// The screen as it is now, kept with the shard's logs (a passing shard uploads no result bundle).
    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("search-\(name).png"))
    }

    func testSearchWorksByKeyboardAndVoiceOver() throws {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.27",
        ]
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("SEARCHFIELD \($0)") }

        let search = el("reader.search")
        for _ in 0..<4 where !search.exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 10) { search.exists }
        }
        XCTAssertTrue(search.exists, "the controls offer Search")
        search.tap()

        // What VoiceOver reads: the field by its prompt, Close by name.
        let field = app.searchFields.firstMatch
        guard field.waitForExistence(timeout: 30) else {
            XCTFail("the search field is up (text fields: \(app.textFields.count), Close: \(el("search.close").exists))")
            return
        }
        let close = el("search.close")
        XCTAssertTrue(readsUntil(reads: 30) { close.exists && close.isHittable }.ok, "Close is up")
        XCTAssertEqual(field.placeholderValue, "Words in this book", "the field says what it searches")
        XCTAssertEqual(close.label, "Close", "Close says what it does")
        XCTAssertTrue(app.staticTexts["Search"].exists, "the sheet is titled Search")
        print("SEARCHFIELD field \(field.frame), close \(close.frame), keyboards \(app.keyboards.count)")
        shot("open")
        audit("as it opens")

        // The keyboard: words in, results out, Return puts the keyboard away and keeps them.
        field.tap()
        XCTAssertTrue(readsUntil(reads: 25) { app.keyboards.count > 0 }.ok, "the keyboard came up")
        field.typeText("Darcy")
        let results = app.buttons.matching(identifier: "search.result")
        XCTAssertTrue(readsUntil(reads: 300) { results.firstMatch.exists }.ok, "search found Darcy")
        field.typeText("\n")
        XCTAssertTrue(readsUntil(reads: 25) { app.keyboards.count == 0 }.ok, "Return put the keyboard away")
        XCTAssertGreaterThan(results.count, 0, "the results stayed after Return")
        XCTAssertEqual(field.value as? String, "Darcy", "the field kept its words after Return")
        print("SEARCHFIELD results \(results.count), keyboards \(app.keyboards.count)")
        shot("results")
        audit("with results")

        // The clear button empties the field and the list.
        let clear = field.buttons.firstMatch
        XCTAssertTrue(clear.exists, "the field offers a clear button while it holds words")
        clear.tap()
        XCTAssertTrue(readsUntil(reads: 50) { !results.firstMatch.exists }.ok, "clearing the field cleared the results")
        let left = (field.value as? String) ?? ""
        XCTAssertTrue(left.isEmpty || left == field.placeholderValue, "the field is empty after its clear button (\(left))")

        close.tap()
        XCTAssertTrue(readsUntil(reads: 50) { !close.exists }.ok, "Close closed the sheet")
    }

    /// An accessibility audit of what the sheet shows: its title, field, Close and results. Issues on the page under
    /// the sheet are printed, not judged here.
    private func audit(_ when: String) {
        let ours: Set<String> = ["search.close", "search.result"]
        do {
            try app.performAccessibilityAudit { issue in
                let element = issue.element
                let mine = element.map { ours.contains($0.identifier) || $0.elementType == .searchField
                    || ($0.elementType == .staticText && $0.label == "Search") } ?? false
                print("SEARCHFIELD audit \(when): \(mine ? "judged" : "not ours") \(issue.auditType) "
                    + "\(issue.compactDescription) on \(element.map { "\($0.elementType.rawValue) \($0.identifier) '\($0.label)' \($0.frame)" } ?? "nothing"): "
                    + issue.detailedDescription)
                return !mine
            }
        } catch {
            XCTFail("the accessibility audit \(when) found an issue in Search: \(error)")
        }
    }
}

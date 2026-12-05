import XCTest

/// A turn within a chapter pictures the page beneath once, for the leaf's underside, and takes no pictures only to judge
/// whether that page has settled: the page says it is ready (`waitForReadyPage`). On CI's iPad those judging pictures
/// held main a median 127 ms a turn, and every turn in which one held it 250 ms or more had a frame of 250 ms or more
/// (63 of 63, main runs 47069939603, 47122028682 and 47203244691). And no turn shows a page that wasn't ready: once
/// each turn has come to rest, the screen's copy of the page (`screenCopy`) is neither bare nor black, and its words are
/// the ones the leaf uncovered. Counts only, never words.
@MainActor
final class TurnPicturesUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// The numbers in a tally mark, in order ("turns 4 used 4 judging 0 ..." reads [4, 4, 0, ...]).
    private func counts(_ id: String) -> [Int] {
        ((el(id).value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    /// The quiet method's seam (`-GatefoldQuietTurns`): after one tap the reader turns by itself, so a test can sleep
    /// through the turns it times, with no input or query of its own under way.
    func testAfterOneTapTheReaderTakesItsQuietTurnsByItself() {
        let quiet = 3
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldQuietTurns", "\(quiet)",
        ]
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("QUIETTURNS \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("QUIETTURNS \($0)") }.words.isEmpty,
                       "the opened page showed words")
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        // Quiet: no query while the reader turns. Each turn starts 1.5 s after the last landed.
        Thread.sleep(forTimeInterval: Double(quiet + 1) * 5)
        // Then judged in reads, never seconds: a starved runner's turns take longer (gatefold#166).
        var reads = 0
        while (counts("reader.turnLandings").first ?? 0) < quiet + 1, reads < 600 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        let line = "QUIETTURNS landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        // No more after them: the count holds.
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "the reader stopped after its \(quiet): \(line)")
    }

    func testATurnWithinAChapterPicturesItsPageOnceAndShowsItReady() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
        ]
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("TURNPICTURES \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("TURNPICTURES \($0)") }.words.isEmpty,
                       "the opened page showed words")
        let page = el("reader.page")
        let turns = 4
        for turn in 1...turns {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            // Judged in reads, never seconds: a starved runner's queries take seconds (gatefold#166).
            var reads = 0
            while (counts("reader.turnLandings").first ?? 0) < turn, reads < 600 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                reads += 1
            }
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, turn, "turn \(turn) landed")
        }
        // turns, used, judging, fallbacks, fallback judging
        let pictures = counts("reader.turnPictures")
        // landed, bare, black, words differ, unlike the screen
        let landings = counts("reader.turnLandings")
        let line = "TURNPICTURES pictures \(el("reader.turnPictures").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(pictures.count, 5, "every turn's pictures were counted: \(line)")
        XCTAssertEqual(landings.count, 5, "every landing was checked: \(line)")
        guard pictures.count == 5, landings.count == 5 else { return }
        XCTAssertEqual(pictures[0], turns, "each turn pictured its page beneath: \(line)")
        XCTAssertEqual(pictures[2], 0, "a turn the page said was ready took no pictures only to judge it: \(line)")
        XCTAssertLessThan(pictures[3], turns, "at least one turn took the page's ready answer, so the check means something: \(line)")
        XCTAssertEqual(landings[1], 0, "no turn came to rest on a bare page: \(line)")
        XCTAssertEqual(landings[2], 0, "no turn came to rest on a black page: \(line)")
        XCTAssertEqual(landings[3], 0, "every turn's page showed the words the leaf uncovered: \(line)")
    }
}

import XCTest

/// gatefold#991's A/B on one runner. A runner's own speed moved a turn's picture more than #991 does (a median of 17 ms
/// on one runner, 90 to 160 ms on others), so separate runs can't compare the two: this test alternates launches that
/// keep each picture as its web view gave it with launches that draw every picture again on the paper, as before
/// (`-GatefoldTurnPicturesArm`), over the same turns, in the order kept, redrawn, redrawn, kept, kept, redrawn. The
/// reader's log names each launch's arm; tools compare the arms' turn pictures and turn frames. A third arm, `quiet`,
/// keeps its pictures, and after one tap the app takes its other seven turns by itself with nothing asked of it, to size
/// what the test's own taps and reads cost a turn's frames (XCUITest resolves the page again during each tap). Not on main
/// (scripts/ci-shards.unrun): a probe places it in a shard and dispatches it.
@MainActor
final class TurnPicturesABUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func counts(_ id: String) -> [Int] {
        ((el(id).value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    func testAKeptPictureAgainstARedrawnOneOnTheSameRunner() {
        let arms = ["kept", "redrawn", "quiet", "quiet", "redrawn", "kept", "kept", "quiet", "redrawn"]
        let turns = 8
        for (launch, arm) in arms.enumerated() {
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTurnPicturesArm", arm,
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
            ]
            app.launch()
            guard ReaderReads.opened(app, "the book, launch \(launch + 1)", say: { print("TURNAB \($0)") }) != nil else {
                XCTFail("launch \(launch + 1) (\(arm)): the book never opened")
                continue
            }
            _ = ReaderReads.settle(app, "the opened page, launch \(launch + 1)") { print("TURNAB \($0)") }
            let page = el("reader.page")
            for turn in 1...turns {
                if arm != "quiet" || turn == 1 { page.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap() }
                // The app takes the rest of its turns by itself (1.5 s after each landing): one tap, then nothing
                // asked of the app until they are done, then the reads below.
                if arm == "quiet", turn == 1 { RunLoop.current.run(until: Date().addingTimeInterval(35)) }
                var reads = 0
                while (counts("reader.turnLandings").first ?? 0) < turn, reads < 600 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                    reads += 1
                }
            }
            // turns, used, judging, fallbacks, fallback judging, redrawn; landed, bare, black, words differ, unlike
            let pictures = counts("reader.turnPictures"), landings = counts("reader.turnLandings")
            let line = "TURNAB launch \(launch + 1) arm \(arm) pictures \(el("reader.turnPictures").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            guard pictures.count == 6, landings.count == 5 else {
                XCTFail("launch \(launch + 1) (\(arm)): its tallies were unread: \(line)")
                continue
            }
            XCTAssertEqual(landings[0], turns, "every turn landed: \(line)")
            XCTAssertEqual(Array(landings[1...3]), [0, 0, 0], "no turn came to rest bare, black or on other words: \(line)")
            XCTAssertEqual(pictures[5], arm == "redrawn" ? pictures[0] - pictures[3] : 0,
                           "the \(arm) arm drew again \(arm == "redrawn" ? "every" : "none") of its turns' pictures: \(line)")
        }
    }
}

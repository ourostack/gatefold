import XCTest

/// Probe (turn uploads): how many pictures each quiet turn uploads, and what main spends the turns doing, in the
/// unoptimized build (-Onone) and the optimized one (-O). Each launch runs the `count` arm (`-GatefoldTurnPicturesArm`):
/// the reader counts the simulator's texture uploads and page signatures inside each turn's frames and between turns
/// (`ProbeCounts`), and profiles main every 2 ms from the first turn to the last landing (`RWPROF` lines). Each launch:
/// one tap, then the reader's own 7 quiet turns while the test sleeps and asks nothing. The job runs this test once per
/// build in the order -Onone, -O, -O, -Onone, on one runner. Not on main: a probe places it in a shard. The test keeps
/// the render-wait probe's name, which the shard records hold.
@MainActor
final class TurnRenderWaitUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func counts(_ id: String) -> [Int] {
        ((el(id).value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    func testTheRenderServerWaitAtFullAndQuarterPixels() {
        let arms = ["count", "count"]
        let quiet = 7
        for (launch, arm) in arms.enumerated() {
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTurnPicturesArm", arm,
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldQuietTurns", "\(quiet)",
            ]
            app.launch()
            guard ReaderReads.opened(app, "the book, launch \(launch + 1)", say: { print("TURNRS \($0)") }) != nil else {
                XCTFail("launch \(launch + 1) (\(arm)): the book never opened")
                continue
            }
            _ = ReaderReads.settle(app, "the opened page, launch \(launch + 1)") { print("TURNRS \($0)") }
            print("TURNRS launch \(launch + 1) arm \(arm) taps")
            Thread.sleep(forTimeInterval: 2)
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            // Quiet: no query while the reader turns. Each turn starts 1.5 s after the last landed.
            Thread.sleep(forTimeInterval: 26)
            var reads = 0
            while (counts("reader.turnLandings").first ?? 0) < quiet + 1, reads < 600 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                reads += 1
            }
            let line = "TURNRS launch \(launch + 1) arm \(arm) pictures \(el("reader.turnPictures").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        }
    }
}

import XCTest

/// Probe (render-server wait): what main waits for in a turn's page pictures. Quiet turns' worst frame tracks the
/// pictures' time waiting on the render server (r = 0.81 over 21 turns; desk evidence jank-rank, README). This test
/// alternates launches whose pictures ask for every pixel (`full`, main's) with launches that ask for a quarter of them
/// (`quarter`, `-GatefoldTurnPicturesArm`), in the order full, quarter, quarter, full, full, quarter, on one runner.
/// Each launch: one tap, then the reader's own 7 quiet turns while the test sleeps and asks nothing. Before the tap it
/// prints `TURNRS sample launch <n> arm <arm>`, and the job's sampler (scripts/probe-render-sampler.sh) samples the
/// simulator's render server and the app for the next 30 s. Not on main: a probe places it in a shard.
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
        let arms = ["full", "quarter", "quarter", "full", "full", "quarter"]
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
            print("TURNRS sample launch \(launch + 1) arm \(arm)")
            // The sampler polls ui.log each half second: give it time to start before the tap.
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

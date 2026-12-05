import XCTest

/// Probe (leaf A/B; not for main): the same runner's quiet turns with the leaf made before each turn (`ready`) and
/// pictured at the turn's start as before (`taken`, `-GatefoldTurnPicturesArm`), in the order taken, ready, ready,
/// taken, taken, ready. Each launch: one tap, then the reader's own 7 quiet turns while the test sleeps and asks nothing.
@MainActor
final class LeafReadyABUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func counts(_ id: String) -> [Int] {
        let mark = el(id)
        guard mark.exists else { return [] }
        return ((mark.value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    func testReadyAgainstTakenLeaves() {
        let arms = ["taken", "ready", "ready", "taken", "taken", "ready"]
        let quiet = 7
        for (launch, arm) in arms.enumerated() {
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTurnPicturesArm", arm,
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldQuietTurns", "\(quiet)",
            ]
            app.launch()
            guard ReaderReads.opened(app, "the book, launch \(launch + 1)", say: { print("LEAFAB \($0)") }) != nil else {
                XCTFail("launch \(launch + 1) (\(arm)): the book never opened")
                continue
            }
            _ = ReaderReads.settle(app, "the opened page, launch \(launch + 1)") { print("LEAFAB \($0)") }
            Thread.sleep(forTimeInterval: 2)
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: 26)
            var reads = 0
            while (counts("reader.turnLandings").first ?? 0) < quiet + 1, reads < 600 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                reads += 1
            }
            let line = "LEAFAB launch \(launch + 1) arm \(arm) leaf \(el("reader.leafReady").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        }
    }
}

import XCTest

/// Probe (gatefold#1044; not for main): the same runner's turns with the leaf kept as its web view's own picture at its
/// frame (`framed`) and drawn again as the whole page (`wholeleaf`, `-GatefoldTurnPicturesArm`), arms in the order
/// wholeleaf, framed, framed, wholeleaf.
/// Each launch: one tap, then the reader's own turns while the test sleeps and asks nothing, quiet (1.5 s after each
/// landing) or fast (250 ms after).
@MainActor
final class LeafFrameABUITests: XCTestCase {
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

    /// About 60 quiet turns an arm: 9 launches each, 7 turns after his tap, 1.5 s after each landing.
    func testQuietTurnsFramedAgainstWhole() {
        run(arms: Self.interleaved(18), turns: 7, gap: 1500, tag: "quiet")
    }

    /// A fast reader: 6 launches an arm, 10 turns after his tap, each 250 ms after the last landed.
    func testFastTurnsFramedAgainstWhole() {
        run(arms: Self.interleaved(12), turns: 10, gap: 250, tag: "fast")
    }

    /// wholeleaf, framed, framed, wholeleaf, and again: each arm as often early in the run as late.
    private static func interleaved(_ n: Int) -> [String] {
        (0..<n).map { ["wholeleaf", "framed", "framed", "wholeleaf"][$0 % 4] }
    }

    private func run(arms: [String], turns quiet: Int, gap: Int, tag: String) {
        for (launch, arm) in arms.enumerated() {
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTurnPicturesArm", arm,
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldQuietTurns", "\(quiet)",
                "-GatefoldQuietTurnGap", "\(gap)",
            ]
            app.launch()
            guard ReaderReads.opened(app, "the book, \(tag) launch \(launch + 1)", say: { print("LEAFFRAMEAB \($0)") }) != nil else {
                XCTFail("\(tag) launch \(launch + 1) (\(arm)): the book never opened")
                continue
            }
            _ = ReaderReads.settle(app, "the opened page, \(tag) launch \(launch + 1)") { print("LEAFFRAMEAB \($0)") }
            Thread.sleep(forTimeInterval: 2)
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            // The reader's own turns, with the test asking nothing: about 3 s a quiet turn, 1.6 s a fast one.
            Thread.sleep(forTimeInterval: Double(quiet) * (gap >= 1000 ? 3.6 : 1.6) + 1)
            var reads = 0
            while (counts("reader.turnLandings").first ?? 0) < quiet + 1, reads < 600 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                reads += 1
            }
            let line = "LEAFFRAMEAB \(tag) launch \(launch + 1) arm \(arm) leaf \(el("reader.leafReady").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        }
    }
}

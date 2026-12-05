import XCTest

/// PROBE ONLY (never merged): quiet turns' frames with the curl's shader handed a page picture on every turn
/// (`picture`, before) against one fixed pixel when the leaf shows no page on its back (`fixed`, after), launched
/// alternately on one runner, the iPad upright (one page), each turn's texture uploads counted (probe/turn-uploads' swizzle). Each launch: one tap, then the reader's own 7 quiet turns while
/// the test sleeps and asks nothing. reader.log's `turn frames` lines give each turn's worst frame, by launch label.
@MainActor
final class CurlBackABUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func counts(_ id: String) -> [Int] {
        ((el(id).value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    func testQuietTurnsWithAPictureAgainstAFixedPixel() {
        let arms = ["picture", "fixed", "fixed", "picture", "picture", "fixed", "fixed", "picture"]
        let quiet = 7
        for (launch, arm) in arms.enumerated() {
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldCurlBackArm", arm, "-GatefoldTurnPicturesArm", "count",
                "-GatefoldLaunchLabel", "curlab \(launch + 1) \(arm)",
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldQuietTurns", "\(quiet)",
            ]
            app.launch()
            guard ReaderReads.opened(app, "the book, launch \(launch + 1)", say: { print("CURLAB \($0)") }) != nil else {
                XCTFail("launch \(launch + 1) (\(arm)): the book never opened")
                continue
            }
            _ = ReaderReads.counted(app, "the book, launch \(launch + 1)", say: { print("CURLAB \($0)") })
            _ = ReaderReads.settle(app, "the opened page, launch \(launch + 1)") { print("CURLAB \($0)") }
            print("CURLAB launch \(launch + 1) arm \(arm)")
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            // Quiet: no query while the reader turns. Each turn starts 1.5 s after the last landed.
            Thread.sleep(forTimeInterval: 26)
            var reads = 0
            while (counts("reader.turnLandings").first ?? 0) < quiet + 1, reads < 600 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                reads += 1
            }
            let line = "CURLAB launch \(launch + 1) arm \(arm) landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        }
    }
}

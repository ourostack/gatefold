import XCTest

/// Probe only (gatefold#1093): opens a synthetic chapter of 40 pictures of 3000 x 4000 three times, each time taking ten
/// quiet turns through it, so the reader's log gives each launch's first-page open time ("first page ready after") and
/// each turn's worst frame ("turn frames: ... worst N ms"). Run on main and on the fix, and compared.
@MainActor
final class PictureBookProbeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func landings() -> Int {
        let mark = el("reader.turnLandings")
        guard mark.exists else { return 0 }
        return ((mark.value as? String) ?? "").split(separator: " ").compactMap { Int($0) }.first ?? 0
    }

    func testAPictureChapterOpensAndTurns() {
        let quiet = 10
        for launch in 1...3 {
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldFakeShelf", "picture-book",
                "-GatefoldOpenBook", "gutenberg-picture-book", "-GatefoldQuietTurns", "\(quiet)", "-GatefoldWatchFine", "YES", "-GatefoldMetalCurl", "YES",
            ]
            app.launch()
            print("PICPROBE launch \(launch)")
            XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("PICPROBE \($0)") }, "launch \(launch): the book opened")
            _ = ReaderReads.settle(app, "the opened page") { print("PICPROBE \($0)") }
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            Thread.sleep(forTimeInterval: Double(quiet + 1) * 3)
            var reads = 0
            while landings() < quiet + 1, reads < 300 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                reads += 1
            }
            print("PICPROBE launch \(launch) landings \(landings())")
            XCTAssertEqual(landings(), quiet + 1, "launch \(launch): every turn landed")
            app.terminate()
        }
    }
}

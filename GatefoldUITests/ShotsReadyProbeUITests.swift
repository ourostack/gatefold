import XCTest

/// Probe only (not for merge): the listing "page" scene on its own, three launches, saying what the reader's ready
/// check reads until it is ready, so a count other than 0 shows up with its reflows in reader.log.
final class ShotsReadyProbeUITests: XCTestCase {
    func testThePageSceneReadsReady() {
        continueAfterFailure = true
        for round in 1...3 {
            XCUIDevice.shared.orientation = .portrait
            let app = XCUIApplication()
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
                "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldNoLatency", "YES",
                "-GatefoldFakeShelf", "moby-dick,pride-and-prejudice,frankenstein,dracula,alice-in-wonderland,sherlock-holmes,emma",
                "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-AppleTextDirection", "NO",
                "-GatefoldOpenBook", "gutenberg-frankenstein", "-GatefoldGoTo", "0.71", "-GatefoldTheme", "daylight",
            ]
            app.launch()
            let check = app.descendants(matching: .staticText).matching(identifier: "reader.anchorCheck").firstMatch
            let launched = Date()
            XCTAssertTrue(check.waitForExistence(timeout: 90), "round \(round): the check appears")
            var seen: [String] = []
            while Date().timeIntervalSince(launched) < 120 {
                let label = check.exists ? check.label : "gone"
                if seen.last != label { seen.append(label) }
                if label.hasPrefix("ready") { break }
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            // Ready can still go on to another reflow: watch 10 s more.
            let settledAt = Date()
            while Date().timeIntervalSince(settledAt) < 10 {
                let label = check.exists ? check.label : "gone"
                if seen.last != label { seen.append(label) }
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            print(String(format: "probe says shots ready round %d: %@ (ready after %.1f s)", round, seen.joined(separator: " -> "),
                         settledAt.timeIntervalSince(launched)))
            XCTAssertEqual(seen.first { $0.hasPrefix("ready") }, "ready 0", "round \(round): the page scene reads ready 0")
            app.terminate()
        }
    }
}

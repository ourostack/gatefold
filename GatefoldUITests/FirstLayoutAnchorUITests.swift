import XCTest

/// The App Store "page" scene opens straight onto a page laid out once: the reader's check reads "ready 0", no reflow
/// before it (screenshots/spec.json). Since the shelf lost its NavigationStack (gatefold#742), the zoom from the shelf
/// lays the reader out at 0 by 0 first on some opens: the real size then came as an animated change, and the page was
/// sized three times before it had a place to keep, so the check read "ready 2". On CI's Duo that was 3 opens in 11
/// (probe runs 46318720939 and 46328933223), each one after a 0 by 0 pass; eight opens catch it about 9 times in 10.
/// Judged in reads.
@MainActor
final class FirstLayoutAnchorUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    /// The spec's own launch and the page scene's own arguments.
    private static let sceneArgs = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldNoLatency", "YES",
        "-GatefoldFakeShelf", "moby-dick,pride-and-prejudice,frankenstein,dracula,alice-in-wonderland,sherlock-holmes,emma",
        "-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-AppleTextDirection", "NO",
        "-GatefoldOpenBook", "gutenberg-frankenstein", "-GatefoldGoTo", "0.71", "-GatefoldTheme", "daylight",
    ]

    /// Every first check the reader shows until it reads ready, and for a while after (a later reflow would show).
    private func readyChecks(round: Int) -> [String] {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = Self.sceneArgs
        app.launch()
        defer { app.terminate() }
        let check = app.descendants(matching: .staticText).matching(identifier: "reader.anchorCheck").firstMatch
        var seen: [String] = []
        func look() {
            let label = check.exists ? check.label : "gone"
            if seen.last != label { seen.append(label) }
        }
        // The spec's own wait for its ready element is long (the shelf downloads every book first): reads, not seconds.
        let ready = readsUntil(reads: 600, "the page scene reads ready") { look(); return seen.last?.hasPrefix("ready") == true }
        _ = readsUntil(reads: 30, "a reflow after ready") { look(); return false }
        print("FIRSTLAYOUT round \(round): \(seen.joined(separator: " -> ")) (ready \(ready.ok ? "after \(ready.reads) reads" : "never"))")
        return seen
    }

    /// The spec's own check, on the spec's own launch, eight opens running.
    func testThePageSceneReadsReadyZeroOnEveryOpen() {
        for round in 1...8 {
            let seen = readyChecks(round: round)
            XCTAssertEqual(seen.first { $0.hasPrefix("ready") }, "ready 0", "round \(round): the page scene reads ready 0; it read \(seen.joined(separator: " -> "))")
        }
    }
}

extension FirstLayoutAnchorUITests {
    /// As SwallowedTapUITests: the hang guard (`HangGuard`) ends only a hang, and fails naming the wait.
    fileprivate func readsUntil(reads: Int, _ what: String, _ done: () -> Bool) -> (ok: Bool, reads: Int) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(XCUIApplication(), what, read: read) { return (false, read) }
            if done() { return (true, read) }
            if Date() > guardEnds {
                XCTFail("hang: \(what): \(read) of its \(reads) reads ran past the hang guard")
                return (false, read)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return (false, reads)
    }
}

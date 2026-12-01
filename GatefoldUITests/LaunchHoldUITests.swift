import XCTest

/// The launch's bar: none of Gatefold's own work spends over 100 ms of the main thread's CPU in the 5 s after the
/// first frame, when he may already be scrolling the shelf (`LaunchWork`). A fresh shelf on the fake Cloud: every
/// book's cover fetched and stored, the books of Reading Now opening behind it, and the web warm-up. The app lists its
/// own pieces on `launch.ownWork` once the 5 s are over, as `longest ms|name:ms/cpu ms@ms after the first frame, ...`;
/// no query runs in those 5 s, since a query holds main.
///
/// WebKit's own start, the warm-up's web view and its trip into the window, is the one hold kept over the bar: it
/// halves his first open's wait for its chapter, and waits for the shelf to go quiet (`WebWarmup.when`). It must still
/// come in its pieces, never whole.
@MainActor
final class LaunchHoldUITests: XCTestCase {
    /// The warm-up's pieces that are WebKit's own start, held to a quiet shelf.
    private static let webKitsStart: Set<String> = ["web warm-up: web view", "web warm-up: window"]

    override func setUp() { continueAfterFailure = false }

    func testOurOwnWorkHoldsTheShelfAtMost100msAfterLaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES",
                               "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES"]
        app.relaunch()
        XCTAssertTrue(app.descendants(matching: .any)["library.grid"].firstMatch.waitForExistence(timeout: 60), "the shelf")
        Thread.sleep(forTimeInterval: 6)
        let marker = app.descendants(matching: .any)["launch.ownWork"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 30), "our own work after the first frame, listed")
        let told = marker.value as? String ?? ""
        let parts = told.split(separator: "|", maxSplits: 1).map(String.init)
        XCTAssertEqual(parts.count, 2, "the marker's value: \(told)")
        let pieces = Self.pieces(parts.last ?? "")
        XCTAssertFalse(pieces.contains { $0.name == "web warm-up" }, "the warm-up comes in pieces: \(told)")
        let text = parts.last ?? ""
        XCTAssertEqual(pieces.count, text == "none" ? 0 : text.components(separatedBy: ", ").count, "every piece read: \(told)")
        // The bar is on main's CPU time: over 100 ms of wall time but not of CPU, main waited for a CPU on a runner
        // short of them (load 44 on 3, main run 46580762257), and the piece is starved, not over.
        let mine = pieces.filter { !Self.webKitsStart.contains($0.name) }
        let over = mine.filter { ($0.cpu ?? $0.ms) > 100 }
        let starved = mine.filter { $0.ms > 100 && ($0.cpu ?? $0.ms) <= 100 }.map { "\($0.name) \($0.ms) ms, \($0.cpu ?? 0) ms of CPU" }
        if !starved.isEmpty { print("LAUNCHHOLD starved of the CPU, not over the bar: \(starved)") }
        XCTAssertTrue(over.isEmpty, "our own work spent over 100 ms of main's CPU after the first frame: \(over.map(\.name)); starved (not counted): \(starved); all: \(told)")
        app.quit()
    }

    /// `name:ms@at` or `name:ms/cpu ms@at`, comma-separated (names may hold ": "), or "none".
    private static func pieces(_ text: String) -> [(name: String, ms: Int, cpu: Int?)] {
        guard text != "none" else { return [] }
        return text.components(separatedBy: ", ").compactMap { piece in
            guard let at = piece.lastIndex(of: "@"), let colon = piece[..<at].lastIndex(of: ":") else { return nil }
            let times = piece[piece.index(after: colon)..<at].split(separator: "/").map { Int($0) }
            guard let wall = times.first ?? nil else { return nil }
            return (String(piece[..<colon]), wall, times.count > 1 ? times[1] : nil)
        }
    }
}

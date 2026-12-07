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
    /// The launch's own measure of the host: WebKit's start, whose CPU time is a slow host's and never our code's.
    private static let hostControl = "web warm-up: web view"
    private static let hostSlowAbove = 250, swollenBelow = 150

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
        // Main waiting for a CPU on a machine short of them (its 1-minute load at or above its CPUs; load 44 on 3 in main
        // run 46580762257) is the runner's: the bar is on main's CPU time there, and on the wall time with CPUs to spare.
        // A host so slow that main's CPU time swells too, from the other work's share of the caches and cores, shows in
        // the same launch's WebKit start, which runs none of our code: its web view spent 55 to 201 ms of CPU in 21
        // launches on both shards since main run 47324622017, and 351 in main run 47495340665, where the warm reader's
        // 105 ms of CPU (against 25 to 62) failed the bar. Past 250 ms there, our piece under 150 ms of CPU is the host's.
        let hostSlow = (pieces.first { $0.name == Self.hostControl }?.cpu ?? 0) > Self.hostSlowAbove
        let mine = pieces.filter { !Self.webKitsStart.contains($0.name) }
        let swollen: (Piece) -> Bool = { piece in hostSlow && (piece.cpu ?? .max) < Self.swollenBelow }
        let over = mine.filter { $0.counted > 100 && !swollen($0) }
        let starved = mine.filter { $0.ms > 100 && ($0.counted <= 100 || swollen($0)) }
            .map { "\($0.name) \($0.ms) ms, \($0.cpu ?? 0) ms of CPU, load \($0.load ?? 0) on \($0.cpus ?? 0) CPUs" }
        let overText = over.map { "\($0.name) \($0.ms) ms, \($0.cpu ?? -1) ms of CPU, load \($0.load ?? -1) on \($0.cpus ?? -1) CPUs" }
        // Printed as well: CI's log withholds an assertion's text.
        print("LAUNCHHOLD over the bar: \(overText); starved of the CPU, not counted: \(starved); host slow: \(hostSlow); all: \(told)")
        XCTAssertTrue(over.isEmpty, "our own work held main over 100 ms after the first frame (CPU time where short of CPUs): \(overText); starved, not counted: \(starved); all: \(told)")
        Self.ownWorkBeforeTheFirstFrameIsWithinTheBar(app, launch: "to the shelf")
        app.quit()
    }

    /// A reopen into his book: the book opens before the first frame, behind the reopen picture, so its opener's start
    /// is ours before the first frame too.
    func testOurOwnWorkBeforeTheFirstFrameOfAReopenIsAtMost50ms() throws {
        let app = XCUIApplication()
        let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                      "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldAllowReopen", "YES"]
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice"]
        app.relaunch()
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].firstMatch.waitForExistence(timeout: 90), "the book opened")
        Thread.sleep(forTimeInterval: 3)
        // Left as he leaves it, so the book is kept for the reopen.
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        Thread.sleep(forTimeInterval: 3)
        app.quit()
        app.launchArguments = common
        app.relaunch()
        Thread.sleep(forTimeInterval: 6)
        Self.ownWorkBeforeTheFirstFrameIsWithinTheBar(app, launch: "reopening his book") { told in
            XCTAssertTrue(told.contains("early open"), "the launch reopened his book, opening it before the first frame: \(told)")
        }
        app.quit()
    }

    /// A reopen while the shelf's index is still decoding, as on a library large enough that the decode ends after the
    /// reopen asks for his book (`-GatefoldHoldIndexDecodeMs`): his book's record alone is read before the first
    /// frame, nothing before it waits for the whole index, and the book his record names is the one the reader opens.
    func testAReopenWhileTheIndexStillDecodesReadsOnlyHisBooksRecord() throws {
        let app = XCUIApplication()
        let book = "gutenberg-pride-and-prejudice"
        let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                      "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldAllowReopen", "YES"]
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldOpenBook", book]
        app.relaunch()
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].firstMatch.waitForExistence(timeout: 90), "the book opened")
        Thread.sleep(forTimeInterval: 3)
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        Thread.sleep(forTimeInterval: 3)
        app.quit()
        app.launchArguments = common + ["-GatefoldHoldIndexDecodeMs", "3000"]
        app.relaunch()
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].firstMatch.waitForExistence(timeout: 60), "his book reopened")
        Thread.sleep(forTimeInterval: 6)
        Self.ownWorkBeforeTheFirstFrameIsWithinTheBar(app, launch: "reopening his book, the index still decoding") { told in
            let record = Self.pieces(told.split(separator: "|", maxSplits: 1).last.map(String.init) ?? "")
                .first { $0.name.hasSuffix("library: his book's record") }
            if let record {
                print("LAUNCHRECORD \(record.ms) ms wall, \(record.cpu ?? -1) ms of CPU, load \(record.load ?? -1) on \(record.cpus ?? 0)")
            }
            XCTAssertNotNil(record, "his book's record was read before the first frame: \(told)")
            XCTAssertFalse(told.contains("library: the index's decode"), "nothing before the first frame waited for the whole index: \(told)")
            XCTAssertTrue(told.contains("early open"), "his book began opening before the first frame: \(told)")
        }
        let early = app.descendants(matching: .any)["launch.earlyOpen"].firstMatch
        XCTAssertTrue(early.waitForExistence(timeout: 10), "the reader's open met the early open")
        let took = early.value as? String ?? ""
        print("LAUNCHEARLY \(took)")
        XCTAssertTrue(took.hasPrefix("taken ") && took.contains(book), "the reader opened the book his record named: \(took)")
        app.quit()
    }

    /// Our own work before the first frame, on `launch.ownWorkBefore` once the 5 s after it are over, as
    /// `count|name:ms/cpu load L/N@-ms, ...` (`LaunchWork.beforeText`): what counts is held to 50 ms. The time to the
    /// first frame on CI is mostly the harness's (XCUITest's accessibility start alone took 850 to 1052 ms of it in
    /// probe runs 47795514416 and 47801915042), so the bar is on our own pieces of it. `first` checks the marker's value
    /// before the bar is.
    private static func ownWorkBeforeTheFirstFrameIsWithinTheBar(_ app: XCUIApplication, launch: String,
                                                                 first: (String) -> Void = { _ in }) {
        let marker = app.descendants(matching: .any)["launch.ownWorkBefore"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 30), "\(launch): our own work before the first frame, listed")
        let told = marker.value as? String ?? ""
        let parts = told.split(separator: "|", maxSplits: 1).map(String.init)
        XCTAssertEqual(parts.count, 2, "\(launch): the marker's value: \(told)")
        let counted = Int(parts.first ?? "") ?? .max
        // Printed as well: CI's log withholds an assertion's text.
        print("LAUNCHBEFORE \(launch): \(told)")
        first(told)
        XCTAssertLessThanOrEqual(counted, 50, "\(launch): our own work before the first frame came to \(counted) ms (CPU time where short of CPUs), over 50: \(told)")
    }

    private struct Piece {
        let name: String, ms: Int, cpu: Int?, load: Double?, cpus: Int?
        /// What counts against the bar: CPU time when the machine was short of CPUs, else wall time.
        var counted: Int {
            guard let cpu, let load, let cpus, cpus > 0, load >= Double(cpus) else { return ms }
            return cpu
        }
    }

    /// `name:ms@at` or `name:ms/cpu ms load L/N@at`, comma-separated (names may hold ": "), or "none".
    private static func pieces(_ text: String) -> [Piece] {
        guard text != "none" else { return [] }
        return text.components(separatedBy: ", ").compactMap { piece in
            guard let at = piece.lastIndex(of: "@"), let colon = piece[..<at].lastIndex(of: ":") else { return nil }
            let fields = piece[piece.index(after: colon)..<at].components(separatedBy: " load ")
            let times = fields[0].split(separator: "/").map { Int($0) }
            guard let wall = times.first ?? nil else { return nil }
            let machine = fields.count > 1 ? fields[1].split(separator: "/") : []
            return Piece(name: String(piece[..<colon]), ms: wall, cpu: times.count > 1 ? times[1] : nil,
                         load: machine.first.flatMap { Double($0) }, cpus: machine.count > 1 ? Int(machine[1]) : nil)
        }
    }
}

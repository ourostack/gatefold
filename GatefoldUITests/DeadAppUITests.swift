import XCTest

/// A wait on the reader stops within seconds of the app dying, and fails saying it died. Reads of a dead app don't
/// fail: every element reads as missing, so a wait read it to its last read. On PR 2 of gatefold#1048 the app crashed
/// and MetalCurlUITests read it for 55 minutes, until its shard ran out of time (run 47644157215).
@MainActor
final class DeadAppUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        // On, so the test goes on past the wait's expected failure to time it.
        continueAfterFailure = true
        app = XCUIApplication()
    }

    override func tearDown() { app.quit() }

    /// The test ends the app 5 s after its launch returns, on the shelf, while a settle waits for words the shelf never
    /// shows. Before the dead-app check the settle read on for all of its 1200 reads, over 6 minutes, and failed saying
    /// the page never showed words.
    ///
    /// Ended from the test's side, as the system ends an app: a SIGKILL from the test runner's process, which writes no
    /// crash report (scripts/ci-crashes.sh). The app ending itself with exit(0) left xcodebuild's session stuck "waiting
    /// for workers to materialize", and the next test's launch in its shard made no app process in 90 s, 4 of 4 tries
    /// (main runs 47742408817 and 47752788912).
    func testAWaitOnTheReaderStopsWithinSecondsOfTheAppDyingAndSaysItDied() throws {
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES"]
        app.launch()
        let pid = try XCTUnwrap((app.value(forKey: "processID") as? NSNumber)?.int32Value, "the app's process")
        XCTAssertGreaterThan(pid, 0, "the app's process")
        // Off the main thread, which the settle holds; a signal is all it sends, no XCUITest call.
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            let sent = kill(pid, SIGKILL)
            print("DEADAPP SIGKILL to \(pid): \(sent == 0 ? "sent" : "failed, errno \(errno)")")
        }
        let started = Date()
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { $0.compactDescription.contains("the app died") }
        XCTExpectFailure("the app was ended under the wait", options: options) {
            _ = ReaderReads.settle(app, "a settle on the shelf") { print("DEADAPP \($0)") }
        }
        let took = Date().timeIntervalSince(started)
        print("DEADAPP the settle ended \(String(format: "%.1f", took)) s after the launch returned; app state \(app.state.rawValue)")
        XCTAssertEqual(app.state, .notRunning, "the app was ended")
        // 5 s to the app's end, a read, and the 10 s the failure waits for a crash report, with room for a slow runner.
        XCTAssertLessThan(took, 45, "the wait stopped within seconds of the app dying")
    }

    /// The crash report the failure names is the newest Gatefold report written since the app's launch: never an
    /// earlier launch's, another app's or a file that isn't a report. Synthetic files in a folder of the test's own.
    func testTheCrashReportNamedIsTheNewestGatefoldReportSinceTheLaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("app-gone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launched = Date(timeIntervalSince1970: 2_000_000_000)
        func write(_ name: String, _ after: TimeInterval) throws {
            let url = folder.appendingPathComponent(name)
            try Data("{}".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: launched.addingTimeInterval(after)], ofItemAtPath: url.path)
        }
        try write("Gatefold-2033-05-18-033300.ips", -60)
        XCTAssertEqual(AppGone.newestReport(in: folder, since: launched), .none(others: 1), "an earlier launch's report")
        try write("Gatefold-2033-05-18-033405.ips", 5)
        try write("Gatefold-2033-05-18-033409.ips", 9)
        try write("Other-2033-05-18-033412.ips", 12)
        try write("Gatefold-notes.txt", 15)
        guard case .found(let name, _) = AppGone.newestReport(in: folder, since: launched) else {
            return XCTFail("no report found: \(AppGone.newestReport(in: folder, since: launched))")
        }
        XCTAssertEqual(name, "Gatefold-2033-05-18-033409.ips")
        guard case .unreadable = AppGone.newestReport(in: folder.appendingPathComponent("none"), since: launched) else {
            return XCTFail("a folder that isn't there reads as unreadable")
        }
    }
}

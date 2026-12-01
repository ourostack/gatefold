import GatefoldCore
import XCTest

/// Probe only (never merged): the curl drawn ahead of the first turn three ways (`CurlPrime.Arm`: `none` as main does,
/// `canvas` off main, `main` hidden under the page on main), each launch with the app's shader cache cleared as after an
/// install. For each: the open, the first idle second after it, the idle seconds the prime runs in, the first turn and
/// three later turns. And touches at varied times after the open, to see how often one lands in a prime's hold and how
/// late it reaches the page (the app logs each touch's delay, `touch: ... reached the page N ms later`, and the prime's
/// times, `curl prime (...)`, in reader.log). Figures print as `FTPRIME` lines, profiles as `FTPRIME-PROFILE` lines.
@MainActor
final class FirstTurnPrimeProbeUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()
    private static let book = "gutenberg-pride-and-prejudice"

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    // Profiled: where the pipelines are built (main's samples) in the idle seconds and the first turn.
    func test1ProfiledNone() { opensAtLaunch("none profiled", arm: "none", profiled: true) }
    func test1ProfiledCanvas() { opensAtLaunch("canvas profiled", arm: "canvas", profiled: true) }
    func test1ProfiledMain() { opensAtLaunch("main profiled", arm: "main", profiled: true) }
    // Figures, unprofiled.
    func test2Figures() {
        for n in 1...2 {
            for arm in ["none", "canvas", "main"] { opensAtLaunch("\(arm) figures \(n)", arm: arm, profiled: false) }
        }
    }
    // The open from the shelf, with each arm (the prime waits for the open to settle, so it should change nothing).
    func test3ShelfOpens() {
        for arm in ["none", "canvas", "main"] { opensFromShelf("\(arm) shelf", arm: arm) }
    }
    // A tap on the page at varied times after the open settles: the main arm's hold against it, and the canvas arm's.
    func test4TouchesMain() { for delay in [0.5, 1.0, 1.5, 2.0, 2.5, 3.0] { touches("main touch \(delay)", arm: "main", after: delay) } }
    func test4TouchesCanvas() { for delay in [1.0, 1.5, 2.0] { touches("canvas touch \(delay)", arm: "canvas", after: delay) } }

    private func common(_ arm: String) -> [String] {
        ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
         "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum",
         "-GatefoldClearMetalCache", "YES", "-GatefoldCurlPrime", arm]
    }

    private func opensAtLaunch(_ label: String, arm: String, profiled: Bool) {
        app = XCUIApplication()
        app.launchArguments = common(arm) + ["-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31", "-GatefoldLaunchLabel", label]
        app.launchEnvironment.merge(clock.environment(profiles: profiled)) { $1 }
        let launched = Date()
        app.launch()
        guard ReaderReads.opened(app, label, say: say) != nil else { return XCTFail("\(label): the book opened") }
        let up = Date().timeIntervalSince(launched)
        _ = ReaderReads.counted(app, label, say: say)
        settle(label)
        say(String(format: "%@ | page up %.2f s after launch (test-side)", label, up))
        afterOpen(label, profiled: profiled)
    }

    private func opensFromShelf(_ label: String, arm: String) {
        app = XCUIApplication()
        app.launchArguments = common(arm) + ["-GatefoldLaunchLabel", label]
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 60), "the shelf")
        let warm = el("library.warmReady")
        var looks = 0
        while true {
            let parts = ((warm.value as? String) ?? "").components(separatedBy: " of ").compactMap { Int($0) }
            if parts.count == 2, parts[1] > 0, parts[0] == parts[1] { break }
            looks += 1
            guard looks < 600 else { return XCTFail("\(label): the pages behind the shelf up") }
            usleep(300_000)
        }
        Thread.sleep(forTimeInterval: 10)
        let books = (el("library.warmBooks").value as? String) ?? ""
        guard let book = books.split(separator: ",").first else { return XCTFail("\(label): a book behind the shelf") }
        let cover = el("book.\(book)")
        XCTAssertTrue(cover.waitForExistence(timeout: 30), "the book's cover")
        guard let openFrames = clock.frames(tail: 4, during: { cover.tap() }) else { return XCTFail("\(label): open frames") }
        let o = FrameHitches.analyze(times: openFrames)
        say(String(format: "%@ | open: longest frame %.0f ms at %.2f s, hitch %.0f ms, frames %d", label, o.longestMs,
                   o.longestAt, o.hitchMs, o.frames))
        guard ReaderReads.opened(app, label, say: say) != nil else { return XCTFail("\(label): the book opened") }
        settle(label)
        afterOpen(label, profiled: false)
    }

    /// The idle seconds after the open (the first second, and the 5 s the prime runs in), then the first turn and three
    /// later turns.
    private func afterOpen(_ label: String, profiled: Bool) {
        if let times = measure("\(label) | idle 5 s after open", profiled: profiled, tail: 5, {}) {
            let first = times.filter { $0 <= (times.first ?? 0) + 1.0 }
            let f = FrameHitches.analyze(times: first)
            say(String(format: "%@ | idle first second's longest frame %.0f ms", label, f.longestMs))
        }
        _ = measure("\(label) | first turn", profiled: profiled, tail: 2.5) { tapEdge() }
        settle("\(label) first turn")
        for n in 1...3 {
            _ = measure("\(label) | later turn \(n)", profiled: profiled, tail: 2.5) { tapEdge() }
            settle("\(label) later turn \(n)")
        }
    }

    /// Opens, waits `after` seconds once the page has settled, and taps the page's middle (the controls come up).
    private func touches(_ label: String, arm: String, after: TimeInterval) {
        app = XCUIApplication()
        app.launchArguments = common(arm) + ["-GatefoldOpenBook", Self.book, "-GatefoldGoTo", "0.31", "-GatefoldLaunchLabel", label]
        app.launchEnvironment.merge(clock.environment()) { $1 }
        app.launch()
        guard ReaderReads.opened(app, label, say: say) != nil else { return XCTFail("\(label): the book opened") }
        _ = ReaderReads.counted(app, label, say: say)
        settle(label)
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        guard let times = clock.frames(tail: 3, during: {
            Thread.sleep(forTimeInterval: after)
            middle.tap()
        }) else { return XCTFail("\(label): frames") }
        let h = FrameHitches.analyze(times: times)
        say(String(format: "%@ | tapped %.1f s after the page settled (test-side); longest frame %.0f ms at %.2f s", label,
                   after, h.longestMs, h.longestAt))
        Thread.sleep(forTimeInterval: 3)
    }

    private func measure(_ name: String, profiled: Bool, tail: TimeInterval, _ action: () -> Void) -> [Double]? {
        let (times, profile) = profiled ? clock.profile(tail: tail, during: action) : (clock.frames(tail: tail, during: action), nil)
        guard let times else { say("\(name) | no frame log"); return nil }
        let h = FrameHitches.analyze(times: times)
        say(String(format: "%@ | longest %.0f ms at %.2f s | hitch %.0f ms | frames %d%@", name, h.longestMs, h.longestAt,
                   h.hitchMs, h.frames, profiled ? " (profiled)" : ""))
        if let profile {
            for line in profile.split(separator: "\n") { print("FTPRIME-PROFILE \(device) | \(name) | \(line)") }
        }
        return times
    }

    private func tapEdge() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.model }
    private func say(_ line: String) { print("FTPRIME \(device) | \(line)") }
    private func settle(_ what: String) { _ = ReaderReads.settle(app, what, say: say) }
}

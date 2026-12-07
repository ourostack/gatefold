import GatefoldCore
import UIKit
import XCTest

/// A sheet opens as fast the first time in a launch as after: he mostly opens one once a reading session, so the first
/// open is the one he feels. Search's first open held the screen 520 to 903 ms on CI's iPad, its repeats 132 to 289 ms,
/// whichever sheet came first (probe run 47688605866). A profile of the first open spent 204 ms in Swift's protocol
/// conformance lookups alone, none in the repeat's.
///
/// The first sheet of a launch, any sheet, costs more than the next: an empty sheet took 264 ms the first time and 107
/// and 110 ms after (probe run 47706892448). That cost is the presentation's, not Search's, so a plain sheet with nothing
/// in it (`plain`, in debug builds only) opens and closes before Search does, and Search's first open is held to its
/// repeats. Your Page can't take that cost: it is a panel over the page, not a sheet, so with it first Search was still
/// the launch's first sheet and paid for both: its first open came 54 to 197 ms over its slowest repeat in six runs,
/// and 4 ms after an empty sheet (probe run 47749083507).
///
/// Each open is timed by the app's frame clock (`FrameLog`), opened by notification so nothing of XCTest's is timed,
/// after the reader has been quiet a few seconds, as when he has read a while before he searches.
@MainActor
final class SheetFirstOpenUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()

    /// How much longer than the slowest repeat the first open may hold the screen. Search's repeats in one launch
    /// differed by at most 49 ms, Contents' by up to 176 ms (probe run 47688605866).
    static let overRepeatsMs = 150.0
    /// The longest any open may hold the screen, on any runner.
    static let ceilingMs = 1000.0
    private static let opens = 3
    /// Seconds of frames after the open: the sheet's rise takes about half a second.
    private static let tail: TimeInterval = 2.5
    /// Seconds the reader is left quiet before the first open.
    private static let quiet: TimeInterval = 3

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { return (false, read, true) }
            if done() { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads, false)
    }

    /// Brings the controls up with a tap on the page, as he would, if they are not up.
    @discardableResult
    private func openControls() -> Bool {
        for _ in 0..<4 where !app.buttons["reader.search"].exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if readsUntil(reads: 10, { app.buttons["reader.search"].exists }).hung { break }
        }
        return app.buttons["reader.search"].exists
    }

    func testYourPageFirst1() { run(plainFirst: false) }
    func testYourPageFirst2() { run(plainFirst: false) }
    func testYourPageFirst3() { run(plainFirst: false) }
    func testYourPageFirst4() { run(plainFirst: false) }
    func testLookups1() { lookups() }
    func testLookups2() { lookups() }
    func testLookups3() { lookups() }

    /// Probe: the runtime's conformance lookups timed in the app before Search ever opens, then Search's opens.
    private func lookups() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
        app.launchEnvironment = clock.environment()
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("FIRSTOPEN \($0)") }
        openControls()
        RunLoop.current.run(until: Date().addingTimeInterval(Self.quiet))
        let file = clock.directory.appendingPathComponent("lookups.txt")
        try? FileManager.default.removeItem(at: file)
        clock.open("lookups")
        XCTAssertTrue(readsUntil(reads: 50) { FileManager.default.fileExists(atPath: file.path) }.ok, "the lookups were written")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? "none"
        for line in text.split(separator: "\n") { print(line) }
    }

    func testProfiled1() { run(plainFirst: true, profiled: true) }
    func testProfiled2() { run(plainFirst: true, profiled: true) }
    func testProfiled3() { run(plainFirst: true, profiled: true) }
    func testPlainFirst1() { run(plainFirst: true) }
    func testPlainFirst2() { run(plainFirst: true) }
    func testPlainFirst3() { run(plainFirst: true) }
    func testPlainFirst4() { run(plainFirst: true) }

    func testSearchOpensAsFastTheFirstTime() { run(plainFirst: true) }

    private func run(plainFirst: Bool, profiled: Bool = false) {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
        app.launchEnvironment = clock.environment(profiles: profiled)
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("FIRSTOPEN \($0)") }

        if plainFirst {
            // The launch's first sheet, timed with two repeats: the first-sheet cost on its own.
            var plainHeld: [Double] = []
            for open in 1...3 {
                openControls()
                RunLoop.current.run(until: Date().addingTimeInterval(open == 1 ? Self.quiet : 1))
                let times = clock.frames(tail: Self.tail) { clock.open("plain") }
                let h = FrameHitches.analyze(times: times ?? [])
                print(String(format: "FIRSTOPEN plain | open %d | longest %.0f ms at %.2f s | frames %d", open, h.longestMs,
                             h.longestAt, h.frames))
                plainHeld.append(h.longestMs)
                let plain = app.buttons["plain.close"].firstMatch
                XCTAssertTrue(readsUntil(reads: 30) { plain.exists }.ok, "the plain sheet came up")
                plain.tap()
                XCTAssertTrue(readsUntil(reads: 30) { !plain.exists }.ok, "the plain sheet closed")
            }
            if let f = plainHeld.first, let r = plainHeld.dropFirst().max() {
                print(String(format: "FIRSTOPEN plain | gap %.0f ms", f - r))
            }
        } else {
            // As main runs it: Your Page first.
            openControls()
            clock.open("appearance")
            let yourPage = app.buttons["appearance.close"].firstMatch
            XCTAssertTrue(readsUntil(reads: 30) { yourPage.exists }.ok, "Your Page came up")
            yourPage.tap()
            XCTAssertTrue(readsUntil(reads: 30) { !yourPage.exists }.ok, "Your Page closed")
        }

        var held: [Double] = []
        for open in 1...Self.opens {
            guard openControls() else {
                XCTFail("open \(open): the controls came up")
                return
            }
            // Quiet before each open, so the controls' own rise is not timed, and longest before the first.
            RunLoop.current.run(until: Date().addingTimeInterval(open == 1 ? Self.quiet : 1))
            // Nothing reads the app between the open and the frames' end: a read, a tap's included, has the app
            // describe its screen on main, which would be counted as the open's.
            var times: [Double]?
            if profiled {
                let (t, profile) = clock.profile(tail: Self.tail) { clock.open("search") }
                times = t
                for line in (profile ?? "no profile").split(separator: "\n") { print("RESTPROFILE open \(open) | \(line)") }
            } else {
                times = clock.frames(tail: Self.tail) { clock.open("search") }
            }
            guard let times else {
                XCTFail("open \(open): the app's frame log did not answer")
                return
            }
            let hitches = FrameHitches.analyze(times: times)
            print(String(format: "FIRSTOPEN search | open %d | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | frames %d",
                         open, hitches.longestMs, hitches.longestAt, hitches.hitchMs, hitches.seconds, hitches.frames))
            XCTAssertTrue(hitches.measured, "open \(open): frames were logged")
            XCTAssertLessThanOrEqual(hitches.longestMs, Self.ceilingMs,
                                     "open \(open): the screen held \(Int(hitches.longestMs)) ms as Search came up")
            held.append(hitches.longestMs)

            let close = app.buttons["search.close"].firstMatch
            let up = readsUntil(reads: 30) { close.exists }
            XCTAssertTrue(up.ok, "open \(open): Search came up\(up.hung ? " (hang guard)" : "")")
            close.tap()
            let gone = readsUntil(reads: 30) { !close.exists }
            XCTAssertTrue(gone.ok, "open \(open): Search closed")
        }
        guard held.count == Self.opens, let first = held.first, let slowest = held.dropFirst().max() else { return }
        print(String(format: "FIRSTOPEN search | gap %.0f ms | %@", first - slowest, plainFirst ? "plain first" : "Your Page first"))
        XCTAssertLessThanOrEqual(first, slowest + Self.overRepeatsMs,
                                 "the first open held the screen \(Int(first)) ms, the repeats at most \(Int(slowest)) ms")
    }
}

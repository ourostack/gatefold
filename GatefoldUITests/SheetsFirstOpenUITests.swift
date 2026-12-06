import GatefoldCore
import UIKit
import XCTest

/// Probe, not for merging: each reader sheet's first open in a launch against its repeats, opened by notification so
/// XCTest never reads the app while an open is timed. The order changes from launch to launch, so a one-time cost any
/// first sheet pays shows apart from each sheet's own.
@MainActor
final class SheetsFirstOpenUITests: XCTestCase {
    private var app: XCUIApplication!
    private let clock = FrameClock()
    private static let tail: TimeInterval = 2.5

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
    private let closes = ["contents": "contents.close", "search": "search.close", "appearance": "appearance.close",
                          "empty": "empty.close"]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        for _ in 1...reads {
            if done() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    func testOrderEmptyFirst() { opens(["empty", "contents", "search", "appearance"], label: "empty-first") }
    func testOrderContentsFirst() { opens(["contents", "search", "appearance", "empty"], label: "contents-first") }
    func testOrderSearchFirst() { opens(["search", "appearance", "contents", "empty"], label: "search-first") }
    func testOrderAppearanceFirst() { opens(["appearance", "empty", "search", "contents"], label: "appearance-first") }
    func testContentsFirstProfiled() { opens(["contents"], label: "contents-profiled", times: 2, profiled: true) }
    func testSearchFirstProfiled() { opens(["search"], label: "search-profiled", times: 2, profiled: true) }

    private func opens(_ sheets: [String], label: String, times: Int = 3, profiled: Bool = false) {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
        app.launchEnvironment = clock.environment(profiles: profiled)
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("FIRSTOPEN \($0)") }
        var nth = 0
        for sheet in sheets {
            for open in 1...times {
                nth += 1
                for _ in 0..<4 where !app.buttons["reader.contents"].exists {
                    el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    _ = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
                }
                // Quiet a moment before each open, so the controls' own rise is not timed.
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                let (frames, profile) = profiled
                    ? clock.profile(tail: Self.tail) { clock.open(sheet) }
                    : (clock.frames(tail: Self.tail) { clock.open(sheet) }, nil)
                let h = FrameHitches.analyze(times: frames ?? [])
                print(String(format: "FIRSTOPEN %@ | %@ | open %d | sheet %d in launch | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | frames %d",
                             label, sheet, open, nth, h.longestMs, h.longestAt, h.hitchMs, h.seconds, h.frames))
                for line in (profile ?? "").split(separator: "\n") { print("FIRSTPROFILE \(label) | \(sheet) | open \(open) | \(line)") }
                let close = app.buttons[closes[sheet] ?? ""].firstMatch
                XCTAssertTrue(readsUntil(reads: 30) { close.exists }, "\(label): \(sheet) open \(open) came up")
                close.tap()
                XCTAssertTrue(readsUntil(reads: 30) { !close.exists }, "\(label): \(sheet) open \(open) closed")
            }
        }
    }
}

import GatefoldCore
import QuartzCore
import XCTest

/// Probe (not to merge): Reading Now's first book tapped from the shelf on a fresh launch, once it is ready behind
/// the shelf, and read on. For each round: the open's zoom, the first page number after the tap (the app's clock,
/// `reader.numberAfterTap`), the first turn's frames 6 s after the tap, and the frames of the first turn that crosses
/// into the next chapter. Run on a branch with and without the page count, the Cloud place's page and the next
/// chapter waiting for the tap.
@MainActor
final class WarmTapProbeUITests: XCTestCase {
    let clock = FrameClock()
    static let common = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                         "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                         "-GatefoldDownloadAll", "YES"]
    static let firstWarm = "gutenberg-moby-dick"

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    func testProbeATappedReadingNowBook() {
        for round in 1...3 { tapAndRead(round) }
    }

    private func tapAndRead(_ round: Int) {
        let app = XCUIApplication()
        app.launchArguments = Self.common
        app.launchEnvironment = clock.environment(profiles: false)
        app.launch()
        defer { app.terminate() }
        func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        let say: (String) -> Void = { print("WARMTAP \(round) | \($0)") }
        let shelfAt = Date()
        let cover = el("book.\(Self.firstWarm)")
        XCTAssertTrue(cover.waitForExistence(timeout: 60), "round \(round): \(Self.firstWarm) on the shelf")
        for _ in 0..<600 where !(cover.exists && ((cover.value as? String) ?? "").contains("ready")) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        say(String(format: "ready behind the shelf %.1f s after the shelf", Date().timeIntervalSince(shelfAt)))
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        guard cover.isHittable else { XCTFail("round \(round): the cover is hittable"); return }
        let place = cover.frame
        let tapped = CACurrentMediaTime(), tappedAt = Date()
        let open = clock.frames(tail: 4) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.midX, dy: place.midY)).tap()
        }
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 30), "round \(round): the book opened")
        // The cover lifted behind the shelf: the open he sees is the zoom onto the waiting page.
        report(say, "open (the zoom)", open?.filter { $0 >= tapped }, from: tapped,
               extra: "page ready \((el("reader.pageReady").value as? String) ?? "-")")

        RunLoop.current.run(until: tappedAt.addingTimeInterval(6))
        let shownPlace = el("reader.shownPlace"), turnWait = el("reader.turnWait")
        func file() -> String { String(((shownPlace.value as? String) ?? "").split(separator: "@").first ?? "") }
        var crossed = false
        for turn in 1...40 {
            let before = file()
            let start = CACurrentMediaTime()
            let times = clock.frames(tail: 2.5) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap() }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            let after = file()
            let isCrossing = !before.isEmpty && after != before
            if turn == 1 || isCrossing {
                report(say, isCrossing ? "turn \(turn), first crossing" : "turn 1", times?.filter { $0 >= start }, from: start,
                       extra: String(format: "%.1f s after the tap, turn wait %@", Date().timeIntervalSince(tappedAt),
                                     (turnWait.value as? String) ?? "-"))
            }
            if isCrossing { crossed = true; break }
        }
        XCTAssertTrue(crossed, "round \(round): a turn crossed into the next chapter")
        let number = el("reader.numberAfterTap")
        for _ in 0..<600 where ((number.value as? String) ?? "").isEmpty {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        say("first number \((number.value as? String) ?? "never") s after the tap; page count \((el("reader.pageCount").value as? String) ?? "-")")
    }

    private func report(_ say: (String) -> Void, _ what: String, _ times: [Double]?, from: Double, extra: String) {
        guard let times, times.count > 1 else { say("\(what) | no frames | \(extra)"); return }
        let h = FrameHitches.analyze(times: times)
        let gaps = zip(times, times.dropFirst()).filter { $1 - $0 > 0.05 }
            .map { String(format: "%.0f@%.2f", ($1 - $0) * 1000, $0 - from) }
        say(String(format: "%@ | longest %.0f ms at %.2f s | hitch %.0f ms in %.1f s | %@ | gaps over 50 ms: %@",
                   what, h.longestMs, h.longestAt, h.hitchMs, h.seconds, extra, gaps.joined(separator: " ")))
    }
}

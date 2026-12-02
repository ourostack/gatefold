import GatefoldCore
import QuartzCore
import XCTest
@testable import Gatefold

/// A stalled load's wait asks `HeldMain` on its own clock (`StalledLoads.due`, gatefold#858): a hold told in media
/// time is found at the same moments on that clock, and a span it is told was held too counts once with it.
@MainActor
final class HeldMainTests: XCTestCase {
    func testAHoldIsFoundOnAnotherClockAtTheSameMoments() {
        let main = HeldMain()
        let now = CACurrentMediaTime()
        main.held(from: now - 120, to: now - 117.7)
        let nowMs = 500_000
        XCTAssertEqual(main.heldMs(fromMs: nowMs - 121_000, toMs: nowMs - 116_000, also: [], nowMs: nowMs, mediaNow: now), 2_300, accuracy: 2)
        XCTAssertEqual(main.heldMs(fromMs: nowMs - 119_000, toMs: nowMs - 118_000, also: [], nowMs: nowMs, mediaNow: now), 1_000, accuracy: 2,
                       "only the part of the hold inside the span asked about")
        let alsoHeld = MainHolds.Span(fromMs: nowMs - 118_700, toMs: nowMs - 116_000)
        XCTAssertEqual(main.heldMs(fromMs: nowMs - 121_000, toMs: nowMs - 116_000, also: [alsoHeld], nowMs: nowMs, mediaNow: now), 4_000, accuracy: 2,
                       "a span held too counts once with the hold it overlaps")
    }

    /// The hold and the question are put at the same moment on each clock however long the test takes between them:
    /// on a loaded runner 9 ms passed and the overlap read 4009 ms (gatefold#900, run 46802680581).
    func testTimePassingBetweenTheHoldAndTheQuestionChangesNothing() {
        let main = HeldMain()
        let now = CACurrentMediaTime()
        main.held(from: now - 120, to: now - 117.7)
        Thread.sleep(forTimeInterval: 0.05)
        let nowMs = 500_000
        let alsoHeld = MainHolds.Span(fromMs: nowMs - 118_700, toMs: nowMs - 116_000)
        XCTAssertEqual(main.heldMs(fromMs: nowMs - 121_000, toMs: nowMs - 116_000, also: [alsoHeld], nowMs: nowMs, mediaNow: now), 4_000, accuracy: 2,
                       "a span held too counts once with the hold it overlaps, 50 ms on")
    }
}

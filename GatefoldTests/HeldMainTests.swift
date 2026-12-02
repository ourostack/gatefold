import GatefoldCore
import QuartzCore
import XCTest
@testable import Gatefold

/// A stalled load's wait asks `HeldMain` on its own clock (`StalledLoads.due`, gatefold#858): a hold told in media
/// time is found at the same moments on that clock, and a span it is told was held too counts once with it.
@MainActor
final class HeldMainTests: XCTestCase {
    func testAHoldIsFoundOnAnotherClockAtTheSameMoments() {
        let now = CACurrentMediaTime()
        // Two minutes back, clear of any hold a test before this one told.
        HeldMain.shared.held(from: now - 120, to: now - 117.7)
        let nowMs = 500_000
        XCTAssertEqual(HeldMain.shared.heldMs(fromMs: nowMs - 121_000, toMs: nowMs - 116_000, also: [], nowMs: nowMs), 2_300, accuracy: 2)
        XCTAssertEqual(HeldMain.shared.heldMs(fromMs: nowMs - 119_000, toMs: nowMs - 118_000, also: [], nowMs: nowMs), 1_000, accuracy: 2,
                       "only the part of the hold inside the span asked about")
        let alsoHeld = MainHolds.Span(fromMs: nowMs - 118_700, toMs: nowMs - 116_000)
        XCTAssertEqual(HeldMain.shared.heldMs(fromMs: nowMs - 121_000, toMs: nowMs - 116_000, also: [alsoHeld], nowMs: nowMs), 4_000, accuracy: 2,
                       "a span held too counts once with the hold it overlaps")
    }
}

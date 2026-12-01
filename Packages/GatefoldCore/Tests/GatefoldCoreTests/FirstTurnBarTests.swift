import Testing
@testable import GatefoldCore

/// The first turn of a launch against the turns after it, by each one's longest frame (`FrameHitches`).
struct FirstTurnBarTests {
    func turn(longest ms: Double) -> FrameHitches {
        FrameHitches(frames: 120, seconds: 2, refreshMs: 16.7, hitches: 1, hitchMs: ms - 16.7, ratio: (ms - 16.7) / 2,
                     longestMs: ms, longestAt: 0.5)
    }

    /// CI's iPad before the warm-up: a first turn's longest frame 905 ms, the turns after it 197 to 353 ms.
    @Test func aFirstTurnHeldFarPastTheOthersFails() {
        let bar = FirstTurnBar(first: turn(longest: 905), later: [197, 260, 353].map { turn(longest: $0) })
        #expect(!bar.passes)
        #expect(bar.allowedMs == 529.5)
    }

    @Test func aFirstTurnLikeTheOthersPasses() {
        let bar = FirstTurnBar(first: turn(longest: 300), later: [197, 260, 353].map { turn(longest: $0) })
        #expect(bar.passes)
    }

    /// Fast later turns still leave the first one 100 ms: a single frame's jitter on the runner isn't a hold.
    @Test func quickLaterTurnsLeaveTheFirstAHundredMilliseconds() {
        let bar = FirstTurnBar(first: turn(longest: 150), later: [60, 70].map { turn(longest: $0) })
        #expect(bar.allowedMs == 170)
        #expect(bar.passes)
    }

    /// No later turn measured, nothing to judge against: it doesn't pass.
    @Test func withoutLaterTurnsItDoesNotPass() {
        #expect(!FirstTurnBar(first: turn(longest: 50), later: []).passes)
    }

    @Test func itsSummaryNamesEachFigure() {
        let bar = FirstTurnBar(first: turn(longest: 905), later: [197, 353].map { turn(longest: $0) })
        #expect(bar.summary == "first turn's longest frame 905 ms; later turns' 197, 353 ms; allowed 530 ms")
    }
}

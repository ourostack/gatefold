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

    func launch(_ first: Double, _ later: [Double]) -> FirstTurnBar.Launch {
        FirstTurnBar.Launch(first: turn(longest: first), later: later.map { turn(longest: $0) })
    }

    /// Three cold launches judged by their medians, so one launch's stray frame neither fails nor passes the bar.
    /// CI's iPad without the curl drawn ahead (probe run 46796136828): first turns 494, 457 and 280 ms. The median,
    /// 457 ms, is past the 362 ms that the launches' median slowest later turn, 241 ms, allows.
    @Test func threeLaunchesWithoutThePrimeFailByTheirMedians() {
        let bar = FirstTurnBar(launches: [launch(494, [392, 398, 827]), launch(457, [174, 175, 222]),
                                          launch(280, [215, 241, 167])])
        #expect(bar.firstMs == 457)
        #expect(bar.laterMs == 241)
        #expect(bar.allowedMs == 361.5)
        #expect(!bar.passes)
    }

    /// The same probe with the curl drawn ahead: 323, 176 and 176 ms. Its first launch alone (323 against 313) fails.
    @Test func threeLaunchesWithThePrimePassByTheirMediansThoughOneAloneWouldNot() {
        let launches = [launch(323, [181, 208, 172]), launch(176, [112, 165, 96]), launch(176, [157, 180, 101])]
        #expect(!FirstTurnBar(launches: [launches[0]]).passes)
        let bar = FirstTurnBar(launches: launches)
        #expect(bar.firstMs == 176)
        #expect(bar.laterMs == 180)
        #expect(bar.passes)
    }

    /// An even count takes the mean of the middle two.
    @Test func twoLaunchesTakeTheMeanOfBoth() {
        let bar = FirstTurnBar(launches: [launch(200, [100]), launch(300, [200])])
        #expect(bar.firstMs == 250)
        #expect(bar.laterMs == 150)
    }

    /// A launch with no later turn measured leaves nothing to judge its first by: the bar doesn't pass.
    @Test func aLaunchWithoutLaterTurnsDoesNotPass() {
        #expect(!FirstTurnBar(launches: [launch(100, [200]), launch(100, [])]).passes)
        #expect(!FirstTurnBar(launches: []).passes)
    }

    @Test func threeLaunchesSummaryNamesEachLaunchAndTheMedians() {
        let bar = FirstTurnBar(launches: [launch(494, [392, 827]), launch(457, [222]), launch(280, [241, 167])])
        #expect(bar.summary == "median first turn's longest frame 457 ms (494, 457, 280); "
            + "median slowest later turn's 241 ms (827, 222, 241); allowed 362 ms")
    }
}

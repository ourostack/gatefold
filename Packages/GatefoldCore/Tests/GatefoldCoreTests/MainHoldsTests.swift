import Testing
@testable import GatefoldCore

/// A clock that counts only the time main was answering (gatefold#858, #885) asks how long main was held inside it.
@Suite struct MainHoldsTests {
    @Test func aHoldInsideTheSpanCountsWhole() {
        var holds = MainHolds()
        holds.held(fromMs: 100, toMs: 11_100)
        #expect(holds.heldMs(fromMs: 0, toMs: 11_200) == 11_000)
    }

    @Test func onlyThePartOfAHoldInsideTheSpanCounts() {
        var holds = MainHolds()
        holds.held(fromMs: 1_000, toMs: 5_000)
        #expect(holds.heldMs(fromMs: 3_000, toMs: 10_000) == 2_000)
        #expect(holds.heldMs(fromMs: 0, toMs: 2_000) == 1_000)
        #expect(holds.heldMs(fromMs: 6_000, toMs: 9_000) == 0)
    }

    /// A slow frame isn't a held thread.
    @Test func aGapNoLongerThanASecondIsNoHold() {
        var holds = MainHolds()
        holds.held(fromMs: 0, toMs: MainHolds.overMs)
        #expect(holds.heldMs(fromMs: 0, toMs: 5_000) == 0)
    }

    /// A hold told as it still runs on, then again by the frame that ended it, is one hold.
    @Test func aHoldToldTwiceCountsOnce() {
        var holds = MainHolds()
        holds.held(fromMs: 1_000, toMs: 4_000)
        holds.held(fromMs: 1_000, toMs: 6_000)
        #expect(holds.heldMs(fromMs: 0, toMs: 10_000) == 5_000)
    }

    @Test func aSpanTheCallerKnowsWasHeldCountsOnceWithTheRest() {
        var holds = MainHolds()
        holds.held(fromMs: 1_000, toMs: 3_000)
        let late = MainHolds.Span(fromMs: 2_500, toMs: 4_500)
        #expect(holds.heldMs(fromMs: 0, toMs: 10_000, also: [late]) == 3_500)
    }

    @Test func onlyTheLatestHoldsAreKept() {
        var holds = MainHolds()
        for i in 0..<40 { holds.held(fromMs: i * 10_000, toMs: i * 10_000 + 2_000) }
        #expect(holds.heldMs(fromMs: 0, toMs: 10_000) == 0, "the first hold, long past, was let go")
        #expect(holds.heldMs(fromMs: 390_000, toMs: 400_000) == 2_000)
    }
}

import Testing
@testable import GatefoldCore

/// A jump that gave up says so only over a page of words (`SettleWaits`, `ReaderPage.whenSettled`). Each way a wait ends
/// leaves nothing waiting, and only a settled page lets them say anything.
@Suite struct SettleWaitsTests {
    @Test func aSettledPageLetsEveryWaitGoOnInTheOrderTheyCame() {
        var waits = SettleWaits<Int>()
        waits.add(1)
        waits.add(2)
        #expect(waits.end(.settled) == [1, 2])
        #expect(waits.isEmpty)
    }

    /// The chapter stalls for good, so the page never settles: once the page says it didn't load, its own Try again takes
    /// over, and nothing waits on for it. So does a move of his, or the close.
    @Test(arguments: [SettleWaits<Int>.End.pageSaysItDidntLoad, .hisMove, .closed])
    func anyOtherEndDropsTheWaitsAndLetsNoneGoOn(_ end: SettleWaits<Int>.End) {
        var waits = SettleWaits<Int>()
        waits.add(1)
        #expect(waits.end(end).isEmpty, "a wait went on after \(end.rawValue)")
        #expect(waits.isEmpty, "a wait was left waiting after \(end.rawValue)")
        #expect(waits.end(.settled).isEmpty, "a dropped wait went on once the page settled")
    }

    @Test func aWaitAddedAfterAnEndWaitsAfresh() {
        var waits = SettleWaits<Int>()
        waits.add(1)
        _ = waits.end(.pageSaysItDidntLoad)
        waits.add(2)
        #expect(waits.end(.settled) == [2])
    }
}

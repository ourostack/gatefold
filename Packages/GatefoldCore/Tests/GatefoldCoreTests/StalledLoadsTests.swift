import Testing
@testable import GatefoldCore

/// gatefold#858: a turn into a chapter whose load was answered 2 s in and then stood still for 15 minutes left a spinner
/// with no end on main's iPad. A load that stands still `reloadAfter` past its answer is loaded again, once; a reload
/// that stands still as long, and a further `messageAfter`, has the page say it didn't load.
struct StalledLoadsTests {
    typealias Loads = StalledLoads<Int>

    @Test func theWaitsAreThreeSecondsThenTenMoreAndOneMayRunOutASecondLate() {
        #expect(Loads.reloadAfter == .seconds(3))
        #expect(Loads.messageAfter == .seconds(10))
        #expect(Loads.lateMs == 1_000)
    }

    @Test func anAnsweredLoadIsWaitedOnForThreeSeconds() {
        var loads = Loads()
        #expect(loads.answered(1, ms: 1_000) == Loads.reloadAfter)
        // Told twice, it is one wait: the first one stands.
        #expect(loads.answered(1, ms: 1_000) == nil)
    }

    @Test func stillAtItsWaitItIsReloadedThenStillPastTheReloadsItSaysSo() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.due(1, ms: 4_000) == .init(step: .reload, next: Loads.reloadAfter + Loads.messageAfter))
        #expect(!loads.saysItDidntLoad(1))
        #expect(!loads.anySaysItDidntLoad)
        #expect(loads.due(1, ms: 17_000) == .init(step: .message, next: nil))
        #expect(loads.saysItDidntLoad(1))
        #expect(loads.anySaysItDidntLoad)
        // Nothing more after the message.
        #expect(loads.due(1, ms: 30_000) == nil)
    }

    @Test func aLoadThatLoadsBeforeItsWaitIsNeverReloadedNorReported() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.ended(1, .loaded, ms: 2_000) == nil)
        #expect(loads.due(1, ms: 4_000) == nil, "a wait that runs out after the load ended does nothing")
    }

    @Test func aReloadThatLoadsSaysHowLongItTook() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.ended(1, .loaded, ms: 5_200) == .init(id: 1, end: .loaded, msAfterReload: 1_200, messageShown: false))
        #expect(loads.due(1, ms: 17_000) == nil, "the message wait of a reload that loaded does nothing")
    }

    /// The first load finished just after its reload began, before the reload committed (gatefold#880): its page
    /// stays and the reload is stopped. That is the first load loading, so its time is the first load's, not the
    /// reload's, and no reload is counted as having loaded.
    @Test func aFirstLoadThatWinsItsReloadSaysSo() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.ended(1, .firstLoadWon, ms: 4_251) == .init(id: 1, end: .firstLoadWon, msAfterReload: nil, messageShown: false))
        #expect(StalledLoads<Int>.End.firstLoadWon.rawValue == "first load won")
        #expect(loads.due(1, ms: 17_000) == nil, "its message wait does nothing")
    }

    @Test func aReloadThatLoadsAfterItsMessageSaysSoToo() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        _ = loads.due(1, ms: 17_000)
        #expect(loads.ended(1, .loaded, ms: 20_000) == .init(id: 1, end: .loaded, msAfterReload: 16_000, messageShown: true))
        #expect(!loads.saysItDidntLoad(1))
        #expect(!loads.anySaysItDidntLoad)
    }

    @Test func aReloadTakenDownOrFailedIsReportedAsSuch() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.answered(2, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        _ = loads.due(2, ms: 4_000)
        #expect(loads.ended(1, .gone, ms: 6_000) == .init(id: 1, end: .gone, msAfterReload: nil, messageShown: false))
        #expect(loads.ended(2, .failed, ms: 6_000) == .init(id: 2, end: .failed, msAfterReload: nil, messageShown: false))
    }

    /// Each load is its own: one's reload is not another's.
    @Test func loadsAreWaitedOnApart() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.answered(2, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.due(2, ms: 4_500)?.step == .reload)
        #expect(loads.ended(2, .loaded, ms: 5_000)?.msAfterReload == 500)
        #expect(loads.due(1, ms: 17_000)?.step == .message)
    }

    /// The book closed: every load reloaded and still under way is reported gone.
    @Test func theBookClosingReportsReloadsStillUnderWayAsGone() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.answered(2, ms: 1_000)
        _ = loads.due(2, ms: 4_000)
        #expect(loads.end() == [.init(id: 2, end: .gone, msAfterReload: nil, messageShown: false)])
        #expect(loads.due(1, ms: 4_000) == nil)
    }
    /// A wait that runs out more than `lateMs` late ran out on a main thread that was held: the load's own events were
    /// held with it, so its stillness wasn't watched. It waits again before it is loaded again. In #880's unit runs the
    /// main thread was held about 6 s with a chapter's load just answered; the wait ran out the moment it was let go,
    /// and the load, whose finish was waiting behind it, was loaded again 67 ms before it would have loaded anyway.
    @Test func aWaitThatRunsOutLateWaitsAgainBeforeTheLoadIsLoadedAgain() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.due(1, ms: 9_000) == .init(step: .wait, next: Loads.reloadAfter))
        #expect(loads.due(1, ms: 12_000) == .init(step: .reload, next: Loads.reloadAfter + Loads.messageAfter))
    }

    @Test func aLoadThatLoadsWhileItWaitsAgainIsNeverReloaded() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 9_000)
        #expect(loads.ended(1, .loaded, ms: 9_067) == nil)
        #expect(loads.due(1, ms: 12_000) == nil)
    }

    /// The same for a reload's wait: the page says it didn't load only after its wait was watched.
    @Test func aReloadsWaitThatRunsOutLateWaitsAgainBeforeThePageSaysSo() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.due(1, ms: 25_000) == .init(step: .wait, next: Loads.reloadAfter))
        #expect(!loads.saysItDidntLoad(1))
        #expect(loads.due(1, ms: 28_000) == .init(step: .message, next: nil))
        #expect(loads.ended(1, .loaded, ms: 29_000) == .init(id: 1, end: .loaded, msAfterReload: 25_000, messageShown: true))
    }

    /// Up to `lateMs` late, a wait is a wait.
    @Test func aWaitThatRunsOutASecondLateStillCounts() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.due(1, ms: 5_000)?.step == .reload)
        #expect(loads.due(1, ms: 18_000)?.step == .message)
    }
}

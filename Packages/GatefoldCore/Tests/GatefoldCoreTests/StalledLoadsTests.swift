import Testing
@testable import GatefoldCore

/// gatefold#858: a turn into a chapter whose load was answered 2 s in and then stood still for 15 minutes left a spinner
/// with no end on main's iPad. A load that stands still `reloadAfter` past its answer is loaded again, once; a reload
/// that stands still as long, and a further `messageAfter`, has the page say it didn't load.
struct StalledLoadsTests {
    typealias Loads = StalledLoads<Int>

    @Test func theWaitsAreThreeSecondsThenTenMore() {
        #expect(Loads.reloadAfter == .seconds(3))
        #expect(Loads.messageAfter == .seconds(10))
    }

    @Test func anAnsweredLoadIsWaitedOnForThreeSeconds() {
        var loads = Loads()
        #expect(loads.answered(1) == Loads.reloadAfter)
        // Told twice, it is one wait: the first one stands.
        #expect(loads.answered(1) == nil)
    }

    @Test func stillAtItsWaitItIsReloadedThenStillPastTheReloadsItSaysSo() {
        var loads = Loads()
        _ = loads.answered(1)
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
        _ = loads.answered(1)
        #expect(loads.ended(1, .loaded, ms: 2_000) == nil)
        #expect(loads.due(1, ms: 4_000) == nil, "a wait that runs out after the load ended does nothing")
    }

    @Test func aReloadThatLoadsSaysHowLongItTook() {
        var loads = Loads()
        _ = loads.answered(1)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.ended(1, .loaded, ms: 5_200) == .init(id: 1, end: .loaded, msAfterReload: 1_200, messageShown: false))
        #expect(loads.due(1, ms: 17_000) == nil, "the message wait of a reload that loaded does nothing")
    }

    @Test func aReloadThatLoadsAfterItsMessageSaysSoToo() {
        var loads = Loads()
        _ = loads.answered(1)
        _ = loads.due(1, ms: 4_000)
        _ = loads.due(1, ms: 17_000)
        #expect(loads.ended(1, .loaded, ms: 20_000) == .init(id: 1, end: .loaded, msAfterReload: 16_000, messageShown: true))
        #expect(!loads.saysItDidntLoad(1))
        #expect(!loads.anySaysItDidntLoad)
    }

    @Test func aReloadTakenDownOrFailedIsReportedAsSuch() {
        var loads = Loads()
        _ = loads.answered(1)
        _ = loads.answered(2)
        _ = loads.due(1, ms: 4_000)
        _ = loads.due(2, ms: 4_000)
        #expect(loads.ended(1, .gone, ms: 6_000) == .init(id: 1, end: .gone, msAfterReload: nil, messageShown: false))
        #expect(loads.ended(2, .failed, ms: 6_000) == .init(id: 2, end: .failed, msAfterReload: nil, messageShown: false))
    }

    /// Each load is its own: one's reload is not another's.
    @Test func loadsAreWaitedOnApart() {
        var loads = Loads()
        _ = loads.answered(1)
        _ = loads.answered(2)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.due(2, ms: 4_500)?.step == .reload)
        #expect(loads.ended(2, .loaded, ms: 5_000)?.msAfterReload == 500)
        #expect(loads.due(1, ms: 17_000)?.step == .message)
    }

    /// The book closed: every load reloaded and still under way is reported gone.
    @Test func theBookClosingReportsReloadsStillUnderWayAsGone() {
        var loads = Loads()
        _ = loads.answered(1)
        _ = loads.answered(2)
        _ = loads.due(2, ms: 4_000)
        #expect(loads.end() == [.init(id: 2, end: .gone, msAfterReload: nil, messageShown: false)])
        #expect(loads.due(1, ms: 4_000) == nil)
    }
}

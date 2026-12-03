import Testing
@testable import GatefoldCore

/// gatefold#858: a turn into a chapter whose load was answered 2 s in and then stood still for 15 minutes left a spinner
/// with no end on main's iPad. A load that stands still `replaceAfter` past its answer is replaced, once, by a fresh page
/// for the same place; if neither loads in as long and a further `messageAfter`, the page says it didn't load.
struct StalledLoadsTests {
    typealias Loads = StalledLoads<Int>

    @Test func theWaitsAreThreeSecondsThenTenMoreAndMainMayBeHeldASecondInOne() {
        #expect(Loads.replaceAfter == .seconds(3))
        #expect(Loads.messageAfter == .seconds(10))
        #expect(Loads.heldMs == 1_000)
    }

    @Test func anAnsweredLoadIsWaitedOnForThreeSeconds() {
        var loads = Loads()
        #expect(loads.answered(1, ms: 1_000) == Loads.replaceAfter)
        // Told twice, it is one wait: the first one stands.
        #expect(loads.answered(1, ms: 1_000) == nil)
    }

    /// Main's iPad, run 46790996619: a jump's chapter load's document request reached the server 5.4 s in and was never
    /// answered; the wait began only on an answer, so nothing replaced it and nothing said it didn't load, a blank page
    /// for 3 minutes. The wait begins when the request reaches the server, and is replaced 3 s on, then says so 10 s later.
    @Test func aRequestAtTheServerThatIsNeverAnsweredIsReplacedThenSaysSo() {
        var loads = Loads()
        #expect(loads.reached(4, ms: 5_409) == Loads.replaceAfter)
        #expect(loads.due(4, ms: 8_409) == .init(step: .replace, next: Loads.replaceAfter + Loads.messageAfter))
        #expect(loads.due(4, ms: 21_409) == .init(step: .message, next: nil))
        #expect(loads.saysItDidntLoad(4))
    }

    /// The answer of a request already at the server is part of the same wait, not a new one: on CI the answer comes in
    /// the same millisecond as the request (probe run 46557736500).
    @Test func anAnswerAfterItsRequestReachedTheServerKeepsTheSameWait() {
        var loads = Loads()
        _ = loads.reached(1, ms: 1_000)
        #expect(loads.answered(1, ms: 1_000) == nil)
        #expect(loads.reached(1, ms: 2_000) == nil, "asked again by the same load: one wait")
        #expect(loads.due(1, ms: 4_000)?.step == .replace)
    }

    @Test func stillAtItsWaitItIsReplacedThenStillPastTheReplacementsItSaysSo() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.due(1, ms: 4_000) == .init(step: .replace, next: Loads.replaceAfter + Loads.messageAfter))
        #expect(!loads.saysItDidntLoad(1))
        #expect(!loads.anySaysItDidntLoad)
        #expect(loads.due(1, ms: 17_000) == .init(step: .message, next: nil))
        #expect(loads.saysItDidntLoad(1))
        #expect(loads.anySaysItDidntLoad)
        // Nothing more after the message.
        #expect(loads.due(1, ms: 30_000) == nil)
    }

    /// Main run 47094027092 (ipad-place-jumps): the fresh page's page process took 6.3 s to start and its document
    /// request reached the server 11.2 s after it began (gatefold#94), was answered 18 ms later, and 1.6 s after that,
    /// 13 s into the replacement, the page said it didn't load while the fresh page was still loading. Its request at the
    /// server, its answer and its commit are each the fresh page moving on: each gives it `replaceAfter` from then, as a
    /// load gets after its own request, and the message waits for that.
    @Test func aFreshPageThatMovesOnLateGetsItsOwnWaitBeforeThePageSaysItDidntLoad() {
        var loads = Loads()
        _ = loads.reached(3, ms: 0)
        _ = loads.due(3, ms: 3_000)
        #expect(loads.freshPageMoved(3, .requested, ms: 14_181) == .milliseconds(3_000), "the message, due at 16 s, waits to 17.2 s")
        #expect(loads.freshPageMoved(3, .answered, ms: 14_199) == .milliseconds(3_000))
        #expect(loads.due(3, ms: 17_199) == .init(step: .message, next: nil), "standing still 3 s past its answer, it says so")
    }

    @Test func aFreshPageThatLoadsInItsOwnWaitIsSwappedInWithNoMessage() {
        var loads = Loads()
        _ = loads.reached(3, ms: 0)
        _ = loads.due(3, ms: 3_000)
        _ = loads.freshPageMoved(3, .answered, ms: 14_199)
        #expect(loads.ended(3, .replaced, ms: 15_400) == .init(id: 3, end: .replaced, msAfterReplacement: 12_400, messageShown: false))
    }

    /// Only a step the fresh page hasn't taken before counts, and only one that leaves it less than `replaceAfter`: no
    /// repeated report of the same step moves the message on, nor does an early step.
    @Test func aFreshPagesStepCountsOnceAndOnlyNearTheMessage() {
        var loads = Loads()
        _ = loads.reached(3, ms: 0)
        _ = loads.due(3, ms: 3_000)
        #expect(loads.freshPageMoved(3, .requested, ms: 4_000) == nil, "7 s after it is still well before the message at 16 s")
        #expect(loads.freshPageMoved(3, .committed, ms: 15_000) == .milliseconds(3_000))
        #expect(loads.freshPageMoved(3, .committed, ms: 17_500) == nil, "a commit told again is no new step")
        #expect(loads.freshPageMoved(3, .requested, ms: 17_600) == nil, "nor a request asked again")
        #expect(loads.due(3, ms: 18_000) == .init(step: .message, next: nil))
    }

    /// The longest he waits with nothing after the fresh page begins: 13 s, and 3 s more for each of its three steps, the
    /// last just before its time ran out: 22 s. The host waits on the fresh page no longer (`freshPageLimit`).
    @Test func theLongestWaitForAFreshPageIsTwentyTwoSeconds() {
        var loads = Loads()
        _ = loads.reached(3, ms: 0)
        _ = loads.due(3, ms: 3_000)
        _ = loads.freshPageMoved(3, .requested, ms: 15_999)
        _ = loads.freshPageMoved(3, .answered, ms: 18_998)
        #expect(loads.freshPageMoved(3, .committed, ms: 21_997) == .milliseconds(3_000))
        #expect(loads.due(3, ms: 24_997) == .init(step: .message, next: nil))
        #expect(Loads.freshPageLimit == .seconds(22))
        #expect(24_997 - 3_000 <= 22_000)
    }

    @Test func aStepOfAPageNotBeingReplacedCountsForNothing() {
        var loads = Loads()
        #expect(loads.freshPageMoved(3, .answered, ms: 1_000) == nil, "no load")
        _ = loads.reached(3, ms: 0)
        #expect(loads.freshPageMoved(3, .answered, ms: 2_900) == nil, "not replaced yet")
        _ = loads.due(3, ms: 3_000)
        _ = loads.due(3, ms: 16_000)
        #expect(loads.freshPageMoved(3, .answered, ms: 16_100) == nil, "the page already said it didn't load")
    }

    @Test func aLoadThatLoadsBeforeItsWaitIsNeverReplacedNorReported() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.ended(1, .loaded, ms: 2_000) == nil)
        #expect(loads.due(1, ms: 4_000) == nil, "a wait that runs out after the load ended does nothing")
    }

    @Test func aLoadThatLoadsAfterItsReplacementBeganSaysHowLongItTook() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.ended(1, .loaded, ms: 5_200) == .init(id: 1, end: .loaded, msAfterReplacement: 1_200, messageShown: false))
        #expect(loads.due(1, ms: 17_000) == nil, "the message wait of a load that loaded does nothing")
    }

    /// Its own load finished after its fresh page began loading, before that page was swapped in (gatefold#880): its
    /// page stays, the fresh page is dropped, and the time is its own load's.
    @Test func aLoadThatFinishesBeforeItsFreshPageIsSwappedInKeepsItsPage() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.ended(1, .loaded, ms: 4_251) == .init(id: 1, end: .loaded, msAfterReplacement: 251, messageShown: false))
        #expect(loads.due(1, ms: 17_000) == nil, "its message wait does nothing")
    }

    /// A load still standing still is replaced by a fresh page for the same place, loaded in new web views behind it,
    /// and that page swapped in once it has loaded says how long it took (gatefold#858, #880).
    @Test func aFreshPageSwappedInSaysHowLongItTook() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.ended(1, .replaced, ms: 5_200) == .init(id: 1, end: .replaced, msAfterReplacement: 1_200, messageShown: false))
        #expect(StalledLoads<Int>.End.replaced.rawValue == "replaced")
        #expect(loads.due(1, ms: 17_000) == nil)
    }

    @Test func aLoadThatLoadsAfterItsMessageSaysSoToo() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        _ = loads.due(1, ms: 17_000)
        #expect(loads.ended(1, .loaded, ms: 20_000) == .init(id: 1, end: .loaded, msAfterReplacement: 16_000, messageShown: true))
        #expect(!loads.saysItDidntLoad(1))
        #expect(!loads.anySaysItDidntLoad)
    }

    @Test func aReplacedLoadTakenDownOrFailedIsReportedAsSuch() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.answered(2, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        _ = loads.due(2, ms: 4_000)
        #expect(loads.ended(1, .gone, ms: 6_000) == .init(id: 1, end: .gone, msAfterReplacement: nil, messageShown: false))
        #expect(loads.ended(2, .failed, ms: 6_000) == .init(id: 2, end: .failed, msAfterReplacement: nil, messageShown: false))
    }

    /// Each load is its own: one's replacement is not another's.
    @Test func loadsAreWaitedOnApart() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.answered(2, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.due(2, ms: 4_500)?.step == .replace)
        #expect(loads.ended(2, .loaded, ms: 5_000)?.msAfterReplacement == 500)
        #expect(loads.due(1, ms: 17_000)?.step == .message)
    }

    /// The book closed: every load being replaced and still under way is reported gone.
    @Test func theBookClosingReportsReplacementsStillUnderWayAsGone() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.answered(2, ms: 1_000)
        _ = loads.due(2, ms: 4_000)
        #expect(loads.end() == [.init(id: 2, end: .gone, msAfterReplacement: nil, messageShown: false)])
        #expect(loads.due(1, ms: 4_000) == nil)
    }
    /// A wait that runs out more than `heldMs` late ran out on a main thread that was held: the load's own events were
    /// held with it, so its stillness wasn't watched. It waits again before it is replaced. In #880's unit runs the
    /// main thread was held about 6 s with a chapter's load just answered; the wait ran out the moment it was let go,
    /// and the load, whose finish was waiting behind it, was loaded again 67 ms before it would have loaded anyway.
    @Test func aWaitThatRunsOutLateWaitsAgainBeforeTheLoadIsReplaced() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.due(1, ms: 9_000) == .init(step: .wait, next: Loads.replaceAfter))
        #expect(loads.due(1, ms: 12_000) == .init(step: .replace, next: Loads.replaceAfter + Loads.messageAfter))
    }

    @Test func aLoadThatLoadsWhileItWaitsAgainIsNeverReplaced() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 9_000)
        #expect(loads.ended(1, .loaded, ms: 9_067) == nil)
        #expect(loads.due(1, ms: 12_000) == nil)
    }

    /// The same for a replacement's wait: the page says it didn't load only after its wait was watched.
    @Test func aReplacementsWaitThatRunsOutLateWaitsAgainBeforeThePageSaysSo() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000)
        #expect(loads.due(1, ms: 25_000) == .init(step: .wait, next: Loads.replaceAfter))
        #expect(!loads.saysItDidntLoad(1))
        #expect(loads.due(1, ms: 28_000) == .init(step: .message, next: nil))
        #expect(loads.ended(1, .loaded, ms: 29_000) == .init(id: 1, end: .loaded, msAfterReplacement: 25_000, messageShown: true))
    }

    /// Up to `heldMs` late, a wait is a wait.
    @Test func aWaitThatRunsOutASecondLateStillCounts() {
        var loads = Loads()
        _ = loads.answered(1, ms: 1_000)
        #expect(loads.due(1, ms: 5_000)?.step == .replace)
        #expect(loads.due(1, ms: 18_000)?.step == .message)
    }

    /// Main held 2.3 s inside a wait that still ran out on time: the load's own events were held behind it for most of
    /// its wait, so its stillness wasn't watched, and it waits again before it is replaced. The wait ran out only a
    /// moment late, so the late rule never saw the hold; only main's frames did (`MainHolds`).
    @Test func aWaitWithMainHeldInsideItWaitsAgainThoughItRunsOutOnTime() {
        var loads = Loads()
        var holds = MainHolds()
        _ = loads.answered(1, ms: 1_000)
        holds.held(fromMs: 1_500, toMs: 3_800)
        #expect(loads.due(1, ms: 4_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) } == .init(step: .wait, next: Loads.replaceAfter))
        #expect(loads.due(1, ms: 7_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) } == .init(step: .replace, next: Loads.replaceAfter + Loads.messageAfter))
    }

    /// The same for a replacement's wait: the page says it didn't load only after its wait was watched.
    @Test func aReplacementsWaitWithMainHeldInsideItWaitsAgainBeforeThePageSaysSo() {
        var loads = Loads()
        var holds = MainHolds()
        _ = loads.answered(1, ms: 1_000)
        _ = loads.due(1, ms: 4_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) }
        holds.held(fromMs: 10_000, toMs: 16_500)
        #expect(loads.due(1, ms: 17_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) } == .init(step: .wait, next: Loads.replaceAfter))
        #expect(!loads.saysItDidntLoad(1))
        #expect(loads.due(1, ms: 20_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) } == .init(step: .message, next: nil))
    }

    /// Held a second or less in all, or held before its wait began, a wait is a wait.
    @Test func aWaitHeldASecondOrBeforeItBeganStillCounts() {
        var loads = Loads()
        var holds = MainHolds()
        holds.held(fromMs: 0, toMs: 2_500)
        _ = loads.answered(1, ms: 1_000)
        _ = loads.answered(2, ms: 2_500)
        holds.held(fromMs: 3_000, toMs: 3_900)
        #expect(loads.due(1, ms: 4_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) }?.step == .wait, "held 1.5 s of its wait")
        #expect(loads.due(2, ms: 5_500) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) }?.step == .replace, "held only before it began, and under a second inside it")
    }

    /// A hold that runs on past the wait's end, which ran out late, counts once: the late time is the hold.
    @Test func aHoldThatMadeTheWaitLateCountsOnce() {
        var loads = Loads()
        var holds = MainHolds()
        _ = loads.answered(1, ms: 1_000)
        holds.held(fromMs: 3_500, toMs: 9_000)
        #expect(loads.due(1, ms: 9_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) } == .init(step: .wait, next: Loads.replaceAfter))
        #expect(loads.due(1, ms: 12_000) { holds.heldMs(fromMs: $0, toMs: $1, also: $2) }?.step == .replace)
    }
}

import Testing
@testable import GatefoldCore

/// gatefold#94: a chapter whose load never ends leaves its page blank for minutes, and nothing said where it was stuck.
/// The reader now logs, for each load it watches, when its document's request reached the navigator's server and when
/// the server answered it, and a load that stands still says, at 15 s, 60 s and 180 s still, where it stands. Only
/// what is logged changes: no load is started again.
struct ChapterLoadsTests {
    typealias Loads = ChapterLoads<Int>
    let atServer = Loads.State(loading: true, progress: 0.1, document: nil, documents: 0, requested: true, answered: false)

    func look(_ id: Int, loaded: Bool = false, _ state: Loads.State? = nil) -> Loads.Look {
        .init(id: id, loaded: loaded, state: state ?? atServer)
    }

    /// The host's watch: a look each second from `from` through `through` at `looks`. Every event, in order.
    @discardableResult
    func watch(_ loads: inout Loads, _ looks: [Loads.Look], from: Int, through: Int) -> [Loads.Event] {
        stride(from: from, through: through, by: 1_000).flatMap { loads.look(looks, ms: $0) }
    }

    func stood(_ events: [Loads.Event]) -> [Int] {
        events.compactMap { if case .stoodStill = $0.what { $0.ms } else { nil } }
    }

    @Test func aLoadStillFor15sSaysWhereItStands() {
        var loads = Loads()
        #expect(stood(watch(&loads, [look(1)], from: 0, through: 14_000)).isEmpty)
        let events = watch(&loads, [look(1)], from: 15_000, through: 15_000)
        #expect(events == [.init(id: 1, what: .stoodStill(stillMs: 15_000, looks: 15), ms: 15_000, requested: true, answered: false)])
    }

    /// At 15 s, 60 s and 180 s still, then never again: the 188 s kind is told three times, not every second.
    @Test func aLoadStillForGoodSaysSoAt15And60And180sAndNoMore() {
        var loads = Loads()
        let events = watch(&loads, [look(1)], from: 0, through: 600_000)
        #expect(stood(events) == [15_000, 60_000, 180_000])
        #expect(loads.isWatching, "a load still under way is watched, for how it ends")
    }

    /// A load told at 15 s that moves and then stands still again is told next at 60 s still: each mark is told once.
    @Test func aLoadThatMovesAfterAMarkIsToldAtTheNextMark() {
        var loads = Loads()
        #expect(stood(watch(&loads, [look(1)], from: 0, through: 20_000)) == [15_000])
        var moved = atServer
        moved.progress = 0.5
        let events = watch(&loads, [look(1, moved)], from: 21_000, through: 100_000)
        #expect(stood(events) == [81_000], "60 s still from 21 s, not 15 s again")
    }

    @Test func aLoadThatChangesIsNotStill() {
        var loads = Loads()
        var state = atServer
        for ms in stride(from: 0, through: 120_000, by: 1_000) {
            if ms % 10_000 == 0 { state.progress += 0.05 }
            #expect(stood(loads.look([look(1, state)], ms: ms)).isEmpty, "said still at \(ms) ms while it changed")
        }
        #expect(stood(watch(&loads, [look(1, state)], from: 121_000, through: 135_000)) == [135_000])
    }

    @Test func eachPartOfTheLoadCountsAsAChange() {
        for changed in [
            Loads.State(loading: false, progress: 0.1, document: nil, documents: 0, requested: true, answered: false),
            Loads.State(loading: true, progress: 0.5, document: nil, documents: 0, requested: true, answered: false),
            Loads.State(loading: true, progress: 0.1, document: 7, documents: 0, requested: true, answered: false),
            Loads.State(loading: true, progress: 0.1, document: nil, documents: 1, requested: true, answered: false),
            Loads.State(loading: true, progress: 0.1, document: nil, documents: 0, requested: true, answered: true),
        ] {
            var loads = Loads()
            watch(&loads, [look(1)], from: 0, through: 9_000)
            let events = watch(&loads, [look(1, changed)], from: 10_000, through: 30_000)
            #expect(stood(events) == [25_000], "\(changed) restarts the still time")
        }
    }

    /// A load whose request never reached the server is still all the same, and says so: that is WebKit's stall, which
    /// is what the log is for.
    @Test func aLoadStillBeforeItsRequestReachedTheServerSaysSo() {
        var loads = Loads()
        var waiting = atServer
        waiting.requested = false
        let events = watch(&loads, [look(1, waiting)], from: 0, through: 15_000)
        #expect(events == [.init(id: 1, what: .stoodStill(stillMs: 15_000, looks: 15), ms: 15_000, requested: false, answered: false)])
    }

    /// A spread the navigator doesn't follow the request of (fixed layout) says so: unknown, not "not reached".
    @Test func aLoadWhoseRequestIsNotFollowedSaysUnknown() {
        var loads = Loads()
        var unfollowed = atServer
        unfollowed.requested = nil
        unfollowed.answered = nil
        let events = watch(&loads, [look(1, unfollowed)], from: 0, through: 15_000)
        #expect(events.map(\.requested) == [nil])
    }

    /// The host looks when a load moves and when its next mark is due (`nextDueMs`), so a quiet minute between looks is
    /// still time: one look on time counts all of it.
    @Test func aLookWithinTwoSecondsOfTheMarkCountsTheWholeGap() {
        var loads = Loads()
        _ = loads.look([look(1)], ms: 0)
        #expect(stood(loads.look([look(1)], ms: 5_000)).isEmpty)
        #expect(stood(loads.look([look(1)], ms: 17_000)) == [17_000])
    }

    /// A still mark says how many looks it took: a host that looks only when something moves or a mark comes due
    /// takes one look for 15 s still, not fifteen.
    @Test func aStillMarkSaysHowManyLooksItTook() throws {
        var loads = Loads()
        _ = loads.look([look(1)], ms: 0)
        let due = try #require(loads.nextDueMs)
        #expect(loads.look([look(1)], ms: due).map(\.what) == [.stoodStill(stillMs: 15_000, looks: 1)])
        var moved = atServer
        moved.progress = 0.5
        _ = loads.look([look(1, moved)], ms: 20_000)
        _ = loads.look([look(1, moved)], ms: 50_000)
        #expect(loads.look([look(1, moved)], ms: 80_000).map(\.what) == [.stoodStill(stillMs: 60_000, looks: 2)],
                "counted from its last change")
    }

    /// A look more than 2 s after the mark was due (the app suspended, or its main thread held) counts 2 s still, not
    /// the minute: the hold may have held the load, which the navigator's server answers on the main thread.
    @Test func aLateLookCountsAtMostTwoSecondsStill() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 10_000)
        #expect(stood(loads.look([look(1)], ms: 70_000)).isEmpty)
        #expect(loads.nextDueMs == 73_000, "3 s still to go")
        #expect(stood(loads.look([look(1)], ms: 73_000)) == [73_000])
    }

    /// A main thread so starved that every look comes 5.5 s after it was due still sees a stall, later.
    @Test func looksAlwaysLateStillSeeAStall() {
        var loads = Loads()
        var events = loads.look([look(1)], ms: 0)
        while stood(events).isEmpty, let due = loads.nextDueMs, due < 600_000 {
            events = loads.look([look(1)], ms: due + 5_500)
        }
        #expect(events.map(\.what) == [.stoodStill(stillMs: 16_000, looks: 8)], "15 s still at 2 s a look")
    }

    /// The app left the foreground: its loads are throttled, not stalled, so their still time starts again.
    @Test func leavingTheForegroundStartsTheStillTimeAgain() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 10_000)
        loads.restartStillTime(ms: 10_500)
        #expect(stood(watch(&loads, [look(1)], from: 11_000, through: 30_000)) == [26_000])
    }

    /// The request reaching the server and its answer are each told once, with the time since the load was first seen.
    @Test func theRequestReachingTheServerAndItsAnswerAreToldOnce() {
        var loads = Loads()
        var state = atServer
        state.requested = false
        watch(&loads, [look(1, state)], from: 0, through: 4_000)
        state.requested = true
        var events = watch(&loads, [look(1, state)], from: 5_000, through: 6_000)
        #expect(events == [.init(id: 1, what: .requestReached, ms: 5_000, requested: true, answered: false)])
        state.answered = true
        events = watch(&loads, [look(1, state)], from: 7_000, through: 8_000)
        #expect(events == [.init(id: 1, what: .responseFinished, ms: 7_000, requested: true, answered: true)])
    }

    /// A load first seen with its request already answered has nothing to tell until it stands still.
    @Test func aRequestAlreadyAnsweredWhenFirstSeenIsNotTold() {
        var loads = Loads()
        var state = atServer
        state.answered = true
        #expect(watch(&loads, [look(1, state)], from: 0, through: 5_000).isEmpty)
    }

    /// A load that stood still says how it ended once: loaded, taken down still loading, or shown where it stands.
    @Test func aLoadThatStoodStillSaysHowItEnded() {
        var loads = Loads()
        watch(&loads, [look(1), look(2), look(3)], from: 0, through: 16_000)
        let ended = loads.look([look(1, loaded: true), look(3)], ms: 17_000)
        #expect(ended.contains(.init(id: 1, what: .ended(.loaded), ms: 17_000, requested: true, answered: false)))
        #expect(ended.contains(.init(id: 2, what: .ended(.gone), ms: 17_000, requested: true, answered: false)))
        let shown = loads.shownAsItStands(3, ms: 18_000)
        #expect(shown == .init(id: 3, what: .ended(.shown), ms: 18_000, requested: true, answered: false))
        #expect(stood(watch(&loads, [look(3)], from: 19_000, through: 200_000)).isEmpty, "a page shown is not watched")
    }

    /// A load that never stood still ends without a word: only stalls are worth a line.
    @Test func aLoadThatNeverStoodStillEndsQuietly() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 5_000)
        #expect(loads.look([look(1, loaded: true)], ms: 6_000).isEmpty)
        #expect(!loads.isWatching, "nothing left to watch")
    }

    /// The book closed: every load still under way that stood still is told taken down.
    @Test func closingTellsEachStillLoadTakenDown() {
        var loads = Loads()
        watch(&loads, [look(1), look(2)], from: 0, through: 15_000)
        watch(&loads, [look(1), look(2, loaded: true)], from: 16_000, through: 16_000)
        watch(&loads, [look(1), look(3)], from: 17_000, through: 17_000)
        #expect(loads.end(ms: 20_000) == [.init(id: 1, what: .ended(.gone), ms: 20_000, requested: true, answered: false)])
        #expect(!loads.isWatching)
    }

    /// When the next mark of any load watched is due: the host's one deadline, so it looks only when something moves
    /// or a mark comes due, not every second.
    @Test func theNextDueMarkIsTheEarliestOfAnyLoadWatched() {
        var loads = Loads()
        #expect(loads.nextDueMs == nil, "nothing watched")
        _ = loads.look([look(1)], ms: 0)
        #expect(loads.nextDueMs == 15_000)
        _ = loads.look([look(1)], ms: 5_000)
        #expect(loads.nextDueMs == 15_000, "a look that sees no change keeps the mark")
        var moved = atServer
        moved.progress = 0.5
        _ = loads.look([look(1, moved), look(2)], ms: 8_000)
        #expect(loads.nextDueMs == 23_000, "load 2's mark, seen at 8 s; load 1 moved at 8 s too")
        _ = loads.look([look(1, moved)], ms: 23_000)
        #expect(loads.nextDueMs == 68_000, "load 1 told at 15 s still, next at 60 s still")
    }

    @Test func aLoadThatHasToldEveryMarkHasNoneDue() {
        var loads = Loads()
        var events: [Loads.Event] = []
        events += loads.look([look(1)], ms: 0)
        while let due = loads.nextDueMs { events += loads.look([look(1)], ms: due) }
        #expect(stood(events) == [15_000, 60_000, 180_000])
        #expect(loads.isWatching, "watched still, for how it ends")
    }

    @Test func leavingTheForegroundPutsTheMarkOff() {
        var loads = Loads()
        _ = loads.look([look(1)], ms: 0)
        loads.restartStillTime(ms: 10_000)
        #expect(loads.nextDueMs == 25_000)
    }

    /// A spread laid out and not yet loaded is watched from the look that first sees it; nothing laid out, nothing.
    @Test func aSpreadLaidOutAndNotLoadedIsWatched() {
        var loads = Loads()
        _ = loads.look([], ms: 0)
        #expect(!loads.isWatching)
        _ = loads.look([look(1, loaded: true)], ms: 1_000)
        #expect(!loads.isWatching)
        _ = loads.look([look(2)], ms: 2_000)
        #expect(loads.isWatching)
    }

    /// gatefold#832: whether a load is its web view's first document, as it was when first seen, so the wait before
    /// the server can be counted apart for a web view's first document (a page process to start) and a later one.
    @Test func aLoadKnowsWhetherItIsItsWebViewsFirstDocument() {
        var loads = Loads()
        let reused = Loads.State(loading: true, progress: 0.1, document: 7, documents: 1, requested: false, answered: nil)
        let fresh = Loads.State(loading: true, progress: 0.1, document: nil, documents: 0, requested: false, answered: nil)
        _ = loads.look([look(1, fresh), look(2, reused)], ms: 0)
        var later = fresh
        later.documents = 1
        later.requested = true
        let events = loads.look([look(1, later), look(2, reused)], ms: 500)
        #expect(events.map(\.what) == [.requestReached])
        #expect(loads.isFirstDocument(1) == true, "first seen with no document: its first, though it has one now")
        #expect(loads.isFirstDocument(2) == false)
        #expect(loads.isFirstDocument(3) == nil, "not watched")
    }

    /// gatefold#94: a request that reached the server and was never answered says how far the server got with it and
    /// whether WebKit stopped it, so the next such load on CI names its stage by itself.
    @Test func aLoadStillAtTheServerSaysHowFarTheServerGot() {
        var loads = Loads()
        var state = atServer
        state.serve = RequestServe(stage: .resourceReady, cacheHit: false, stopped: true)
        let events = watch(&loads, [look(1, state)], from: 0, through: 15_000)
        #expect(events == [.init(id: 1, what: .stoodStill(stillMs: 15_000, looks: 15), ms: 15_000, requested: true, answered: false,
                                 serve: RequestServe(stage: .resourceReady, cacheHit: false, stopped: true))])
    }

    /// A step of the server's serve is the load moving: its still time starts again.
    @Test func aServeStepIsTheLoadMoving() {
        var loads = Loads()
        var state = atServer
        state.serve = RequestServe(stage: .started, cacheHit: false, stopped: false)
        #expect(stood(watch(&loads, [look(1, state)], from: 0, through: 10_000)).isEmpty)
        state.serve?.stage = .readDone
        #expect(stood(watch(&loads, [look(1, state)], from: 11_000, through: 25_000)).isEmpty, "still from 11 s, not 0")
        #expect(stood(watch(&loads, [look(1, state)], from: 26_000, through: 26_000)) == [26_000])
    }
}

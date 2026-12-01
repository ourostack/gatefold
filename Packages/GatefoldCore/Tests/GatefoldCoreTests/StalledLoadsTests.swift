import Testing
@testable import GatefoldCore

/// gatefold#94: a chapter's load that stalls is never recovered, and its page stays blank. A spread still loading
/// whose load shows no change for 15 s is loaded again, and once more after 30 s more, never a third time; a load that
/// changes, however slowly, is left alone, and so is one the host stopped looking at. Each load that was reloaded is
/// reported once, when it loads or is taken down.
struct StalledLoadsTests {
    typealias Loads = StalledLoads<Int>
    let idle = Loads.State(loading: true, progress: 0.1, document: nil, documents: 0, requested: true, answered: false)

    func look(_ id: Int, loaded: Bool = false, _ state: Loads.State? = nil) -> Loads.Look {
        .init(id: id, loaded: loaded, state: state ?? idle)
    }

    /// The host's watch: a look each second from `from` through `through` at `looks`, loading again what it is told
    /// to. The reloads asked for, with when.
    @discardableResult
    func watch(_ loads: inout Loads, _ looks: [Loads.Look], from: Int, through: Int) -> [(id: Int, ms: Int)] {
        var asked: [(id: Int, ms: Int)] = []
        for ms in stride(from: from, through: through, by: 1_000) {
            for id in loads.look(looks, ms: ms).reload {
                asked.append((id, ms))
                loads.reloaded(id, ms: ms)
            }
        }
        return asked
    }

    @Test func aLoadStillFor15sIsReloaded() {
        var loads = Loads()
        #expect(watch(&loads, [look(1)], from: 0, through: 14_000).isEmpty)
        #expect(loads.isWatching)
        let asked = watch(&loads, [look(1)], from: 15_000, through: 15_000)
        #expect(asked.map(\.id) == [1])
        #expect(loads.reloads(of: 1) == 1)
    }

    @Test func aSecondReloadComes30sAfterTheFirstAndNoThird() {
        var loads = Loads()
        let asked = watch(&loads, [look(1)], from: 0, through: 200_000)
        #expect(asked.map(\.ms) == [15_000, 45_000], "never a third reload")
        #expect(loads.reloads(of: 1) == 2)
        #expect(!loads.isWatching, "a load that spent its reloads keeps no watch going")
    }

    @Test func aReloadTheHostDidNotMakeIsNotCounted() {
        var loads = Loads()
        for ms in stride(from: 0, through: 20_000, by: 1_000) { _ = loads.look([look(1)], ms: ms) }
        #expect(loads.reloads(of: 1) == 0)
        #expect(loads.look([look(1)], ms: 21_000).reload == [1], "asked again while not reloaded")
    }

    @Test func aLoadThatChangesIsLeftAlone() {
        var loads = Loads()
        var state = idle
        for ms in stride(from: 0, through: 120_000, by: 1_000) {
            if ms % 10_000 == 0 { state.progress += 0.05 }
            #expect(loads.look([look(1, state)], ms: ms).reload.isEmpty, "reloaded at \(ms) ms while it changed")
        }
        // Still from 120 s on: reloaded 15 s later.
        #expect(watch(&loads, [look(1, state)], from: 121_000, through: 135_000).map(\.ms) == [135_000])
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
            let asked = watch(&loads, [look(1, changed)], from: 10_000, through: 30_000)
            #expect(asked.map(\.ms) == [25_000], "\(changed) restarts the still time")
        }
    }

    /// A look a minute late (the app suspended, or its main thread held) counts as 2 s of still time, not a minute:
    /// the load may have been held with it.
    @Test func aLateLookCountsAtMostTwoSecondsStill() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 10_000)
        #expect(loads.look([look(1)], ms: 70_000).reload.isEmpty)
        #expect(watch(&loads, [look(1)], from: 71_000, through: 90_000).map(\.ms) == [73_000])
    }

    /// A main thread so starved that every look comes 5.5 s after the one before still sees a stall, later: a rule
    /// that started the still time again on every late look never did (0 reloads in 10 minutes).
    @Test func looksAlwaysLateStillSeeAStall() {
        var loads = Loads()
        var asked: [Int] = []
        for ms in stride(from: 0, through: 120_000, by: 5_500) {
            for id in loads.look([look(1)], ms: ms).reload {
                asked.append(ms)
                loads.reloaded(id, ms: ms)
            }
        }
        #expect(asked.first == 44_000, "15 s still at 2 s a look")
    }

    /// The app left the foreground: its loads are throttled, not stalled, so their still time starts again.
    @Test func leavingTheForegroundStartsTheStillTimeAgain() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 10_000)
        loads.restartStillTime(ms: 10_500)
        #expect(watch(&loads, [look(1)], from: 11_000, through: 30_000).map(\.ms) == [26_000])
    }

    /// Until its document's request reaches the server, a load is WebKit's (a page process still starting), which a
    /// reload doesn't help: no still time counts.
    @Test func aLoadWhoseRequestHasNotReachedTheServerIsNotStill() {
        var loads = Loads()
        var waiting = idle
        waiting.requested = false
        #expect(watch(&loads, [look(1, waiting)], from: 0, through: 60_000).isEmpty)
        #expect(watch(&loads, [look(1)], from: 61_000, through: 80_000).map(\.ms) == [76_000])
    }

    /// Each watched load says when its document's request reached the server and when its response finished, from
    /// when it was first seen.
    @Test func aRequestReachingTheServerAndFinishingIsReported() {
        var loads = Loads()
        var state = idle
        state.requested = false
        #expect(loads.look([look(1, state)], ms: 1_000).events.isEmpty)
        state.requested = true
        #expect(loads.look([look(1, state)], ms: 3_000).events == [.init(id: 1, what: .requestReached, ms: 2_000)])
        state.answered = true
        #expect(loads.look([look(1, state)], ms: 4_000).events == [.init(id: 1, what: .responseFinished, ms: 3_000)])
        #expect(loads.look([look(1, state)], ms: 5_000).events.isEmpty, "once each")
    }

    /// gatefold#94 review M1: the watch stopped once everything laid out had loaded (the cover), before Readium made
    /// the next spread (chapter 1); that one stalled, and nothing looked at it again. A spread made starts the watch.
    @Test func aSpreadMadeAfterTheWatchStoppedIsWatched() {
        var loads = Loads()
        var looking = true
        var asked: [Int] = []
        for ms in stride(from: 0, through: 40_000, by: 1_000) {
            if ms == 3_000 {
                loads.spreadMade()
                looking = loads.isWatching
            }
            guard looking else { continue }
            let laidOut = ms < 1_000 ? [look(0)] : ms < 3_000 ? [look(0, loaded: true)] : [look(0, loaded: true), look(1)]
            for id in loads.look(laidOut, ms: ms).reload {
                asked.append(ms)
                loads.reloaded(id, ms: ms)
            }
            looking = loads.isWatching
            if ms == 2_000 { #expect(!looking, "everything laid out loaded: the watch stops") }
        }
        #expect(asked == [18_000])
    }

    /// A spread made is looked for a little while, though the next look may not have it yet.
    @Test func aSpreadMadeIsWaitedForAFewLooks() {
        var loads = Loads()
        _ = loads.look([look(0, loaded: true)], ms: 0)
        #expect(!loads.isWatching)
        loads.spreadMade()
        _ = loads.look([look(0, loaded: true)], ms: 1_000)
        #expect(loads.isWatching)
        _ = loads.look([look(0, loaded: true)], ms: 2_000)
        #expect(!loads.isWatching, "no new spread came")
    }

    /// A page the placement watch showed where it stands is the reader's to see: never reloaded under him.
    @Test func aPageShownWhereItStandsIsNeverReloaded() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 15_000)
        #expect(loads.shownAsItStands(1, ms: 16_000) == .init(reloads: 1, outcome: .shown, ms: 16_000))
        #expect(watch(&loads, [look(1)], from: 17_000, through: 120_000).isEmpty)
        #expect(!loads.isWatching)
        #expect(loads.shownAsItStands(2, ms: 121_000) == nil, "never reloaded: nothing to report")
    }

    @Test func aLoadedSpreadIsNeitherWatchedNorReloaded() {
        var loads = Loads()
        #expect(loads.look([look(1, loaded: true)], ms: 0).reload.isEmpty)
        #expect(!loads.isWatching)
        #expect(watch(&loads, [look(1, loaded: true)], from: 1_000, through: 60_000).isEmpty)
    }

    @Test func aReloadedLoadIsReportedOnceWhenItLoads() {
        var loads = Loads()
        #expect(watch(&loads, [look(1), look(2)], from: 0, through: 15_000).map(\.id).sorted() == [1, 2])
        let step = loads.look([look(1, loaded: true), look(2)], ms: 16_000)
        #expect(step.ended == [.init(reloads: 1, outcome: .loaded, ms: 16_000)])
        #expect(loads.look([look(1, loaded: true), look(2)], ms: 17_000).ended.isEmpty, "reported once")
        #expect(loads.isWatching, "2 still loads")
    }

    @Test func aReloadedLoadTakenDownIsReportedGone() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 1_000, through: 19_000)
        let step = loads.look([], ms: 20_000)
        #expect(step.ended == [.init(reloads: 1, outcome: .gone, ms: 19_000)])
        #expect(!loads.isWatching)
    }

    @Test func aLoadNeverReloadedIsNotReported() {
        var loads = Loads()
        watch(&loads, [look(1), look(2)], from: 0, through: 2_000)
        #expect(loads.look([look(1, loaded: true)], ms: 3_000).ended.isEmpty)
        #expect(!loads.isWatching)
    }

    @Test func theEndReportsEveryReloadedLoadStillWatched() {
        var loads = Loads()
        watch(&loads, [look(1), look(2)], from: 0, through: 46_000)
        let ended = loads.end(ms: 50_000)
        #expect(ended == [.init(reloads: 2, outcome: .gone, ms: 50_000), .init(reloads: 2, outcome: .gone, ms: 50_000)])
        #expect(!loads.isWatching)
    }

    @Test func eachSpreadsLoadIsItsOwn() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 46_000)
        // Spread 1 taken down, spread 2 laid out in its web view: a load of its own, reloaded in its turn.
        let step = loads.look([look(2)], ms: 47_000)
        #expect(step.ended == [.init(reloads: 2, outcome: .gone, ms: 47_000)])
        #expect(watch(&loads, [look(2)], from: 48_000, through: 62_000).map(\.ms) == [62_000])
    }
}

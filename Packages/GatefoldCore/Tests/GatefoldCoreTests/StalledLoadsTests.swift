import Testing
@testable import GatefoldCore

/// gatefold#94: a chapter's load that stalls is never recovered, and its page stays blank. A spread still loading
/// whose load shows no change for 15 s is loaded again, and once more after 30 s more, never a third time; a load that
/// changes, however slowly, is left alone, and so is one the host stopped looking at. Each load that was reloaded is
/// reported once, when it loads or is taken down.
struct StalledLoadsTests {
    typealias Loads = StalledLoads<Int>
    let idle = Loads.State(loading: true, progress: 0.1, document: nil, documents: 0)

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
        #expect(loads.isWatching, "still watched, to report how it ends")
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
            Loads.State(loading: false, progress: 0.1, document: nil, documents: 0),
            Loads.State(loading: true, progress: 0.5, document: nil, documents: 0),
            Loads.State(loading: true, progress: 0.1, document: 7, documents: 0),
            Loads.State(loading: true, progress: 0.1, document: nil, documents: 1),
        ] {
            var loads = Loads()
            watch(&loads, [look(1)], from: 0, through: 9_000)
            let asked = watch(&loads, [look(1, changed)], from: 10_000, through: 30_000)
            #expect(asked.map(\.ms) == [25_000], "\(changed) restarts the still time")
        }
    }

    @Test func aGapInLookingStartsTheStillTimeAgain() {
        var loads = Loads()
        watch(&loads, [look(1)], from: 0, through: 10_000)
        // The app was suspended for a minute: its load was paused with it, not stalled.
        #expect(loads.look([look(1)], ms: 70_000).reload.isEmpty)
        #expect(watch(&loads, [look(1)], from: 71_000, through: 90_000).map(\.ms) == [85_000])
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

import Testing
@testable import GatefoldCore

/// gatefold#94: a chapter's load that stalls is never recovered, and its page stays blank. A spread still loading
/// whose load shows no change for 15 s is loaded again, and once more after 30 s more, never a third time; a load that
/// changes, however slowly, is left alone. Each load that was reloaded is reported once, when it loads or is taken
/// down.
struct StalledLoadsTests {
    typealias Loads = StalledLoads<Int>
    let idle = Loads.State(loading: true, progress: 0.1, document: nil, documents: 0)

    func look(_ id: Int, loaded: Bool = false, _ state: Loads.State? = nil) -> Loads.Look {
        .init(id: id, loaded: loaded, state: state ?? idle)
    }

    @Test func aLoadStillFor15sIsReloaded() {
        var loads = Loads()
        #expect(loads.look([look(1)], ms: 0).reload.isEmpty)
        #expect(loads.isWatching)
        #expect(loads.look([look(1)], ms: 14_999).reload.isEmpty)
        #expect(loads.look([look(1)], ms: 15_000).reload == [1])
    }

    @Test func aSecondReloadComes30sAfterTheFirstAndNoThird() {
        var loads = Loads()
        _ = loads.look([look(1)], ms: 0)
        #expect(loads.look([look(1)], ms: 15_000).reload == [1])
        #expect(loads.look([look(1)], ms: 44_999).reload.isEmpty)
        #expect(loads.reloads(of: 1) == 1)
        #expect(loads.look([look(1)], ms: 45_000).reload == [1])
        #expect(loads.reloads(of: 1) == 2)
        #expect(loads.look([look(1)], ms: 200_000).reload.isEmpty, "never a third reload")
        #expect(loads.isWatching, "still watched, to report how it ends")
    }

    @Test func aLoadThatChangesIsLeftAlone() {
        var loads = Loads()
        _ = loads.look([look(1)], ms: 0)
        var state = idle
        for ms in stride(from: 10_000, through: 120_000, by: 10_000) {
            state.progress += 0.05
            #expect(loads.look([look(1, state)], ms: ms).reload.isEmpty, "reloaded at \(ms) ms while it changed")
        }
        // Still from 120 s on: reloaded 15 s later.
        #expect(loads.look([look(1, state)], ms: 134_999).reload.isEmpty)
        #expect(loads.look([look(1, state)], ms: 135_000).reload == [1])
    }

    @Test func eachPartOfTheLoadCountsAsAChange() {
        for changed in [
            Loads.State(loading: false, progress: 0.1, document: nil, documents: 0),
            Loads.State(loading: true, progress: 0.5, document: nil, documents: 0),
            Loads.State(loading: true, progress: 0.1, document: 7, documents: 0),
            Loads.State(loading: true, progress: 0.1, document: nil, documents: 1),
        ] {
            var loads = Loads()
            _ = loads.look([look(1)], ms: 0)
            _ = loads.look([look(1, changed)], ms: 10_000)
            #expect(loads.look([look(1, changed)], ms: 24_999).reload.isEmpty, "\(changed) restarts the still time")
            #expect(loads.look([look(1, changed)], ms: 25_000).reload == [1])
        }
    }

    @Test func aLoadedSpreadIsNeitherWatchedNorReloaded() {
        var loads = Loads()
        #expect(loads.look([look(1, loaded: true)], ms: 0).reload.isEmpty)
        #expect(!loads.isWatching)
        #expect(loads.look([look(1, loaded: true)], ms: 60_000).reload.isEmpty)
    }

    @Test func aReloadedLoadIsReportedOnceWhenItLoads() {
        var loads = Loads()
        _ = loads.look([look(1), look(2)], ms: 0)
        #expect(Set(loads.look([look(1), look(2)], ms: 15_000).reload) == [1, 2])
        let step = loads.look([look(1, loaded: true), look(2)], ms: 18_000)
        #expect(step.ended == [.init(reloads: 1, outcome: .loaded, ms: 18_000)])
        #expect(loads.look([look(1, loaded: true), look(2)], ms: 19_000).ended.isEmpty, "reported once")
        #expect(loads.isWatching, "2 still loads")
    }

    @Test func aReloadedLoadTakenDownIsReportedGone() {
        var loads = Loads()
        _ = loads.look([look(1)], ms: 1_000)
        _ = loads.look([look(1)], ms: 16_000)
        let step = loads.look([], ms: 20_000)
        #expect(step.ended == [.init(reloads: 1, outcome: .gone, ms: 19_000)])
        #expect(!loads.isWatching)
    }

    @Test func aLoadNeverReloadedIsNotReported() {
        var loads = Loads()
        _ = loads.look([look(1), look(2)], ms: 0)
        #expect(loads.look([look(1, loaded: true)], ms: 3_000).ended.isEmpty)
        #expect(!loads.isWatching)
    }

    @Test func theEndReportsEveryReloadedLoadStillWatched() {
        var loads = Loads()
        _ = loads.look([look(1), look(2)], ms: 0)
        _ = loads.look([look(1), look(2, idle)], ms: 15_000)
        _ = loads.look([look(1), look(2)], ms: 45_000)
        let ended = loads.end(ms: 50_000)
        #expect(ended.sorted { $0.reloads < $1.reloads } == [.init(reloads: 2, outcome: .gone, ms: 50_000), .init(reloads: 2, outcome: .gone, ms: 50_000)])
        #expect(!loads.isWatching)
    }

    @Test func aWebViewLoadingAgainAfterItLoadedStartsAfresh() {
        var loads = Loads()
        _ = loads.look([look(1)], ms: 0)
        _ = loads.look([look(1)], ms: 15_000)
        _ = loads.look([look(1)], ms: 45_000)
        _ = loads.look([look(1, loaded: true)], ms: 50_000)
        // A reused web view, its next spread's load.
        _ = loads.look([look(1)], ms: 60_000)
        #expect(loads.look([look(1)], ms: 75_000).reload == [1], "a new load gets its own reloads")
    }
}

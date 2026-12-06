import Testing
@testable import GatefoldCore

/// Counts-only telemetry for how long a chapter's page took from its load's start until it was shown (gatefold#94).
/// On CI a crossing into the next chapter waited 0.4 to 1.8 s before WebKit first asked about its load, in a web view
/// handed on from the spread before; only devices can say how long he waits there.
struct ShownWaitsTests {
    @Test func aLoadShownCountsItsWaitByKindAndBucket() {
        var waits = ShownWaits()
        waits.began(1, ms: 1_000)
        waits.began(2, ms: 2_000)
        #expect(waits.shown(1, kind: .first, ms: 5_200) == nil)
        #expect(waits.shown(2, kind: .later, ms: 3_300) == nil)
        let counts = waits.take()
        #expect(counts.count(.first, .to8000) == 1)
        #expect(counts.count(.later, .to2000) == 1)
        #expect(counts.count(.later, .under250) == 0)
        #expect(counts.loads == 2)
        #expect(waits.take().isEmpty, "taken, it starts again")
    }

    /// Readium tells a spread shown again (its page fades in again after a reload): its wait counts once.
    @Test func aLoadShownTwiceCountsOnce() {
        var waits = ShownWaits()
        waits.began(1, ms: 0)
        waits.shown(1, kind: .later, ms: 600)
        waits.shown(1, kind: .later, ms: 9_000)
        #expect(waits.take().loads == 1)
    }

    /// A load taken down or failed before it showed counts no wait, and a shown load never seen to begin counts none.
    @Test func aLoadEndedBeforeItShowedCountsNothing() {
        var waits = ShownWaits()
        waits.began(1, ms: 0)
        waits.ended(1)
        waits.shown(1, kind: .later, ms: 700)
        waits.shown(2, kind: .later, ms: 700)
        #expect(waits.take().isEmpty)
    }

    /// A long read sends one summary every `batch` loads, not one a load.
    @Test func aFullBatchIsHandedBack() {
        var waits = ShownWaits()
        for id in 1..<ShownWaits.batch {
            waits.began(id, ms: 0)
            #expect(waits.shown(id, kind: .later, ms: 300) == nil)
        }
        waits.began(ShownWaits.batch, ms: 0)
        #expect(waits.shown(ShownWaits.batch, kind: .later, ms: 300)?.count(.later, .to500) == ShownWaits.batch)
        #expect(waits.take().isEmpty)
    }

    /// A load still on its way when the summary is taken keeps its start, so it counts once it shows.
    @Test func aLoadOnItsWayWhenTakenStillCountsOnceShown() {
        var waits = ShownWaits()
        waits.began(1, ms: 0)
        #expect(waits.take().isEmpty)
        waits.shown(1, kind: .later, ms: 450)
        #expect(waits.take().count(.later, .to500) == 1)
    }
}

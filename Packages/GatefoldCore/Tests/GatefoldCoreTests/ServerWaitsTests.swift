import Testing
@testable import GatefoldCore

/// Counts-only telemetry for how long a chapter's document request took to reach the reader's server after its load
/// began, split by whether it was its web view's first document (gatefold#832). On CI a web view's first one waited
/// 3.5 to 7.9 s there, a later one 0.1 to 1.9 s (gatefold probe run 46811706867); only devices can say what he waits.
struct ServerWaitsTests {
    @Test func theBuckets() {
        #expect(ServerWaits.bucket(ms: 0) == .under250)
        #expect(ServerWaits.bucket(ms: 249) == .under250)
        #expect(ServerWaits.bucket(ms: 250) == .to500)
        #expect(ServerWaits.bucket(ms: 500) == .to1000)
        #expect(ServerWaits.bucket(ms: 1_000) == .to2000)
        #expect(ServerWaits.bucket(ms: 2_000) == .to4000)
        #expect(ServerWaits.bucket(ms: 4_000) == .to8000)
        #expect(ServerWaits.bucket(ms: 7_999) == .to8000)
        #expect(ServerWaits.bucket(ms: 8_000) == .over8000)
    }

    @Test func eachWaitCountsByKindAndBucket() {
        var waits = ServerWaits()
        #expect(waits.add(.first, ms: 5_800) == nil)
        #expect(waits.add(.first, ms: 6_000) == nil)
        #expect(waits.add(.later, ms: 128) == nil)
        let counts = waits.take()
        #expect(counts.count(.first, .to8000) == 2)
        #expect(counts.count(.later, .under250) == 1)
        #expect(counts.count(.later, .to8000) == 0)
        #expect(counts.loads == 3)
        #expect(waits.take().loads == 0, "taken, it starts again")
    }

    /// A long read sends one summary every `batch` loads, not one a load.
    @Test func aFullBatchIsHandedBack() {
        var waits = ServerWaits()
        for _ in 1..<ServerWaits.batch { #expect(waits.add(.later, ms: 100) == nil) }
        let full = waits.add(.later, ms: 100)
        #expect(full?.loads == ServerWaits.batch)
        #expect(waits.take().loads == 0)
    }

    /// gatefold#94: a chapter's request that reached the server and stood still unanswered is counted by the server's
    /// last step and whether WebKit stopped it, so phones say where theirs stand. It is not another load: its wait was
    /// counted as it reached the server.
    @Test func anUnansweredRequestCountsByItsStageAndStop() {
        var waits = ServerWaits()
        waits.add(.first, ms: 5_800)
        waits.unanswered(RequestServe(stage: .started, cacheHit: false, stopped: false))
        waits.unanswered(RequestServe(stage: .readDone, cacheHit: true, stopped: true))
        waits.unanswered(RequestServe(stage: .started, cacheHit: nil, stopped: true))
        let counts = waits.take()
        #expect(counts.unanswered(.started) == 2)
        #expect(counts.unanswered(.readDone) == 1)
        #expect(counts.unanswered(.resourceReady) == 0)
        #expect(counts.unansweredStopped == 2)
        #expect(counts.loads == 1, "not another load")
        #expect(!counts.isEmpty)
        #expect(waits.take().isEmpty, "taken, it starts again")
    }

    /// Unanswered requests counted after a batch went out are sent with the next, even with no load of their own.
    @Test func unansweredRequestsAloneAreStillSent() {
        var waits = ServerWaits()
        #expect(waits.take().isEmpty)
        waits.unanswered(RequestServe(stage: .lengthRead, cacheHit: false, stopped: false))
        let counts = waits.take()
        #expect(counts.loads == 0)
        #expect(!counts.isEmpty)
    }

    /// gatefold#94: a chapter load whose document request still hadn't reached the server when it had stood still its
    /// first mark (15 s, `ChapterLoads.stillMarksMs`) is counted by kind, so phones say whether theirs stall before the
    /// server, where nothing else counts them. It is not another load: a request that reaches the server later is
    /// counted then.
    @Test func aRequestThatNeverReachedTheServerCountsByKind() {
        var waits = ServerWaits()
        waits.add(.later, ms: 300)
        waits.unreached(.first)
        waits.unreached(.first)
        waits.unreached(.later)
        let counts = waits.take()
        #expect(counts.unreached(.first) == 2)
        #expect(counts.unreached(.later) == 1)
        #expect(counts.loads == 1, "not another load")
        #expect(waits.take().unreached(.first) == 0, "taken, it starts again")
    }

    /// Unreached requests alone are still sent: they are the stall this counts.
    @Test func unreachedRequestsAloneAreStillSent() {
        var waits = ServerWaits()
        waits.unreached(.later)
        let counts = waits.take()
        #expect(counts.loads == 0)
        #expect(!counts.isEmpty)
    }

    /// gatefold#94: the chapter kept beside the page after an open has no running page process to reuse, and on CI's
    /// simulators it waited 4.4 to 7.1 s on a new one (run 47864659471). Whether a phone waits as long decides whether a
    /// process started before the open is worth its memory, so its wait is counted in buckets of its own, besides its
    /// count as a web view's first document. Not another load.
    @Test func theOpensFirstNeighbourCountsInBucketsOfItsOwn() {
        var waits = ServerWaits()
        waits.add(.first, ms: 5_800)
        waits.openNeighbour(ms: 5_800)
        waits.add(.later, ms: 90)
        let counts = waits.take()
        #expect(counts.openNeighbour(.to8000) == 1)
        #expect(counts.openNeighbour(.under250) == 0)
        #expect(counts.count(.first, .to8000) == 1, "still a web view's first document")
        #expect(counts.loads == 2, "not another load")
        #expect(waits.take().openNeighbour(.to8000) == 0, "taken, it starts again")
    }
}

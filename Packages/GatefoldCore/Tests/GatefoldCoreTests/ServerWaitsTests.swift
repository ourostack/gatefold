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
}

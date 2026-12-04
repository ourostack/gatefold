import Testing
@testable import GatefoldCore

/// Counts-only telemetry for a reader's own jumps that Readium refused: per path, how each ended. Before they were
/// counted, a refused jump did nothing at all and nothing said so.
struct RefusedJumpCountsTests {
    @Test func eachRefusalCountsByPathAndEnd() {
        var jumps = RefusedJumpCounts()
        #expect(jumps.add(.scrubber, .resent) == nil)
        #expect(jumps.add(.scrubber, .resent) == nil)
        #expect(jumps.add(.search, .gaveUp) == nil)
        #expect(jumps.add(.contents, .dropped) == nil)
        let counts = jumps.take()
        #expect(counts.count(.scrubber, .resent) == 2)
        #expect(counts.count(.search, .gaveUp) == 1)
        #expect(counts.count(.contents, .dropped) == 1)
        #expect(counts.count(.bookmark, .resent) == 0)
        #expect(counts.refusals == 4)
        #expect(jumps.take().isEmpty, "taken, it starts again")
    }

    /// A long read sends one summary every `batch` refusals, not one a refusal.
    @Test func aFullBatchIsHandedBack() {
        var jumps = RefusedJumpCounts()
        for _ in 1..<RefusedJumpCounts.batch { #expect(jumps.add(.highlight, .replaced) == nil) }
        let full = jumps.add(.highlight, .replaced)
        #expect(full?.refusals == RefusedJumpCounts.batch)
        #expect(jumps.take().isEmpty)
    }

    /// The names PostHog sees: a path and an end, nothing about the book or him.
    @Test func theNamesAreStable() {
        #expect(RefusedJumpCounts.Path.allCases.map(\.rawValue)
                == ["scrubber", "contents", "search", "highlight", "bookmark", "link", "catch_up"])
        #expect(RefusedJumpCounts.End.allCases.map(\.rawValue) == ["resent", "gave_up", "dropped", "replaced", "refused"])
    }
}

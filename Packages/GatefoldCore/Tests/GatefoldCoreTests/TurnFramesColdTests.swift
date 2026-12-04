import Testing
@testable import GatefoldCore

/// The first curl after an install or an update, its Metal pipelines not yet built (the shader cache cold), counted
/// apart: CI's simulators can't say what it costs on a device (the curl prime, drawn ahead of it, never helped there:
/// probe run 47292526514), so the devices count it.
struct TurnFramesColdTests {
    @Test func theFirstCurlOnAColdCacheIsItsOwnKind() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 420, cold: true)
        frames.add(.tap, longestMs: 30)
        let counts = frames.take()
        #expect(counts.count(.cold, .over400) == 1)
        #expect(counts.count(.first, .over400) == 0, "the cold turn isn't counted again as the open's first")
        #expect(counts.count(.tap, .under50) == 1)
        #expect(counts.turns == 2)
    }

    /// A warm cache's first turn after the open is the open's first, as before.
    @Test func aWarmFirstTurnIsTheOpensFirst() {
        var frames = TurnFrames()
        frames.add(.swipe, longestMs: 120, cold: false)
        #expect(frames.take().count(.first, .to200) == 1)
    }

    /// A cold turn later in the book (the first turns were not the curl) is still counted as cold, once.
    @Test func aColdTurnAfterTheFirstIsCold() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 20)
        frames.add(.tap, longestMs: 250, cold: true)
        let counts = frames.take()
        #expect(counts.count(.first, .under50) == 1)
        #expect(counts.count(.cold, .to400) == 1)
        #expect(counts.count(.tap, .to400) == 0)
    }
}

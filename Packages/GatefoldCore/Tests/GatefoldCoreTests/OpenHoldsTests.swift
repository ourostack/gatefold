import Testing
@testable import GatefoldCore

/// Counts-only telemetry for an open (gatefold#832): in the 30 s after he asks for a book, each gap of 100 ms or more
/// between the frames the app drew, counted by bucket, and the longest. A quiet simulator held main 2.1 to 2.2 s before
/// the first page in every open in a fresh process, and up to 1.1 s more in some once the page count began; only
/// devices can say whether he feels either.
struct OpenHoldsTests {
    @Test func theBucketsStartAtATenthOfASecond() {
        #expect(OpenHolds.bucket(ms: 99) == nil)
        #expect(OpenHolds.bucket(ms: 100) == .to250)
        #expect(OpenHolds.bucket(ms: 249) == .to250)
        #expect(OpenHolds.bucket(ms: 250) == .to500)
        #expect(OpenHolds.bucket(ms: 500) == .to1000)
        #expect(OpenHolds.bucket(ms: 1_000) == .to2000)
        #expect(OpenHolds.bucket(ms: 1_999) == .to2000)
        #expect(OpenHolds.bucket(ms: 2_000) == .over2000)
    }

    /// Each gap of 100 ms or more counts in its bucket; shorter ones don't count. The longest is kept too.
    @Test func eachHoldCountsInItsBucket() {
        var holds = OpenHolds(asked: 100.0)
        holds.frame(at: 100.016)
        holds.frame(at: 102.216)  // 2.2 s: the first page's wait
        holds.frame(at: 102.232)
        holds.frame(at: 102.758)  // 526 ms
        holds.frame(at: 102.858)  // 100 ms
        holds.frame(at: 102.95)   // 92 ms: not a hold
        #expect(holds.longestMs == 2_200)
        #expect(!holds.isOver)
        #expect(holds.report == nil, "not sent before the 30 s are over")
        for twentieth in 1...543 { holds.frame(at: 102.95 + Double(twentieth) / 20) }  // 50 ms apart, to 130.1 s
        #expect(holds.isOver)
        let report = try? #require(holds.report)
        #expect(report?.count(.over2000) == 1)
        #expect(report?.count(.to1000) == 1)
        #expect(report?.count(.to250) == 1)
        #expect(report?.count(.to500) == 0)
        #expect(report?.count(.to2000) == 0)
        #expect(report?.holds == 3)
    }

    /// The window opens when he asks, so the wait before the first frame of the open counts too.
    @Test func theWaitBeforeTheFirstFrameCounts() {
        var holds = OpenHolds(asked: 0)
        holds.frame(at: 0.3)
        #expect(holds.longestMs == 300)
    }

    /// A hold that begins inside the 30 s counts whole, though it ends after them; the first frame after them ends the
    /// watch, and later gaps don't count.
    @Test func aHoldAcrossTheEndCountsWholeAndEndsTheWatch() {
        var holds = OpenHolds(asked: 0)
        holds.frame(at: 29.5)
        holds.frame(at: 31.0)
        #expect(holds.isOver)
        #expect(holds.longestMs == 29_500)
        holds.frame(at: 40.0)
        #expect(holds.report?.holds == 2, "the gap after the window doesn't count")
    }

    /// Off the screen, the app draws no frames: the gap would be the time away, not a hold. It isn't sent.
    @Test func anOpenThatLeavesTheScreenInsideTheWindowIsNotSent() {
        var holds = OpenHolds(asked: 0)
        holds.frame(at: 1.0)
        holds.left()
        #expect(holds.isOver)
        holds.frame(at: 60.0)
        #expect(holds.report == nil)
    }

    @Test func noFramesIsNoHold() {
        let holds = OpenHolds(asked: 0)
        #expect(holds.longestMs == 0)
    }
}

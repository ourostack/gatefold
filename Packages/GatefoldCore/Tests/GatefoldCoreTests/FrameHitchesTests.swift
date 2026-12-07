import Testing
@testable import GatefoldCore

/// Frame times made up for the test, at 60 Hz, as the app's frame log writes them (`FrameLog`).
struct FrameHitchesTests {
    let refresh = 1.0 / 60

    func steady(from start: Double = 100, count: Int) -> [Double] {
        (0..<count).map { start + Double($0) * refresh }
    }

    @Test func steadyFramesHaveNoHitches() {
        let h = FrameHitches.analyze(times: steady(count: 61))
        #expect(h.frames == 61)
        #expect(h.hitches == 0)
        #expect(h.hitchMs == 0)
        #expect(h.ratio == 0)
        #expect(abs(h.longestMs - 16.667) < 0.01)
        #expect(abs(h.refreshMs - 16.667) < 0.01)
        #expect(abs(h.seconds - 1) < 0.001)
    }

    /// One frame 100 ms after the last, in a second of frames: one hitch, its lateness past a refresh is hitch time.
    @Test func aLongFrameIsAHitchOfItsLatenessPastARefresh() {
        let before = steady(count: 30)
        let after = steady(from: before.last! + 0.1, count: 30)
        let h = FrameHitches.analyze(times: before + after)
        #expect(h.hitches == 1)
        #expect(abs(h.hitchMs - (100 - 16.667)) < 0.01)
        #expect(abs(h.longestMs - 100) < 0.01)
        #expect(abs(h.longestAt - (before.last! + 0.1 - before.first!)) < 0.001)
        #expect(abs(h.ratio - h.hitchMs / h.seconds) < 0.01)
    }

    /// Apple's bar: a frame counts as late only past a quarter of a refresh.
    @Test func aFrameLessThanAQuarterRefreshLateIsNoHitch() {
        let before = steady(count: 30)
        let after = steady(from: before.last! + refresh * 1.2, count: 30)
        #expect(FrameHitches.analyze(times: before + after).hitches == 0)
    }

    /// The refresh is the frames' own pace (their median gap), so a 120 Hz log is not every frame on time at 60.
    @Test func theRefreshIsTheFramesOwnPace() {
        let fast = (0..<121).map { 5 + Double($0) / 120 }
        let h = FrameHitches.analyze(times: fast)
        #expect(abs(h.refreshMs - 8.333) < 0.01)
        #expect(h.hitches == 0)
    }

    @Test func fewerThanTwoFramesIsNotMeasured() {
        #expect(FrameHitches.analyze(times: []).measured == false)
        #expect(FrameHitches.analyze(times: [3]).measured == false)
        #expect(FrameHitches.analyze(times: steady(count: 2)).measured)
    }

    @Test func readsTheFrameLogsText() {
        let text = "refresh 0.016666666666666666\n100.0\n100.016666666666666\n100.1\n"
        let log = FrameHitches.parse(text)
        #expect(log.refresh == 0.016666666666666666)
        #expect(log.times == [100.0, 100.016666666666666, 100.1])
        #expect(FrameHitches.parse("").times.isEmpty)
    }

    /// A move done several times: hitch time over the time filmed, and the longest frame of all.
    @Test func combinedTakesTheTimeWeightedRatioAndTheLongestFrame() {
        let calm = FrameHitches.analyze(times: steady(count: 61))
        let before = steady(count: 30)
        let rough = FrameHitches.analyze(times: before + steady(from: before.last! + 0.2, count: 31))
        let both = FrameHitches.combined([calm, rough])
        #expect(both.frames == calm.frames + rough.frames)
        #expect(abs(both.hitchMs - rough.hitchMs) < 0.001)
        #expect(abs(both.ratio - rough.hitchMs / (calm.seconds + rough.seconds)) < 0.01)
        #expect(both.longestMs == rough.longestMs)
        #expect(both.hitches == 1)
    }

    /// A long move (a fold waits on the hinge for seconds) judged on its roughest stretch: the hitch time in the
    /// busiest window, per second, so a short move and a long one compare.
    @Test func thePeakIsTheBusiestWindowsHitchTimePerSecond() {
        let calm = steady(count: 300)
        let after = steady(from: calm.last! + 0.1, count: 2)
        let rough = steady(from: after.last! + 0.1, count: 300)
        let times = calm + after + rough
        let whole = FrameHitches.analyze(times: times)
        let peak = FrameHitches.peakRatio(times: times, window: 1)
        #expect(abs(peak - 2 * (100 - 16.667)) < 0.05)
        #expect(peak > whole.ratio * 4)
        #expect(FrameHitches.peakRatio(times: steady(count: 100), window: 1) == 0)
        #expect(FrameHitches.peakRatio(times: [], window: 1) == 0)
    }
}

/// A turn's frames are the ones from its start until it landed (`turn <began> <ended>` in the app's frame log), not
/// the whole log: the log runs 2.5 s past the tap, and the test's own work after the landing (its landing check takes
/// pictures of the page on main) fell in it. In main run 47729087291 (job 146343010932) the folded Duo's first turns'
/// longest frames read 302, 224 and 182 ms over the log, while the app's own count of the turns' frames read 120, 185
/// and 116 ms: the 224 ms that failed FirstTurn by 3 ms was no frame of the turn.
struct TurnFramesWindowTests {
    let refresh = 1.0 / 60

    /// 60 Hz frames from `start` to `end`, with one frame `gapMs` late ending at `gapEnd`, if given.
    func log(from start: Double = 100, to end: Double = 103, gapMs: Double? = nil, gapEnd: Double = 0,
             turns: [(Double, Double)] = [(100.5, 101.2)]) -> String {
        var times = stride(from: start, through: end, by: refresh).map { $0 }
        if let gap = gapMs {
            let begin = gapEnd - gap / 1000
            times = (times.filter { $0 < begin || $0 > gapEnd } + [begin, gapEnd]).sorted()
        }
        return (["refresh \(refresh)"] + times.map { String($0) } + turns.map { "turn \($0.0) \($0.1)" })
            .joined(separator: "\n") + "\n"
    }

    func longest(_ text: String) -> Double? {
        FrameHitches.turnFrames(text).map { FrameHitches.analyze(times: $0).longestMs }
    }

    @Test func aLongFrameAfterTheTurnLandedIsNotTheTurns() throws {
        let ms = try #require(longest(log(gapMs: 224, gapEnd: 102.0)))
        #expect(ms < 20, "the turn's longest frame is a refresh, not the 224 ms frame after it landed: \(ms) ms")
    }

    @Test func aLongFrameBeforeTheTurnBeganIsNotTheTurns() throws {
        let ms = try #require(longest(log(gapMs: 300, gapEnd: 100.3)))
        #expect(ms < 20, "the turn's longest frame is a refresh, not the 300 ms frame before it: \(ms) ms")
    }

    @Test func aLongFrameInTheTurnIsTheTurns() throws {
        let ms = try #require(longest(log(gapMs: 302, gapEnd: 101.0)))
        #expect(abs(ms - 302) < 1, "the turn's own 302 ms frame: \(ms) ms")
    }

    /// A frame that began before the turn landed and ended after is the turn's: it held the turn's last frame.
    @Test func aLongFrameAcrossTheLandingIsTheTurns() throws {
        let ms = try #require(longest(log(gapMs: 250, gapEnd: 101.35)))
        #expect(abs(ms - 250) < 1, "the frame the landing waited on: \(ms) ms")
    }

    /// A frame that began before the turn and ended in it is the turn's too: the tap waited on it.
    @Test func aLongFrameAcrossTheTurnsStartIsTheTurns() throws {
        let ms = try #require(longest(log(gapMs: 250, gapEnd: 100.6)))
        #expect(abs(ms - 250) < 1, "the frame the turn's start waited on: \(ms) ms")
    }

    /// No turn in the log, no turn's frames: the test fails saying so rather than judging the whole log.
    @Test func aLogWithNoTurnHasNoTurnFrames() {
        #expect(FrameHitches.turnFrames(log(turns: [])) == nil)
    }
}

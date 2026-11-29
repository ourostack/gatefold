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

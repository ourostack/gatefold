import Testing
@testable import GatefoldCore

/// Counts-only telemetry for the launch: the longest gap between the frames the app drew in the 5 s after the first
/// (each a turn of the main thread's display link), bucketed, and whether the launch was cold or warm. CI's simulators
/// held 1.7 to 3.4 s after the first frame even on quiet runners (gatefold probe run 46546704347), so only devices can
/// say whether he feels any of it.
struct LaunchHoldTests {
    @Test func theBucketsAreTheOnesAsked() {
        #expect(LaunchHold.bucket(ms: 0) == "<100ms")
        #expect(LaunchHold.bucket(ms: 99) == "<100ms")
        #expect(LaunchHold.bucket(ms: 100) == "<250ms")
        #expect(LaunchHold.bucket(ms: 250) == "<500ms")
        #expect(LaunchHold.bucket(ms: 500) == "<1s")
        #expect(LaunchHold.bucket(ms: 1_000) == "<2s")
        #expect(LaunchHold.bucket(ms: 1_999) == "<2s")
        #expect(LaunchHold.bucket(ms: 2_000) == ">=2s")
    }

    /// The hold is the longest gap between frames that began in the 5 s after the first frame.
    @Test func theLongestGapBetweenFramesIsTheHold() {
        var hold = LaunchHold(firstFrame: 10.0)
        hold.frame(at: 10.25)
        hold.frame(at: 10.5)
        hold.frame(at: 10.9)
        hold.frame(at: 10.92)
        #expect(hold.longestMs == 400)
        #expect(!hold.isOver)
        #expect(hold.report == nil, "not sent before the 5 s are over")
    }

    /// A hold that begins inside the 5 s counts whole, though it ends after them; the first frame after them ends the
    /// watch.
    @Test func aHoldAcrossTheEndCountsWholeAndEndsTheWatch() {
        var hold = LaunchHold(firstFrame: 0)
        for tenth in 5...49 { hold.frame(at: Double(tenth) / 10) }
        hold.frame(at: 6.4)
        #expect(hold.longestMs == 1_500)
        #expect(hold.isOver)
        #expect(hold.report == 1_500)
        hold.frame(at: 9.0)
        #expect(hold.longestMs == 1_500, "a gap after the window doesn't count")
    }

    /// Off the screen, the app draws no frames: the gap would be the time away, not a hold. It isn't sent.
    @Test func aLaunchThatLeavesTheScreenInsideTheWindowIsNotSent() {
        var hold = LaunchHold(firstFrame: 0)
        hold.frame(at: 1.0)
        hold.left()
        #expect(hold.isOver)
        hold.frame(at: 60.0)
        #expect(hold.report == nil)
    }

    @Test func noFramesIsNoHold() {
        let hold = LaunchHold(firstFrame: 0)
        #expect(hold.longestMs == 0)
    }

    /// Cold: the first launch of this build (installed or updated), or the first after the app hasn't run for an hour,
    /// when its code is unlikely to still be in memory. The device's boot time would say more, but Apple lets nothing
    /// derived from it leave the device (required reason 35F9.1).
    @Test func theFirstLaunchOfABuildOrAfterAnHourAwayIsCold() {
        let now = 100_000.0
        #expect(LaunchHold.kind(build: "120", now: now, last: nil) == .cold)
        #expect(LaunchHold.kind(build: "120", now: now, last: .init(ranAt: now - 60, build: "119")) == .cold)
        #expect(LaunchHold.kind(build: "120", now: now, last: .init(ranAt: now - 3_601, build: "120")) == .cold)
        #expect(LaunchHold.kind(build: "120", now: now, last: .init(ranAt: now - 3_600, build: "120")) == .warm)
        #expect(LaunchHold.kind(build: "120", now: now, last: .init(ranAt: now - 5, build: "120")) == .warm)
    }

    /// A clock set back makes the last run look later than now: not known to be recent, so cold.
    @Test func aLastRunInTheFutureIsCold() {
        #expect(LaunchHold.kind(build: "120", now: 1_000, last: .init(ranAt: 5_000, build: "120")) == .cold)
    }

    /// The shelf's covers are drawn when every cover in view has its jacket or its typeset cover; a shelf with no cover
    /// in view yet (before the first layout says which are) isn't drawn.
    @Test func coversAreDrawnWhenEveryCoverInViewIsSettled() {
        let settled: Set<String> = ["a", "b"]
        #expect(LaunchHold.coversDrawn(inView: ["a", "b"], settled: settled.contains))
        #expect(!LaunchHold.coversDrawn(inView: ["a", "c"], settled: settled.contains), "c is still on its way")
        #expect(!LaunchHold.coversDrawn(inView: [], settled: settled.contains), "nothing in view yet")
    }

    /// The covers' time is the first frame they were drawn on, after the first frame, and only inside the window.
    @Test func theCoversTimeIsTheFirstFrameTheyWereDrawnOn() {
        var hold = LaunchHold(firstFrame: 10.0)
        hold.frame(at: 10.5)
        hold.coversDrawn(at: 10.75)
        hold.coversDrawn(at: 11.0)
        #expect(hold.coversDrawnMs == 750)

        var late = LaunchHold(firstFrame: 0)
        late.frame(at: 5.1)
        late.coversDrawn(at: 5.2)
        #expect(late.coversDrawnMs == nil, "drawn after the window: not timed")
    }
}

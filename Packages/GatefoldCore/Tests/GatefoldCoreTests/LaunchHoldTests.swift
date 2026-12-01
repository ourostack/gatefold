import Testing
@testable import GatefoldCore

/// Counts-only telemetry for the launch: the longest the main thread held the screen in the 5 s after the first frame,
/// bucketed, and whether the launch was cold or warm. CI's simulators held 1.7 to 3.4 s after the first frame even on
/// quiet runners, mostly in Metal's shader compiles and the system's own work (gatefold probe run 46546704347); only
/// devices can say whether he feels any of it.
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
    }

    /// A hold that begins inside the 5 s counts whole, though it ends after them; the first frame after them ends the
    /// watch.
    @Test func aHoldAcrossTheEndCountsWholeAndEndsTheWatch() {
        var hold = LaunchHold(firstFrame: 0)
        for t in stride(from: 0.5, through: 4.9, by: 0.1) { hold.frame(at: t) }
        hold.frame(at: 6.4)
        #expect(hold.longestMs == 1_500)
        #expect(hold.isOver)
        hold.frame(at: 9.0)
        #expect(hold.longestMs == 1_500, "a gap after the window doesn't count")
    }

    @Test func noFramesIsNoHold() {
        let hold = LaunchHold(firstFrame: 0)
        #expect(hold.longestMs == 0)
    }

    /// Cold: the first launch since the device started or the app was updated (its code not in memory or caches).
    @Test func theFirstLaunchSinceBootOrUpdateIsCold() {
        let now = LaunchHold.Launch(bootedAt: 1_000, build: "120")
        #expect(LaunchHold.kind(now, last: nil) == .cold)
        #expect(LaunchHold.kind(now, last: .init(bootedAt: 900, build: "120")) == .cold)
        #expect(LaunchHold.kind(now, last: .init(bootedAt: 1_000, build: "119")) == .cold)
        #expect(LaunchHold.kind(now, last: .init(bootedAt: 1_000, build: "120")) == .warm)
    }
}

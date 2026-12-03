import Testing
@testable import GatefoldCore

/// The clock the reader's deadlines run on: the real one, which a test moves on past a deadline in which nothing happens,
/// so the deadline comes as it would, only sooner.
@Suite struct DeadlineClockTests {
    /// Unskipped, it is the real clock.
    @Test func unskippedItIsTheRealClock() {
        let clock = DeadlineClock()
        let before = ContinuousClock.now
        let now = clock.now
        #expect(now >= before && now - before < .milliseconds(50))
        #expect(clock.skipped == .zero)
    }

    /// A skip moves its time on, and keeps it there.
    @Test func aSkipMovesItsTimeOn() {
        let clock = DeadlineClock()
        clock.skip(.seconds(3))
        clock.skip(.seconds(2))
        #expect(clock.skipped == .seconds(5))
        let ahead = clock.now - ContinuousClock.now
        #expect(ahead > .milliseconds(4_950) && ahead <= .seconds(5))
    }

    /// A sleep past which a skip moves the clock wakes at once, not at the real time.
    @Test func aSleepWakesAtOnceWhenASkipPassesItsDeadline() async {
        let clock = DeadlineClock()
        let started = ContinuousClock.now
        let sleeping = Task { await clock.sleep(for: .seconds(30)); return ContinuousClock.now }
        try? await Task.sleep(for: .milliseconds(100))
        clock.skip(.seconds(30))
        let woke = await sleeping.value
        #expect(woke - started < .seconds(2), "woke \(woke - started) after it began, for a 30 s sleep skipped at 0.1 s")
    }

    /// A skip short of a sleep's deadline leaves it asleep for the rest, on the real clock.
    @Test func aSkipShortOfTheDeadlineLeavesTheRest() async {
        let clock = DeadlineClock()
        let started = ContinuousClock.now
        let sleeping = Task { await clock.sleep(for: .milliseconds(1_500)); return ContinuousClock.now }
        try? await Task.sleep(for: .milliseconds(100))
        clock.skip(.seconds(1))
        let woke = await sleeping.value
        let took = woke - started
        #expect(took >= .milliseconds(450) && took < .milliseconds(1_400), "slept \(took): 1.5 s less the 1 s skipped")
    }

    /// Unskipped, a sleep wakes at its real deadline.
    @Test func unskippedASleepWakesAtItsRealDeadline() async {
        let clock = DeadlineClock()
        let started = ContinuousClock.now
        await clock.sleep(for: .milliseconds(300))
        let took = ContinuousClock.now - started
        #expect(took >= .milliseconds(300) && took < .seconds(2), "slept \(took) for 300 ms")
    }

    /// A deadline already passed doesn't sleep at all.
    @Test func aPassedDeadlineDoesntSleep() async {
        let clock = DeadlineClock()
        let started = ContinuousClock.now
        await clock.sleep(until: clock.now - .seconds(1))
        #expect(ContinuousClock.now - started < .milliseconds(100))
    }

    /// A cancelled sleep wakes at once.
    @Test func aCancelledSleepWakesAtOnce() async {
        let clock = DeadlineClock()
        let started = ContinuousClock.now
        let sleeping = Task { await clock.sleep(for: .seconds(30)); return ContinuousClock.now }
        try? await Task.sleep(for: .milliseconds(100))
        sleeping.cancel()
        let woke = await sleeping.value
        #expect(woke - started < .seconds(2), "woke \(woke - started) after it began, cancelled at 0.1 s")
    }
}

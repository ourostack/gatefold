import Synchronization
import Testing
@testable import GatefoldCore

/// The clock the reader's deadlines run on: the real one, which a test moves on past a deadline in which nothing happens,
/// so the deadline comes as it would, only sooner.
///
/// These run on a time the test moves by hand (`HandTime`), so no bar depends on how busy the runner is: a sleep's
/// wakes are counted in its own time, never measured against the wall clock (gatefold#1033's run 47502196930: four
/// sleeps that should have woken within 2 s all woke 3.1 s after they began, together, on a starved runner). One test
/// runs on the real clock, with a generous bar.
@Suite(.timeLimit(.minutes(1))) struct DeadlineClockTests {
    /// Unskipped, it is the real clock.
    @Test func unskippedItIsTheRealClock() {
        let clock = DeadlineClock()
        let before = ContinuousClock.now
        let now = clock.now
        #expect(now >= before && now - before < .seconds(5))
        #expect(clock.skipped == .zero)
    }

    /// On the real clock, a sleep wakes at its deadline, not before; the bar after it only catches a sleep that never
    /// woke on its own.
    @Test func onTheRealClockASleepWakesAtItsDeadline() async {
        let clock = DeadlineClock()
        let started = ContinuousClock.now
        await clock.sleep(for: .milliseconds(100))
        let took = ContinuousClock.now - started
        #expect(took >= .milliseconds(100) && took < .seconds(20), "slept \(took) for 100 ms")
    }

    /// A skip moves its time on, and keeps it there.
    @Test func aSkipMovesItsTimeOn() {
        let time = HandTime()
        let clock = DeadlineClock(time: time)
        let start = clock.now
        clock.skip(.seconds(3))
        clock.skip(.seconds(2))
        #expect(clock.skipped == .seconds(5))
        #expect(clock.now - start == .seconds(5))
        time.advance(by: .seconds(1))
        #expect(clock.now - start == .seconds(6), "the skips stay on top of the time going by")
    }

    /// A sleep past which a skip moves the clock wakes at once, with no time gone by.
    @Test func aSleepWakesAtOnceWhenASkipPassesItsDeadline() async {
        let time = HandTime()
        let clock = DeadlineClock(time: time)
        let start = clock.now
        let sleeping = Task { await clock.sleep(for: .seconds(30)); return clock.now }
        await time.sleepers(1)
        clock.skip(.seconds(30))
        let woke = await sleeping.value
        #expect(time.gone == .zero, "\(time.gone) went by before a 30 s sleep skipped past its deadline woke")
        #expect(woke - start == .seconds(30))
    }

    /// A skip short of a sleep's deadline leaves it asleep for the rest, in the clock's own time.
    @Test func aSkipShortOfTheDeadlineLeavesTheRest() async {
        let time = HandTime()
        let clock = DeadlineClock(time: time)
        let start = clock.now
        let woken = Flag()
        let sleeping = Task { await clock.sleep(for: .milliseconds(1_500)); woken.set(); return clock.now }
        await time.sleepers(1)
        clock.skip(.seconds(1))
        // The skip gives the sleep a timer for the 0.5 s left of it, beside its first one for 1.5 s.
        await time.sleepers(2)
        #expect(!woken.isSet, "a skip of 1 s woke a sleep of 1.5 s")
        time.advance(by: .milliseconds(400))
        #expect(!woken.isSet, "the sleep woke with 0.1 s of it left")
        time.advance(by: .milliseconds(100))
        let woke = await sleeping.value
        #expect(time.gone == .milliseconds(500), "it woke after \(time.gone), not the 0.5 s the skip left")
        #expect(woke - start == .milliseconds(1_500))
    }

    /// Unskipped, a sleep wakes at its deadline: not a moment before, and as soon as it comes.
    @Test func unskippedASleepWakesAtItsDeadline() async {
        let time = HandTime()
        let clock = DeadlineClock(time: time)
        let woken = Flag()
        let sleeping = Task { await clock.sleep(for: .milliseconds(300)); woken.set() }
        await time.sleepers(1)
        time.advance(by: .milliseconds(299))
        #expect(!woken.isSet, "the sleep woke 1 ms before its deadline")
        time.advance(by: .milliseconds(1))
        await sleeping.value
        #expect(time.gone == .milliseconds(300))
    }

    /// A deadline already passed doesn't sleep at all.
    @Test func aPassedDeadlineDoesntSleep() async {
        let time = HandTime()
        let clock = DeadlineClock(time: time)
        await clock.sleep(until: clock.now - .seconds(1))
        #expect(time.waiting == 0, "a deadline passed set a timer")
        #expect(time.gone == .zero)
    }

    /// A cancelled sleep wakes at once.
    @Test func aCancelledSleepWakesAtOnce() async {
        let time = HandTime()
        let clock = DeadlineClock(time: time)
        let sleeping = Task { await clock.sleep(for: .seconds(30)) }
        await time.sleepers(1)
        sleeping.cancel()
        await sleeping.value
        #expect(time.gone == .zero, "\(time.gone) went by before a cancelled sleep woke")
    }
}

/// A time that moves only when the test moves it (`advance`). Its sleeps wake when it passes their deadline, and a test
/// can wait for a number of them to have begun (`sleepers`), so nothing in a test waits on the wall clock.
final class HandTime: DeadlineTime {
    private struct Sleeper {
        let deadline: Duration
        let wake: CheckedContinuation<Void, Never>
    }

    private struct State {
        var gone: Duration = .zero
        var begun = 0
        var sleepers: [Sleeper] = []
        var arrivals: [(count: Int, wake: CheckedContinuation<Void, Never>)] = []
    }

    private let start = ContinuousClock.now
    private let state = Mutex(State())

    /// How far the test has moved this time on.
    var gone: Duration { state.withLock { $0.gone } }

    /// The sleeps on this time not yet woken.
    var waiting: Int { state.withLock { $0.sleepers.count } }

    var now: ContinuousClock.Instant { start + gone }

    func sleep(for duration: Duration) async throws {
        await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
            let arrived: [CheckedContinuation<Void, Never>] = state.withLock { state in
                state.begun += 1
                if duration > .zero {
                    state.sleepers.append(Sleeper(deadline: state.gone + duration, wake: wake))
                }
                let begun = state.begun
                let due = state.arrivals.filter { $0.count <= begun }.map(\.wake)
                state.arrivals.removeAll { $0.count <= begun }
                return due
            }
            if duration <= .zero { wake.resume() }
            arrived.forEach { $0.resume() }
        }
    }

    /// Returns once `count` sleeps have begun on this time, all told.
    func sleepers(_ count: Int) async {
        await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
            let now = state.withLock { state in
                if state.begun >= count { return true }
                state.arrivals.append((count, wake))
                return false
            }
            if now { wake.resume() }
        }
    }

    /// Moves this time on by `duration`, waking every sleep whose deadline that reaches.
    func advance(by duration: Duration) {
        let due: [CheckedContinuation<Void, Never>] = state.withLock { state in
            state.gone += duration
            let gone = state.gone
            let due = state.sleepers.filter { $0.deadline <= gone }.map(\.wake)
            state.sleepers.removeAll { $0.deadline <= gone }
            return due
        }
        due.forEach { $0.resume() }
    }
}

/// A flag a sleeping task sets as it wakes, read by the test.
final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

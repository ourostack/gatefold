import Foundation
import Synchronization

/// The time a `DeadlineClock` runs on: what time it is, and a timer. The app's is the real clock (`RealTime`); a test
/// gives one it moves by hand, so its bars count the clock's own time rather than the wall clock's.
public protocol DeadlineTime: Sendable {
    var now: ContinuousClock.Instant { get }
    func sleep(for duration: Duration) async throws
}

/// The real clock.
public struct RealTime: DeadlineTime {
    public init() {}
    public var now: ContinuousClock.Instant { ContinuousClock.now }
    public func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}

/// The time the reader's deadlines run on: the real clock, which a test can move on past a deadline (`skip`). In the app
/// nothing skips, so it is the real clock. A test whose rig waits out a deadline in which nothing happens (a chapter
/// that never places, judged after `NeverPlaced.blankLimit` unchanged) skips it instead: the deadline is reached as it
/// would be, by the time the product reads, only sooner.
///
/// Its sleeps wake at their deadline on this clock: at the real time it comes, or at once when a skip passes it. Nothing
/// polls; a sleep is one timer on its time (`DeadlineTime`), and a skip wakes the sleeps it passes.
public final class DeadlineClock: Sendable {
    public typealias Instant = ContinuousClock.Instant

    private struct Sleeper {
        let deadline: Instant
        let wake: CheckedContinuation<Void, Never>
    }

    private struct State {
        var skipped: Duration = .zero
        var sleepers: [UUID: Sleeper] = [:]
    }

    private let state = Mutex(State())
    private let time: any DeadlineTime

    /// A clock on `time`: the real clock, unless a test gives its own.
    public init(time: any DeadlineTime = RealTime()) {
        self.time = time
    }

    /// The time on this clock: the real time, plus every skip so far.
    public var now: Instant { time.now + state.withLock { $0.skipped } }

    /// How far the skips have moved this clock past the real time.
    public var skipped: Duration { state.withLock { $0.skipped } }

    /// Moves the clock on by `duration` at once, waking every sleep whose deadline that passes. The ones it doesn't pass
    /// get a real timer for what is left of theirs.
    public func skip(_ duration: Duration) {
        guard duration > .zero else { return }
        let (woken, left): ([CheckedContinuation<Void, Never>], [(UUID, Duration)]) = state.withLock { state in
            state.skipped += duration
            let now = time.now + state.skipped
            let due = state.sleepers.filter { $0.value.deadline <= now }
            for id in due.keys { state.sleepers[id] = nil }
            return (due.map(\.value.wake), state.sleepers.map { ($0.key, $0.value.deadline - now) })
        }
        woken.forEach { $0.resume() }
        for (id, rest) in left { wakeIfDue(id, after: rest) }
    }

    /// Sleeps until `deadline` on this clock, or until the task is cancelled. Returns at once for a deadline passed.
    public func sleep(until deadline: Instant) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                let left: Duration? = state.withLock { state in
                    let now = time.now + state.skipped
                    guard deadline > now, !Task.isCancelled else { return nil }
                    state.sleepers[id] = Sleeper(deadline: deadline, wake: wake)
                    return deadline - now
                }
                guard let left else { return wake.resume() }
                // The real timer, for a deadline no skip reaches first. Whichever comes first takes the sleeper out
                // and wakes it; the other finds it gone.
                wakeIfDue(id, after: left)
            }
        } onCancel: {
            wake(id)
        }
    }

    /// Sleeps for `duration` on this clock (`sleep(until:)`).
    public func sleep(for duration: Duration) async {
        await sleep(until: now + duration)
    }

    /// After `delay` on the real clock, wakes a sleeper whose deadline has come on this clock. A real timer can fire a
    /// hair early against a clock read a moment later, so one that isn't due yet waits the rest; one already woken (by
    /// a skip, its cancelling or another timer) is gone, and nothing is done.
    private func wakeIfDue(_ id: UUID, after delay: Duration) {
        let time = self.time
        Task { [weak self] in
            try? await time.sleep(for: delay)
            guard let self else { return }
            let left: Duration? = self.state.withLock { state in
                guard let sleeper = state.sleepers[id] else { return nil }
                let now = time.now + state.skipped
                return sleeper.deadline > now ? sleeper.deadline - now : .zero
            }
            guard let left else { return }
            if left > .zero { self.wakeIfDue(id, after: left) } else { self.wake(id) }
        }
    }

    private func wake(_ id: UUID) {
        let sleeper = state.withLock { $0.sleepers.removeValue(forKey: id) }
        sleeper?.wake.resume()
    }
}

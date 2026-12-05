import Foundation
import Synchronization

/// One deadline for the page's reply to a script the reader is waiting on (gatefold#1037), on a `DeadlineClock`: armed
/// when the script is sent (`sent`), cancelled by its reply (`answered`). Nothing polls: the deadline is one sleep on
/// the clock, woken at its time or by its cancelling.
public final class ReplyDeadline: Sendable {
    private struct State {
        var generation: Int?
        var token: UUID?
        var task: Task<Void, Never>?
    }

    private let clock: DeadlineClock
    private let limit: Duration
    private let missed: @Sendable (Int) -> Void
    private let state = Mutex(State())

    /// A deadline `limit` after each send on `clock`; `missed` is told the reflow whose script had no reply by then.
    public init(clock: DeadlineClock, limit: Duration, missed: @escaping @Sendable (Int) -> Void) {
        self.clock = clock
        self.limit = limit
        self.missed = missed
    }

    /// The reflow whose script's reply is awaited, if any.
    public var armed: Int? { state.withLock { $0.generation } }

    /// A script of reflow `generation` was sent: arms its deadline, `limit` from now, unless one is armed already for it
    /// (the first script's deadline stands) or for a newer reflow. A newer reflow's replaces an older one's, which is
    /// never missed. Returns the deadline's task, which ends when it is missed or cancelled; nil when nothing was armed.
    @discardableResult
    public func sent(_ generation: Int) -> Task<Void, Never>? {
        let clock = clock, limit = limit
        return state.withLock { state in
            if let armed = state.generation, armed >= generation { return nil }
            state.task?.cancel()
            let token = UUID()
            let task = Task { [weak self] in
                await clock.sleep(for: limit)
                guard let self else { return }
                // Still this send's deadline: no reply, no newer send and no cancel came first. Told once, outside the lock.
                let due = self.state.withLock { state -> Bool in
                    guard state.token == token else { return false }
                    state = State()
                    return true
                }
                if due { self.missed(generation) }
            }
            state = State(generation: generation, token: token, task: task)
            return task
        }
    }

    /// A reply came for a script of reflow `generation`: its deadline, or an older reflow's, is cancelled. A late
    /// reply for an older reflow leaves a newer one's armed.
    public func answered(_ generation: Int) {
        state.withLock { state in
            guard let armed = state.generation, armed <= generation else { return }
            state.task?.cancel()
            state = State()
        }
    }

    /// Cancels whatever deadline is armed: the reader closed, or its page was built again.
    public func cancel() {
        state.withLock { state in
            state.task?.cancel()
            state = State()
        }
    }
}

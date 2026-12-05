import Synchronization
import Testing
@testable import GatefoldCore

/// One deadline for the page's reply to a script the reader is waiting on (gatefold#1037): armed when the script is sent,
/// cancelled by its reply, and missed once if no reply comes by then. Main's iPad waited 7 minutes on a restarted
/// reflow's first script, which never came back. On a time the test moves by hand (`HandTime`): nothing here waits on
/// the wall clock.
@Suite(.timeLimit(.minutes(1))) struct ReplyDeadlineTests {
    /// The reflows whose deadline was missed, in order.
    final class Missed: Sendable {
        private let list = Mutex<[Int]>([])
        var all: [Int] { list.withLock { $0 } }
        func add(_ generation: Int) { list.withLock { $0.append(generation) } }
    }

    private let limit: Duration = .seconds(12)

    private func deadline() -> (ReplyDeadline, HandTime, Missed) {
        let time = HandTime()
        let missed = Missed()
        let deadline = ReplyDeadline(clock: DeadlineClock(time: time), limit: limit) { missed.add($0) }
        return (deadline, time, missed)
    }

    /// No reply: the deadline is missed once, when it comes, and not before.
    @Test func noReplyMissesTheDeadlineOnceWhenItComes() async throws {
        let (deadline, time, missed) = deadline()
        let armed = try #require(deadline.sent(1), "the script's deadline was armed")
        await time.sleepers(1)
        time.advance(by: limit - .seconds(1))
        #expect(missed.all.isEmpty, "missed \(missed.all) a second before its deadline")
        time.advance(by: .seconds(1))
        await armed.value
        #expect(missed.all == [1], "missed \(missed.all), not reflow 1's once")
        #expect(deadline.armed == nil, "a missed deadline is no longer armed")
    }

    /// A reply before the deadline cancels it: nothing is missed, and nothing is left asleep on the time.
    @Test func aReplyCancelsTheDeadline() async throws {
        let (deadline, time, missed) = deadline()
        let armed = try #require(deadline.sent(1))
        await time.sleepers(1)
        deadline.answered(1)
        await armed.value
        time.advance(by: limit * 2)
        #expect(missed.all.isEmpty, "missed \(missed.all) after its reply")
        #expect(deadline.armed == nil)
    }

    /// A second script sent before the first's reply keeps the first's deadline: one deadline, from the first send.
    @Test func aSecondScriptKeepsTheFirstsDeadline() async throws {
        let (deadline, time, missed) = deadline()
        let armed = try #require(deadline.sent(1))
        await time.sleepers(1)
        time.advance(by: .seconds(5))
        #expect(deadline.sent(1) == nil, "a second script of reflow 1 armed a second deadline")
        time.advance(by: limit - .seconds(5))
        await armed.value
        #expect(missed.all == [1], "missed \(missed.all), not reflow 1's at its first script's deadline")
    }

    /// A newer reflow's script replaces an older one's deadline: only the newer one's can be missed.
    @Test func aNewerReflowsScriptReplacesTheOlders() async throws {
        let (deadline, time, missed) = deadline()
        let older = try #require(deadline.sent(1))
        await time.sleepers(1)
        let newer = try #require(deadline.sent(2), "a newer reflow's script armed no deadline")
        await older.value
        await time.sleepers(2)
        time.advance(by: limit)
        await newer.value
        #expect(missed.all == [2], "missed \(missed.all), not only reflow 2's")
    }

    /// A late reply to an older reflow's script leaves the newer one's deadline armed, and an older reflow's script
    /// arms nothing over it.
    @Test func anOlderReflowNeitherCancelsNorReplacesANewersDeadline() async throws {
        let (deadline, time, missed) = deadline()
        let armed = try #require(deadline.sent(2))
        await time.sleepers(1)
        deadline.answered(1)
        #expect(deadline.sent(1) == nil, "an older reflow's script armed a deadline over a newer one's")
        #expect(deadline.armed == 2)
        time.advance(by: limit)
        await armed.value
        #expect(missed.all == [2])
    }

    /// Cancelled (the reader closes, or the page is built again), nothing is missed.
    @Test func aCancelledDeadlineIsNeverMissed() async throws {
        let (deadline, time, missed) = deadline()
        let armed = try #require(deadline.sent(3))
        await time.sleepers(1)
        deadline.cancel()
        await armed.value
        time.advance(by: limit)
        #expect(missed.all.isEmpty)
        #expect(deadline.armed == nil)
    }
}

import Testing
@testable import Gatefold

/// A jump of his that Readium refuses while its navigator is busy (another go or a turn under way) is held and sent again
/// when Readium says it is idle, never by polling. Nothing it holds can stick: the newest jump replaces it, his move or
/// the page going away drops it, and its limit ends it.
@MainActor @Suite struct RefusedJumpTests {
    /// Readium as the jumps see it: whether it is busy, and how each go answers.
    @MainActor final class Navigator {
        var busy = false
        var answers: [Bool] = []
        private(set) var sends = 0
        /// A go that never comes back, as a spread whose load was lost holds Readium's.
        var hangs = false
        func go() async -> Bool {
            sends += 1
            if hangs { while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) } }
            return answers.isEmpty ? !busy : answers.removeFirst()
        }
    }

    private func jump(_ jumps: RefusedJumps, _ nav: Navigator, limit: Duration = .seconds(30)) -> Task<RefusedJumps.Outcome, Never> {
        Task { await jumps.send(limit: limit, go: { await nav.go() }, isNavigating: { nav.busy }) }
    }

    /// Lets the tasks run until `done` or 2 s pass: the jumps wait on signals, so this only gives them turns.
    private func settle(_ done: () -> Bool = { false }) async {
        for _ in 0..<200 where !done() { await Task.yield(); try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aJumpReadiumTakesIsSentOnce() async {
        let jumps = RefusedJumps(), nav = Navigator()
        let ended = await jump(jumps, nav).value
        #expect(ended == .taken)
        #expect(nav.sends == 1)
        #expect(!jumps.isHolding)
    }

    @Test func aRefusedJumpWaitsForReadiumToBeIdleThenIsSentAgain() async {
        let jumps = RefusedJumps(), nav = Navigator()
        nav.busy = true
        let t = jump(jumps, nav)
        await settle { jumps.isHolding }
        #expect(jumps.isHolding, "a refused jump isn't held")
        await settle()
        #expect(nav.sends == 1, "a held jump was sent again before Readium was idle: it polls")
        nav.busy = false
        jumps.navigatorBecameIdle()
        let tEnded = await t.value
        #expect(tEnded == .resent)
        #expect(nav.sends == 2)
        #expect(!jumps.isHolding)
    }

    @Test func aJumpRefusedAgainWhenSentAgainWaitsForTheNextIdle() async {
        let jumps = RefusedJumps(), nav = Navigator()
        nav.busy = true
        nav.answers = [false, false, true]
        let t = jump(jumps, nav)
        await settle { jumps.isHolding }
        jumps.navigatorBecameIdle()  // another go of ours took the idle first: still busy
        await settle { nav.sends == 2 }
        #expect(jumps.isHolding, "a jump refused again let go")
        nav.busy = false
        jumps.navigatorBecameIdle()
        let tEnded = await t.value
        #expect(tEnded == .resent)
        #expect(nav.sends == 3)
    }

    @Test func theNewestJumpReplacesAHeldOne() async {
        let jumps = RefusedJumps(), first = Navigator(), second = Navigator()
        first.busy = true; second.busy = true
        let a = jump(jumps, first)
        await settle { jumps.isHolding }
        let b = jump(jumps, second)
        let aEnded = await a.value
        #expect(aEnded == .replaced, "the older jump wasn't replaced by the newer one")
        await settle { second.sends == 1 }
        #expect(jumps.isHolding)
        second.busy = false
        jumps.navigatorBecameIdle()
        let bEnded = await b.value
        #expect(bEnded == .resent)
        #expect(first.sends == 1, "the replaced jump was sent again")
    }

    @Test func aTurnOfHisReplacesAHeldJumpAndTurnsOnceReadiumIsIdle() async {
        // The latest move wins: a turn he asks for while his jump is held replaces it, and waits for Readium as the jump
        // did, never refused and dropped.
        let jumps = RefusedJumps(), nav = Navigator()
        nav.busy = true
        let jump = self.jump(jumps, nav)
        await settle { jumps.isHolding }
        var turns = 0
        let turn = Task { await jumps.send(limit: .seconds(30), go: { if nav.busy { return false }; turns += 1; return true }, isNavigating: { nav.busy }) }
        let jumpEnded = await jump.value
        #expect(jumpEnded == .replaced, "the held jump wasn't replaced by his turn")
        await settle { jumps.isHolding }
        #expect(turns == 0, "the turn went while Readium was busy")
        nav.busy = false
        jumps.navigatorBecameIdle()
        let turnEnded = await turn.value
        #expect(turnEnded == .resent)
        #expect(turns == 1, "the turn never went once Readium was idle")
        #expect(nav.sends == 1, "the replaced jump was sent again after his turn")
    }

    @Test(arguments: [RefusedJumps.Drop.hisMove, .closed, .pageGone])
    func aHeldJumpIsDroppedWhenHeMovesOrThePageGoes(_ why: RefusedJumps.Drop) async {
        let jumps = RefusedJumps(), nav = Navigator()
        nav.busy = true
        let t = jump(jumps, nav)
        await settle { jumps.isHolding }
        jumps.drop(why)
        let tEnded = await t.value
        #expect(tEnded == .dropped(why))
        nav.busy = false
        jumps.navigatorBecameIdle()
        await settle()
        #expect(nav.sends == 1, "a dropped jump was sent again: it would yank him")
        #expect(!jumps.isHolding)
    }

    @Test func aJumpStillRefusedAtItsLimitGivesUp() async {
        let jumps = RefusedJumps(), nav = Navigator()
        // Sent with it, refused as long: still held when the first gives up, so the first gave up at its own limit, not
        // at a later one. An order, not a time: a busy runner held a fixed 3 s bar's tasks back past it.
        let longer = RefusedJumps(), longerNav = Navigator()
        nav.busy = true
        longerNav.busy = true
        let held = jump(longer, longerNav, limit: .seconds(600))
        let ended = await jump(jumps, nav, limit: .milliseconds(300)).value
        #expect(ended == .gaveUp)
        #expect(longer.isHolding, "the jump with the longer limit gave up as soon")
        #expect(!jumps.isHolding, "a jump that gave up is still held")
        longer.drop(.closed)
        _ = await held.value
    }

    @Test func aResendWhoseGoNeverReturnsHoldsNothing() async {
        let jumps = RefusedJumps(), nav = Navigator(), next = Navigator()
        nav.busy = true
        let hung = jump(jumps, nav)
        await settle { jumps.isHolding }
        nav.hangs = true
        jumps.navigatorBecameIdle()
        await settle { nav.sends == 2 }
        #expect(!jumps.isHolding, "a jump whose resend hangs is still held")
        // A newer jump, refused while the hung go keeps Readium busy, waits on its own and ends at its own limit.
        next.busy = true
        let ended = await jump(jumps, next, limit: .milliseconds(300)).value
        #expect(ended == .gaveUp)
        hung.cancel()
    }

    @Test func aJumpRefusedWithReadiumIdleIsSentOnceMoreAndNotHeld() async {
        // Refused with Readium idle: either it went idle before the refusal came back (its signal gone by), so one more
        // send at once takes it, or it refuses for another reason (no such chapter), and waiting would never end.
        let jumps = RefusedJumps(), nav = Navigator()
        nav.answers = [false, false]
        let ended = await jump(jumps, nav).value
        #expect(ended == .refused)
        #expect(nav.sends == 2)
        #expect(!jumps.isHolding)
    }

    @Test func readiumIdleByTheTimeTheRefusalIsBackSendsAtOnce() async {
        let jumps = RefusedJumps(), nav = Navigator()
        nav.answers = [false, true]
        let ended = await jump(jumps, nav).value
        #expect(ended == .resent)
        #expect(nav.sends == 2)
        #expect(!jumps.isHolding)
    }
}

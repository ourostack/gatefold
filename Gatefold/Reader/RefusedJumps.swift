import Foundation
import GatefoldCore

/// A jump of his that Readium refuses while its navigator is busy (another go or a turn under way: its `go(to:)` answers
/// false at once and moves nothing). Held, and sent again when Readium says it is idle (`navigatorDidBecomeIdle`), never
/// by polling. One is held at a time, and nothing it holds can stick:
/// - the newest jump of his replaces a held one (`.replaced`);
/// - his move, a close or the page going away drops it (`drop`), so it never yanks him from where he went;
/// - its limit (the veil's) ends the wait (`.gaveUp`), and he is told, as Back tells him.
/// A resend in flight holds nothing: a go that never returns is the host's to replace (`goesByReload`).
@MainActor final class RefusedJumps {
    enum Drop: Equatable, Sendable { case hisMove, closed, pageGone }
    enum Outcome: Equatable {
        /// Readium took the first send.
        case taken
        /// Refused while Readium was busy, then sent again once it was idle, and taken.
        case resent
        /// Refused with Readium idle, and again at once: not a busy navigator, so nothing to wait for.
        case refused
        /// A newer jump of his took its place while it was held.
        case replaced
        /// Held when he moved, or the page closed or went away.
        case dropped(Drop)
        /// Still refused when its limit ran out.
        case gaveUp
    }

    /// Why a held jump's wait ended.
    private enum Wake { case idle, replaced, dropped(Drop), limit }
    private var held: (id: Int, wake: CheckedContinuation<Wake, Never>)?
    private var lastID = 0

    var isHolding: Bool { held != nil }

    /// Sends `go` until Readium takes it, waiting on Readium's idle signal between sends, for at most `limit` in all.
    func send(limit: Duration, go: () async -> Bool, isNavigating: () -> Bool) async -> Outcome {
        // A newer jump of his replaces a held one whether or not Readium takes it: the older must never land after it.
        lastID += 1
        let id = lastID
        wake(.replaced)
        if await go() { return .taken }
        guard lastID == id else { return .replaced }
        let ends = ContinuousClock.now + limit
        // One timer for the whole wait, not a loop: it ends the wait if the jump is still held at its limit. It keeps
        // this alive until then, so a held jump ends at its limit even if the page that held it is gone.
        let deadline = Task { @MainActor in
            try? await Task.sleep(until: ends)
            guard !Task.isCancelled, self.held?.id == id else { return }
            self.wake(.limit)
        }
        defer { deadline.cancel() }
        while true {
            if !isNavigating() {
                // Refused with Readium idle: its idle signal went by before the refusal came back, or Readium refuses
                // for another reason. One send at once tells which.
                if await go() { return .resent }
                guard lastID == id else { return .replaced }
                if !isNavigating() { return .refused }
            } else {
                switch await withCheckedContinuation({ (c: CheckedContinuation<Wake, Never>) in held = (id, c) }) {
                case .idle: if await go() { return .resent }
                case .replaced: return .replaced
                case .dropped(let why): return .dropped(why)
                case .limit: return .gaveUp
                }
                // Refused again: another go took the idle first. It waits for the next, unless a newer jump of his
                // came meanwhile or its limit has gone by.
                guard lastID == id else { return .replaced }
            }
            if ContinuousClock.now >= ends { return .gaveUp }
        }
    }

    /// Readium is idle again: the held jump goes once more.
    func navigatorBecameIdle() { wake(.idle) }

    /// He moved, or the page closed or went away: the held jump is dropped, never sent.
    func drop(_ why: Drop) { wake(.dropped(why)) }

    private func wake(_ why: Wake) {
        guard let h = held else { return }
        held = nil
        h.wake.resume(returning: why)
    }
}

extension RefusedJumps.Outcome {
    /// Readium took the jump, first time or sent again: its page is where it went, and what follows it (a search's
    /// settle on its match) may run.
    var went: Bool { self == .taken || self == .resent }
    /// How a refused jump ended, for its count; nil for one Readium took at once.
    var counted: RefusedJumpCounts.End? {
        switch self {
        case .taken: nil
        case .resent: .resent
        case .refused: .refused
        case .replaced: .replaced
        case .dropped: .dropped
        case .gaveUp: .gaveUp
        }
    }
}

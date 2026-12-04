import Foundation

/// A jump of his that Readium refuses while its navigator is busy (another go or a turn under way): today it is sent once,
/// and a refusal leaves him where he was.
@MainActor final class RefusedJumps {
    enum Drop: Equatable, Sendable { case hisMove, closed, pageGone }
    enum Outcome: Equatable {
        /// Readium took the first send.
        case taken
        /// Refused while Readium was busy, then sent again once it was idle, and taken.
        case resent
        /// Refused with Readium idle: not a busy navigator, so nothing to wait for.
        case refused
        /// A newer jump of his took its place while it was held.
        case replaced
        /// Held when he moved, or the page closed or went away.
        case dropped(Drop)
        /// Still refused when its limit ran out.
        case gaveUp
    }

    var isHolding: Bool { false }

    func send(limit: Duration, go: () async -> Bool, isNavigating: () -> Bool) async -> Outcome {
        await go() ? .taken : .refused
    }

    func navigatorBecameIdle() {}
    func drop(_ why: Drop) {}
}

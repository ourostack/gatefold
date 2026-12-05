/// When the next turn's leaf is made: at most one at a time, and a request that comes while one is being made is kept
/// for when it ends, never lost. The page settling again during a making asks for a leaf; that making may then go
/// unkept for the change, and with the request lost nothing asked again: the next turn had no leaf (probe run
/// 47526079814, the next leaf made only at his turn, 2.5 minutes later). Event-driven: no timer asks again.
public struct LeafAsks: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// No leaf is being made.
        case idle
        /// One is being made, and nothing has asked since it began.
        case making
        /// One is being made, and the page asked again since it began: the next is asked for when it ends.
        case makingWanted
    }

    public private(set) var state: State = .idle

    public init() {}

    /// The page asks for a leaf. True: make one now (the caller still checks the page is idle and needs one). False:
    /// one is being made; this ask is kept for when it ends.
    public mutating func ask() -> Bool {
        switch state {
        case .idle: state = .making; return true
        case .making, .makingWanted: state = .makingWanted; return false
        }
    }

    /// The caller found nothing to make after `ask` said to (the page not idle, or its leaf already kept).
    public mutating func notMade() {
        if state == .making { state = .idle }
    }

    /// The leaf being made is done, kept or not. True: the page asked while it was made, so ask again now.
    public mutating func made() -> Bool {
        defer { state = .idle }
        return state == .makingWanted
    }
}

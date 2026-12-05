/// What waits for the page to settle (words, no veil, no loading sign, no jump on its way) before it says anything: a
/// jump that gave up, whose pill comes up only over a page of words (`ReaderPage.whenSettled`). Only a settled page lets
/// them go on; every other end drops them, so nothing waits on a page that will never settle.
public struct SettleWaits<Wait> {
    public enum End: String, Sendable {
        /// The page shows words with nothing over it and nothing on its way.
        case settled
        /// A move of his: the jump that gave up is no longer the one he wants.
        case hisMove
        /// The book closed.
        case closed
        /// The chapter stalled for good: the page says it didn't load, and its own Try again takes over.
        case pageSaysItDidntLoad
    }

    private var waits: [Wait] = []

    public init() {}

    public var isEmpty: Bool { waits.isEmpty }

    public mutating func add(_ wait: Wait) { waits.append(wait) }

    /// The waits that go on, in the order they came: all of them once the page has settled, none for any other end.
    /// Either way, none waits on.
    public mutating func end(_ end: End) -> [Wait] {
        let ended = waits
        waits = []
        return end == .settled ? ended : []
    }
}

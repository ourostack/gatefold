/// A reader's own jumps that Readium refused, counted for counts-only telemetry: per path (the scrubber, Contents, a
/// search hit...), how many were refused, how many of those were sent again and taken, and how many gave up at their
/// limit (he was told), were dropped by a move of his or replaced by a newer jump. Readium refuses a jump while another
/// go or a turn is under way, and before this was counted the jump did nothing at all (gatefold: refused jumps).
/// Nothing about the book, the page or him.
///
/// The app adds each refused jump as it ends, from the book's open until it closes. Every `batch` refusals `add` hands
/// back a summary to send and starts the next; on closing the book or leaving the app, `take` hands back the rest.
public struct RefusedJumpCounts: Sendable, Equatable {
    /// Refusals in one summary.
    public static let batch = 20

    /// Where his jump came from.
    public enum Path: String, CaseIterable, Sendable {
        case scrubber, contents, search, highlight, bookmark, link, catchUp = "catch_up"
    }

    /// How a refused jump ended.
    public enum End: String, CaseIterable, Sendable {
        /// Sent again once Readium was idle, and taken.
        case resent
        /// Still refused at its limit: he was told, and one more tap tries again.
        case gaveUp = "gave_up"
        /// A turn or another move of his came first.
        case dropped
        /// A newer jump of his took its place.
        case replaced
        /// Refused with Readium idle (no such place): nothing to wait for.
        case refused
    }

    /// One summary's counts.
    public struct Counts: Sendable, Equatable {
        private var counts: [Path: [End: Int]] = [:]
        public private(set) var refusals = 0
        public init() {}
        public func count(_ path: Path, _ end: End) -> Int { counts[path]?[end] ?? 0 }
        /// Nothing to send.
        public var isEmpty: Bool { refusals == 0 }
        mutating func add(_ path: Path, _ end: End) {
            counts[path, default: [:]][end, default: 0] += 1
            refusals += 1
        }
    }

    private var counts = Counts()

    public init() {}

    /// A refused jump ended. Hands back a summary when `batch` have been counted.
    public mutating func add(_ path: Path, _ end: End) -> Counts? {
        counts.add(path, end)
        guard counts.refusals >= Self.batch else { return nil }
        return take()
    }

    /// The counts so far, and a fresh start.
    public mutating func take() -> Counts {
        defer { counts = Counts() }
        return counts
    }
}

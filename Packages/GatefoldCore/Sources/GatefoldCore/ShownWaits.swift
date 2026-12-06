/// How long each chapter's page took from its load's start until it was shown, for counts-only telemetry (gatefold#94):
/// counted by bucket, apart for a web view's first document, which waits on a page process to start, and a later one,
/// such as a turn's crossing into the next chapter in the web view handed on from the spread before. On CI such a
/// crossing waited 0.4 to 1.8 s before WebKit first asked about its load (gatefold probe run 47695473139), on starved
/// runners; only devices can say how long he waits there. Nothing about the book or the chapter.
///
/// The app tells each load of the page in front as it begins (`began`) and as it is shown (`shown`), and a load taken
/// down or failed before it showed (`ended`). Every `batch` loads `shown` hands back a summary to send and starts the
/// next; on closing the book or leaving the app, `take` hands back the rest.
public struct ShownWaits: Sendable, Equatable {
    /// Loads in one summary.
    public static let batch = 50

    /// One summary's counts, in `ServerWaits`' kinds and buckets.
    public struct Counts: Sendable, Equatable {
        public private(set) var counts: [ServerWaits.Kind: [ServerWaits.Bucket: Int]] = [:]
        public private(set) var loads = 0
        public init() {}
        public func count(_ kind: ServerWaits.Kind, _ bucket: ServerWaits.Bucket) -> Int { counts[kind]?[bucket] ?? 0 }
        /// Nothing to send.
        public var isEmpty: Bool { loads == 0 }
        mutating func add(_ kind: ServerWaits.Kind, _ bucket: ServerWaits.Bucket) {
            counts[kind, default: [:]][bucket, default: 0] += 1
            loads += 1
        }
    }

    private var counts = Counts()
    /// Loads begun and not yet shown or ended: when each began, and its kind.
    private var begun: [Int: Start] = [:]
    private struct Start: Sendable, Equatable {
        var ms: Int
        var kind: ServerWaits.Kind
    }

    public init() {}

    /// Load `id` began `ms` into the reader's clock, in a web view that had no document yet (`first`) or had one.
    public mutating func began(_ id: Int, kind: ServerWaits.Kind, ms: Int) {
        begun[id] = Start(ms: ms, kind: kind)
    }

    /// Load `id` was shown at `ms`: its wait counts once. Returns the summary to send once it holds `batch` loads.
    @discardableResult
    public mutating func shown(_ id: Int, ms: Int) -> Counts? {
        guard let start = begun.removeValue(forKey: id) else { return nil }
        counts.add(start.kind, ServerWaits.bucket(ms: max(0, ms - start.ms)))
        guard counts.loads >= Self.batch else { return nil }
        return take()
    }

    /// Load `id` was taken down or failed before it showed: it counts no wait.
    public mutating func ended(_ id: Int) {
        begun[id] = nil
    }

    /// What is counted and not yet sent, and a fresh start. Loads on their way keep their start.
    public mutating func take() -> Counts {
        defer { counts = Counts() }
        return counts
    }
}

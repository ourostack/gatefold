/// Each turn's longest frame, for counts-only telemetry: how many turns of each kind had their longest frame in each
/// bucket. CI's simulators render in software, so only phones can say whether a turn hitches as he feels it.
///
/// The app adds each turn as it ends, from the book's open until it closes. Every `batch` turns `add` hands back a
/// summary to send and starts the next; on closing the book or leaving the app, `take` hands back what is left.
/// Nothing about the book, the page or the time.
public struct TurnFrames: Sendable, Equatable {
    /// Turns in one summary, so a long read sends one event every `batch` turns, not one a turn.
    public static let batch = 50

    /// The first turn after the open, whatever began it, then a tap's (or key's) turn or a swipe's. And `cold`: the
    /// first curl since this build and OS were installed, which builds the curl's Metal pipelines (the shader cache
    /// cold): what that costs on a device, CI's simulators can't say (probe run 47292526514).
    public enum Kind: String, CaseIterable, Sendable { case first, tap, swipe, cold }

    /// The longest frame's range: <50, 50-100, 100-200, 200-400 or >=400 ms.
    public enum Bucket: String, CaseIterable, Sendable {
        case under50 = "lt50", to100 = "50_100", to200 = "100_200", to400 = "200_400", over400 = "ge400"
    }

    /// Why a summary was sent: `batch` turns were in it, the book closed, or he left the app.
    public enum Sent: String, Sendable { case batch, closed, left }

    /// One summary's counts.
    public struct Counts: Sendable, Equatable {
        public private(set) var counts: [Kind: [Bucket: Int]] = [:]
        public private(set) var turns = 0
        public init() {}
        public func count(_ kind: Kind, _ bucket: Bucket) -> Int { counts[kind]?[bucket] ?? 0 }
        mutating func add(_ kind: Kind, _ bucket: Bucket) {
            counts[kind, default: [:]][bucket, default: 0] += 1
            turns += 1
        }
    }

    public static func bucket(ms: Int) -> Bucket {
        switch ms {
        case ..<50: .under50
        case ..<100: .to100
        case ..<200: .to200
        case ..<400: .to400
        default: .over400
        }
    }

    private var counts = Counts()
    private var hadFirst = false

    public init() {}

    /// A turn ended, begun by `input` (`tap` or `swipe`), its longest frame `longestMs`. The first curl on a `cold`
    /// shader cache counts as `cold`; otherwise the first since the open counts as `first`. Returns the summary to
    /// send once it holds `batch` turns.
    @discardableResult
    public mutating func add(_ input: Kind, longestMs: Int, cold: Bool = false) -> Counts? {
        let kind: Kind = cold ? .cold : hadFirst ? input : .first
        hadFirst = true
        counts.add(kind, Self.bucket(ms: longestMs))
        guard counts.turns >= Self.batch else { return nil }
        return take()
    }

    /// What is counted and not yet sent, and a fresh start. Empty (`turns` 0) when there is nothing to send.
    public mutating func take() -> Counts {
        defer { counts = Counts() }
        return counts
    }
}

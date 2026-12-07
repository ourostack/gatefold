/// Each turn's longest frame, for counts-only telemetry: how many turns of each kind had their longest frame in each
/// bucket. CI's simulators render in software, so only phones can say whether a turn hitches as he feels it.
///
/// The app adds each turn as it ends, from the book's open until it closes. Every `batch` turns `add` hands back a
/// summary to send and starts the next; on closing the book or leaving the app, `take` hands back what is left.
/// With them, each turn's leaf as it began and main's time for each leaf pictured (`Leaf`, `LeafBucket`). Nothing about
/// the book, the page or the time.
public struct TurnFrames: Sendable, Equatable {
    /// Turns in one summary, so a long read sends one event every `batch` turns, not one a turn.
    public static let batch = 50

    /// The first turn after the open, whatever began it, then a tap's (or key's) turn or a swipe's.
    public enum Kind: String, CaseIterable, Sendable { case first, tap, swipe }

    /// The longest frame's range: <50, 50-100, 100-200, 200-400 or >=400 ms.
    public enum Bucket: String, CaseIterable, Sendable {
        case under50 = "lt50", to100 = "50_100", to200 = "100_200", to400 = "200_400", over400 = "ge400"
    }

    /// The next turn's leaf as the turn began: ready (made before it), being made (his tap came while it was pictured,
    /// so main may have kept the turn waiting), or neither (the turn pictured its page itself).
    public enum Leaf: String, CaseIterable, Sendable { case ready, making, absent }

    /// Main's time to picture one leaf: <25, 25-50, 50-100 or >=100 ms.
    public enum LeafBucket: String, CaseIterable, Sendable {
        case under25 = "lt25", to50 = "25_50", to100 = "50_100", over100 = "ge100"
    }

    /// What drew a turn that curled or faded: the curl's Metal layer (gatefold#1048), SwiftUI's curl, which draws a curl
    /// that comes before the Metal layer's pipeline is made, or the fade. Until no curl is SwiftUI's, its curl stays.
    public enum Drawn: String, CaseIterable, Sendable { case metal, swiftui, fade }

    /// Why a summary was sent: `batch` turns were in it, the book closed, or he left the app.
    public enum Sent: String, Sendable { case batch, closed, left }

    /// One summary's counts.
    public struct Counts: Sendable, Equatable {
        public private(set) var counts: [Kind: [Bucket: Int]] = [:]
        public private(set) var turns = 0
        /// Turns by their leaf as they began.
        public private(set) var leaves: [Leaf: Int] = [:]
        /// Leaves pictured, by main's time for each: kept or not, with a turn or without.
        public private(set) var leafTimes: [LeafBucket: Int] = [:]
        /// Turns by what drew them; a turn that neither curled nor faded isn't counted here.
        public private(set) var drawers: [Drawn: Int] = [:]
        /// Set only in the summary that holds the install's first curl: true when SwiftUI drew it, before the Metal
        /// pipeline was made. On a fresh install that curl can hold main for 500 to 944 ms while RenderBox prepares
        /// SwiftUI's curl shader (gatefold#1048), so this counts how often a reader's first curl pays it. Nil otherwise.
        public private(set) var firstCurlFellBack: Bool?
        public init() {}
        public func count(_ kind: Kind, _ bucket: Bucket) -> Int { counts[kind]?[bucket] ?? 0 }
        public func count(_ leaf: Leaf) -> Int { leaves[leaf] ?? 0 }
        public func count(_ bucket: LeafBucket) -> Int { leafTimes[bucket] ?? 0 }
        public func count(_ drawn: Drawn) -> Int { drawers[drawn] ?? 0 }
        mutating func add(_ kind: Kind, _ bucket: Bucket, _ leaf: Leaf, _ drawn: Drawn?, firstCurlOfInstall: Bool) {
            counts[kind, default: [:]][bucket, default: 0] += 1
            leaves[leaf, default: 0] += 1
            if let drawn { drawers[drawn, default: 0] += 1 }
            if firstCurlOfInstall, drawn == .metal || drawn == .swiftui { firstCurlFellBack = drawn == .swiftui }
            turns += 1
        }
        mutating func addLeaf(_ bucket: LeafBucket) { leafTimes[bucket, default: 0] += 1 }

        /// The summary's counts by the names the event sends them under, every one present (0 when none): `turns`,
        /// `<kind>_<bucket>` for each turn's longest frame, `leaf_<leaf>`, `leaf_ms_<bucket>` and `drawn_<drawn>`. Counts
        /// only.
        public var fields: [String: Int] {
            var f = ["turns": turns]
            for kind in Kind.allCases {
                for bucket in Bucket.allCases { f["\(kind.rawValue)_\(bucket.rawValue)"] = count(kind, bucket) }
            }
            for leaf in Leaf.allCases { f["leaf_\(leaf.rawValue)"] = count(leaf) }
            for bucket in LeafBucket.allCases { f["leaf_ms_\(bucket.rawValue)"] = count(bucket) }
            for drawn in Drawn.allCases { f["drawn_\(drawn.rawValue)"] = count(drawn) }
            return f
        }
    }

    public static func leafBucket(ms: Int) -> LeafBucket {
        switch ms {
        case ..<25: .under25
        case ..<50: .to50
        case ..<100: .to100
        default: .over100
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

    /// A turn ended, begun by `input` (`tap` or `swipe`), its longest frame `longestMs`, its leaf `leaf` as it began,
    /// drawn by `drawn` (nil: it neither curled nor faded). The first since the open counts as `first`.
    /// `firstCurlOfInstall`: the app has never curled a page on this install before this turn; when the turn curled,
    /// its summary says whether SwiftUI drew it (`Counts.firstCurlFellBack`). Returns the summary to send once it holds
    /// `batch` turns.
    @discardableResult
    public mutating func add(_ input: Kind, longestMs: Int, leaf: Leaf = .absent, drawn: Drawn? = nil,
                             firstCurlOfInstall: Bool = false) -> Counts? {
        let kind: Kind = hadFirst ? input : .first
        hadFirst = true
        counts.add(kind, Self.bucket(ms: longestMs), leaf, drawn, firstCurlOfInstall: firstCurlOfInstall)
        guard counts.turns >= Self.batch else { return nil }
        return take()
    }

    /// A leaf was pictured, taking main `mainMs`. Counted with the turns; it never sends a summary by itself.
    public mutating func addLeaf(mainMs: Int) {
        counts.addLeaf(Self.leafBucket(ms: mainMs))
    }

    /// What is counted and not yet sent, and a fresh start. Empty (`turns` 0) when there is nothing to send.
    public mutating func take() -> Counts {
        defer { counts = Counts() }
        return counts
    }
}

/// The turns' hitches as the system measured them (MetricKit), for counts-only telemetry. Each tap's or swipe's turn is
/// an animation interval on MetricKit's log (`name` in `category`); MetricKit reports, about once a day, how many there
/// were, their total animation time and the hitch time in them. `TurnFrames` sees only the main thread (a display link
/// on main); this sees every late frame the system counted while a turn animated, the render server's and the GPU's too.
/// Nothing about the book, the page or the time.
public struct TurnHitches: Sendable, Equatable {
    public static let category = "turns"
    public static let name = "turn"

    /// Hitch milliseconds per second of turning: under 5, 5 to 10, 10 or more (Apple's bars: good, warning, critical).
    public enum Bucket: String, CaseIterable, Sendable { case under5 = "lt5", to10 = "5_10", over10 = "ge10" }

    /// One signpost's measures in a report, as MetricKit gives them.
    public struct Measured: Sendable, Equatable {
        public var name: String
        public var category: String
        public var turns: Int
        public var hitchMs: Double?
        public var animationMs: Double?
        public init(name: String, category: String, turns: Int, hitchMs: Double?, animationMs: Double?) {
            self.name = name
            self.category = category
            self.turns = turns
            self.hitchMs = hitchMs
            self.animationMs = animationMs
        }
    }

    public var turns: Int
    public var hitchMs: Int
    public var animationMs: Int

    public var msPerSecond: Double { 0 }
    public var bucket: Bucket { .under5 }

    public static func bucket(msPerSecond: Double) -> Bucket { .under5 }

    /// The turn signposts' totals in a report, nil when MetricKit timed none.
    public static func sum(_ measured: [Measured]) -> TurnHitches? { nil }
}

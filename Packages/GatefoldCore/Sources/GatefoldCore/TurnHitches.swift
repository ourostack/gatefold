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

    /// Hitch milliseconds per second of turning.
    public var msPerSecond: Double { animationMs > 0 ? Double(hitchMs) * 1000 / Double(animationMs) : 0 }
    public var bucket: Bucket { Self.bucket(msPerSecond: msPerSecond) }

    public static func bucket(msPerSecond: Double) -> Bucket {
        switch msPerSecond {
        case ..<5: .under5
        case ..<10: .to10
        default: .over10
        }
    }

    /// The turn signposts' totals in a report's entries, nil when MetricKit timed none.
    public static func sum(_ measured: [Measured]) -> TurnHitches? {
        var turns = 0, hitch = 0.0, animation = 0.0
        for m in measured where m.name == name && m.category == category {
            guard let h = m.hitchMs, let a = m.animationMs, a > 0 else { continue }
            turns += m.turns
            hitch += h
            animation += a
        }
        guard turns > 0, animation > 0 else { return nil }
        return TurnHitches(turns: turns, hitchMs: Int(hitch.rounded()), animationMs: Int(animation.rounded()))
    }
}

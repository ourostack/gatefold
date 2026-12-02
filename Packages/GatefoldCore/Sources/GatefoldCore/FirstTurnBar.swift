/// The first turn of a launch judged against the turns after it, by each one's longest frame (`FrameHitches`).
///
/// Relative, not a figure in ms: CI's simulators draw Metal through the Mac's GPU, so their times don't carry over
/// to a device, but the same launch's later turns are drawn the same way. The first turn may be half again as long
/// as the slowest later one, and never less than 100 ms past it, so one frame of a runner's jitter isn't a hold.
/// While each launch's first turn built the curl's Metal pipelines, CI's first turns ran 403 to 917 ms against 134 to
/// 353 ms after.
///
/// Over several cold launches it judges their medians: the median first turn against the median of each launch's
/// slowest later turn. One launch's stray frame then neither fails nor passes it: a single launch failed 1 in 3 on
/// CI's iPad both with the curl drawn ahead and without (probe run 46796136828).
public struct FirstTurnBar: Sendable {
    public struct Launch: Sendable {
        public let first: FrameHitches
        public let later: [FrameHitches]
        public init(first: FrameHitches, later: [FrameHitches]) { self.first = first; self.later = later }
    }

    /// Each launch's first turn's longest frame.
    public let firstsMs: [Double]
    /// Each launch's slowest later turn's longest frame; nil for a launch with no later turn measured.
    public let slowestLatersMs: [Double?]
    private let single: [Double]?

    public init(launches: [Launch]) { self.init(launches, single: nil) }

    /// One launch, judged against the slowest of its later turns.
    public init(first: FrameHitches, later: [FrameHitches]) {
        self.init([Launch(first: first, later: later)], single: later.map(\.longestMs))
    }

    private init(_ launches: [Launch], single: [Double]?) {
        firstsMs = launches.map(\.first.longestMs)
        slowestLatersMs = launches.map { $0.later.map(\.longestMs).max() }
        self.single = single
    }

    /// The median first turn.
    public var firstMs: Double { FirstTurnBar.median(firstsMs) ?? 0 }
    /// The median of each launch's slowest later turn; 0 if any launch has none.
    public var laterMs: Double {
        let laters = slowestLatersMs.compactMap { $0 }
        guard laters.count == slowestLatersMs.count else { return 0 }
        return FirstTurnBar.median(laters) ?? 0
    }

    /// The longest the first turn's longest frame may be; 0 with no later turn to judge it by.
    public var allowedMs: Double {
        let later = laterMs
        guard later > 0 else { return 0 }
        return max(later * 1.5, later + 100)
    }

    public var passes: Bool { allowedMs > 0 && firstMs <= allowedMs }

    public var summary: String {
        func ms(_ v: Double) -> String { String(Int(v.rounded())) }
        if let single {
            return "first turn's longest frame \(ms(firstMs)) ms; later turns' \(single.map(ms).joined(separator: ", ")) ms; "
                + "allowed \(ms(allowedMs)) ms"
        }
        let laters = slowestLatersMs.map { $0.map(ms) ?? "none" }.joined(separator: ", ")
        return "median first turn's longest frame \(ms(firstMs)) ms (\(firstsMs.map(ms).joined(separator: ", "))); "
            + "median slowest later turn's \(ms(laterMs)) ms (\(laters)); allowed \(ms(allowedMs)) ms"
    }

    /// The middle value, or the mean of the middle two; nil for none.
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

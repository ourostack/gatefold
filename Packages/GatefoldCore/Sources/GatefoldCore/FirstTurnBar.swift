/// The first turn of a launch judged against the turns after it, by each one's longest frame (`FrameHitches`).
///
/// Relative, not a figure in ms: CI's simulators draw Metal through the Mac's GPU, so their times don't carry over
/// to a device, but the same launch's later turns are drawn the same way. The first turn may be half again as long
/// as the slowest later one, and never less than 100 ms past it, so one frame of a runner's jitter isn't a hold.
/// While each launch's first turn built the curl's Metal pipelines, CI's first turns ran 403 to 917 ms against 134 to
/// 353 ms after.
public struct FirstTurnBar: Sendable {
    public let firstMs: Double
    public let laterMs: [Double]

    public init(first: FrameHitches, later: [FrameHitches]) {
        firstMs = first.longestMs
        laterMs = later.map(\.longestMs)
    }

    /// The longest the first turn's longest frame may be; 0 with no later turn to judge it by.
    public var allowedMs: Double {
        guard let slowest = laterMs.max() else { return 0 }
        return max(slowest * 1.5, slowest + 100)
    }

    public var passes: Bool { !laterMs.isEmpty && firstMs <= allowedMs }

    public var summary: String {
        func ms(_ v: Double) -> String { String(Int(v.rounded())) }
        return "first turn's longest frame \(ms(firstMs)) ms; later turns' \(laterMs.map(ms).joined(separator: ", ")) ms; "
            + "allowed \(ms(allowedMs)) ms"
    }
}

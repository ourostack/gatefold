/// Every display frame of one swipe of his whose turn waited for Readium (`TurnGate.waitsForReadium`), from the
/// finger down until the turn has finished, and what they showed: the page flat, or the curl's leaf with its edge at
/// a fraction of the page's width. A deferred swipe must never show a leaf that freezes mid-page while it waits, nor
/// one that snaps back as though the swipe failed: no leaf lifts until the turn goes, and then it runs to the far side.
/// Kept by the app in UI tests (`reader.deferredSwipe`).
public struct DeferredSwipeFrames: Sendable, Equatable {
    public enum Frame: Sendable, Equatable {
        case flat
        /// The leaf's edge, as a fraction of the page's width from its near edge.
        case leaf(Double)
        /// The finger lifted, or the waiting turn went.
        case lift, turn
        /// The curl's landing finished with the turn complete: its animation ended with the leaf at the far side,
        /// whether or not the display drew that last frame.
        case landed
    }

    /// Frames the leaf may rest mid-page before it counts as frozen: a tap's turn lifts the corner up and in, then
    /// sweeps, and may rest a frame or two between (`animatedTurn`); 6 is 0.1 s at 60 Hz.
    public static let standLimit = 6

    public let forward: Bool
    public private(set) var frames: [Frame] = []

    public init(forward: Bool) { self.forward = forward }

    public mutating func add(_ frame: Frame) { frames.append(frame) }

    private var turnAt: Int? { frames.firstIndex(of: .turn) }
    /// The leaf's edges once the turn went, in order.
    private var turnLeaf: [Double] {
        guard let at = turnAt else { return [] }
        return frames[at...].compactMap { if case .leaf(let x) = $0 { x } else { nil } }
    }

    /// Leaf frames before the turn went: a leaf lifted while the turn waited.
    public var leafBeforeTurn: Int {
        frames[..<(turnAt ?? frames.endIndex)].filter { if case .leaf = $0 { true } else { false } }.count
    }

    /// The longest run of frames the leaf stood still mid-page once the turn went: each frame the same as the one
    /// before, with the edge neither at the page's edge it lifts from nor past the far side.
    public var longestStand: Int {
        var longest = 0, run = 0
        let leaf = turnLeaf
        for (before, now) in zip(leaf, leaf.dropFirst()) {
            run = abs(now - before) < 0.001 && now > 0.05 && now < 0.95 ? run + 1 : 0
            longest = max(longest, run)
        }
        return longest
    }

    /// Frames the leaf moved back against the turn: toward the edge it lifted from.
    public var framesBack: Int {
        let leaf = turnLeaf
        return zip(leaf, leaf.dropFirst()).filter { forward ? $1 > $0 + 0.001 : $1 < $0 - 0.001 }.count
    }

    /// The turn finished rather than snapping back: the leaf's last frame reached the far side, or the curl landed
    /// after the turn went. On a starved display the last frame drawn can be mid-page with the landing done after it.
    public var finished: Bool {
        guard let at = turnAt, let last = turnLeaf.last else { return false }
        return frames[at...].contains(.landed) || (forward ? last <= 0.05 : last >= 0.95)
    }

    /// No leaf while the turn waited, and once it went a leaf that never stood mid-page past `standLimit`, never went back and finished.
    public var whole: Bool { leafBeforeTurn == 0 && longestStand <= Self.standLimit && framesBack == 0 && finished }

    /// The frames, run-length: "flat 40, lift, flat 12, turn, leaf 0.97→0.01 18, flat 3".
    public var sequence: String {
        var parts: [String] = []
        var i = frames.startIndex
        while i < frames.endIndex {
            switch frames[i] {
            case .lift: parts.append("lift"); i += 1
            case .turn: parts.append("turn"); i += 1
            case .landed: parts.append("landed"); i += 1
            case .flat:
                var j = i
                while j < frames.endIndex, frames[j] == .flat { j += 1 }
                parts.append("flat \(j - i)"); i = j
            case .leaf(let first):
                var j = i, last = first
                while j < frames.endIndex, case .leaf(let x) = frames[j] { last = x; j += 1 }
                parts.append("leaf \(Self.two(first))→\(Self.two(last)) \(j - i)"); i = j
            }
        }
        return parts.joined(separator: ", ")
    }

    private static func two(_ x: Double) -> String {
        let hundredths = Int((x * 100).rounded())
        let sign = hundredths < 0 ? "-" : ""
        let a = abs(hundredths)
        return "\(sign)\(a / 100).\(a % 100 < 10 ? "0" : "")\(a % 100)"
    }
}

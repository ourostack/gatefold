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
    }

    /// Frames a leaf may stand still mid-page before it counts as frozen (a frame or two of a hitch is not).
    public static let standLimit = 0

    public let forward: Bool
    public private(set) var frames: [Frame] = []

    public init(forward: Bool) { self.forward = forward }

    public mutating func add(_ frame: Frame) {}

    /// Leaf frames before the turn went: a leaf lifted while the turn waited.
    public var leafBeforeTurn: Int { 0 }
    /// The longest run of frames the leaf stood still mid-page once the turn went.
    public var longestStand: Int { 0 }
    /// Frames the leaf moved back against the turn.
    public var framesBack: Int { 0 }
    /// The leaf's last frame reached the far side: the turn finished rather than snapping back.
    public var finished: Bool { false }
    public var whole: Bool { false }
    /// The frames, run-length: "flat 40, lift, flat 12, turn, leaf 0.97→0.01 18, flat 3".
    public var sequence: String { "" }
}

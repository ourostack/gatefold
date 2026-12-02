/// The times the app's main thread was held: it drew no frame for more than `overMs`. A clock that should count only
/// the time main was answering takes away the time held inside it: an animation's age in the UI tests' idle guard
/// (gatefold#885), and a stalled load's wait (gatefold#858). Times are ms on one clock the caller picks.
public struct MainHolds: Sendable {
    /// A gap between frames longer than this is main held. Why 1 s: frames come at least 4 a second while followed,
    /// so a 1 s gap is several missed in a row, not one slow frame.
    public static var overMs: Int { 1_000 }
    /// Kept: a clock asks only about its own recent span.
    private static var kept: Int { 32 }
    private var holds: [Span] = []

    public struct Span: Equatable, Sendable {
        public var fromMs: Int
        public var toMs: Int
        public init(fromMs: Int, toMs: Int) { self.fromMs = fromMs; self.toMs = toMs }
    }

    public init() {}

    /// Main drew no frame from `fromMs` to `toMs`. Kept when longer than `overMs`.
    public mutating func held(fromMs: Int, toMs: Int) {
        guard toMs - fromMs > Self.overMs else { return }
        holds.append(Span(fromMs: fromMs, toMs: toMs))
        if holds.count > Self.kept { holds.removeFirst(holds.count - Self.kept) }
    }

    /// How long main was held between `fromMs` and `toMs`, each moment counted once: a hold told twice, or told as it
    /// ran on and again once it ended, counts once. `also`: spans the caller knows were held too.
    public func heldMs(fromMs: Int, toMs: Int, also: [Span] = []) -> Int {
        let inside = (holds + also).map { Span(fromMs: max($0.fromMs, fromMs), toMs: min($0.toMs, toMs)) }
            .filter { $0.toMs > $0.fromMs }.sorted { $0.fromMs < $1.fromMs }
        var total = 0, reached = Int.min
        for span in inside {
            let from = max(span.fromMs, reached)
            if span.toMs > from { total += span.toMs - from }
            reached = max(reached, span.toMs)
        }
        return total
    }
}

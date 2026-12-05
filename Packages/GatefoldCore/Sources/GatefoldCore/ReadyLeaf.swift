/// The next turn's leaf picture, made once the page has landed and settled, so the turn's first frame doesn't wait for
/// it: taken at the turn's start, it held main 21 to 67 ms in each of CI's iPad turns, inside the turn's frames (probe
/// run 47498499264). It is kept with the key of the page it shows (the place, the size, the scroll and the page's own
/// changes), handed to a turn only on that same page, and dropped on anything that can change the page.
public struct ReadyLeaf<Picture> {
    /// Why a ready leaf was let go before a turn took it.
    public enum Drop: String, CaseIterable, Sendable {
        /// A turn began that didn't take it (a slide, a swing, a jump).
        case turn
        /// The page said its content changed: a picture or a font that loaded late, a script, a highlight drawn.
        case pageChanged = "page changed"
        /// Highlights or an underline came or went, his or synced from another device.
        case highlights
        /// The page moved, was laid out again or restyled: its key no longer matches.
        case moved
        /// iOS warned the app it is short of memory: a leaf is a whole screen's pixels (about 20 MB on a 13-inch iPad).
        case memory
        /// He left the app.
        case background
        /// The reader closed.
        case closed
    }

    public struct Counts: Equatable, Sendable {
        /// Turns that took a ready leaf.
        public var ready = 0
        /// Turns that took their own picture: none was ready, or the one kept was made on another page.
        public var taken = 0
        /// Of those, turns whose leaf on hand was made on another page.
        public var stale = 0
        /// Leaves made and kept.
        public var kept = 0
        /// Leaves let go before a turn, by why.
        public var dropped: [Drop: Int] = [:]
        public init() {}
    }

    public private(set) var picture: Picture?
    public private(set) var key: String?
    public private(set) var counts = Counts()

    public init() {}

    /// True when a leaf is kept for the page `key`.
    public func holds(key: String?) -> Bool { picture != nil && key != nil && self.key == key }

    /// Keeps `picture`, made on the page `key`, in place of any before it.
    public mutating func keep(_ picture: Picture, key: String) {
        self.picture = picture
        self.key = key
        counts.kept += 1
    }

    /// The leaf for a turn starting on the page `key` (nil: the page can't be keyed, as while a reflow lays out), or nil
    /// when none was made on that page. Either way none is kept after: a leaf serves one turn.
    public mutating func take(key: String?) -> Picture? {
        defer { picture = nil; self.key = nil }
        guard let picture, let key, key == self.key else {
            if picture != nil { counts.stale += 1 }
            counts.taken += 1
            return nil
        }
        counts.ready += 1
        return picture
    }

    /// Lets the kept leaf go, if there is one, counted by `why`.
    public mutating func drop(_ why: Drop) {
        guard picture != nil else { return }
        picture = nil
        key = nil
        counts.dropped[why, default: 0] += 1
    }

    /// "ready R taken T stale S kept K dropped D (why n, ...)": a UI test's tally mark and the log's.
    public var line: String {
        let dropped = counts.dropped.values.reduce(0, +)
        let whys = Drop.allCases.compactMap { why in counts.dropped[why].map { "\(why.rawValue) \($0)" } }.joined(separator: ", ")
        return "ready \(counts.ready) taken \(counts.taken) stale \(counts.stale) kept \(counts.kept) dropped \(dropped)"
            + (whys.isEmpty ? "" : " (\(whys))")
    }
}

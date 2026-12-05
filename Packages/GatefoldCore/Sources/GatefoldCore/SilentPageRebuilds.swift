/// Which places the page has been built again at because it stopped answering (gatefold#1037), so a page that is only
/// slow (a long chapter on an old iPad under load) isn't built again and again: it misses its deadline again on the
/// page built for it. Once per place; a second miss there falls back to the watchdog, and is counted.
public struct SilentPageRebuilds: Sendable {
    private var rebuilt: Set<String> = []

    public init() {}

    /// Misses that were refused a rebuild, all told.
    public private(set) var refused = 0

    /// Whether a missed reply at `place` may build the page again: true the first time at it, false (counted in
    /// `refused`) after.
    public mutating func mayRebuild(at place: String) -> Bool {
        if rebuilt.insert(place).inserted { return true }
        refused += 1
        return false
    }

    /// A reflow at `place` settled: the page there answers, so a later miss there, hours on, may build it again.
    public mutating func settled(at place: String) { rebuilt.remove(place) }
}

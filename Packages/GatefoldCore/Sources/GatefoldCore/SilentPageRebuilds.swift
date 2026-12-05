/// Which places the page has been built again at because it stopped answering (gatefold#1037), so a page that is only
/// slow (a long chapter on an old iPad under load) isn't built again and again. Red: every miss may rebuild.
public struct SilentPageRebuilds: Sendable {
    public init() {}

    /// Misses that were refused a rebuild, all told.
    public private(set) var refused = 0

    public mutating func mayRebuild(at place: String) -> Bool { true }
}

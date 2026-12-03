/// The reader's last pictures of the page and main's time in each, so one whose pixels are kept can be counted as used
/// (`PictureCost.markUsed`). Pictures are held weakly and matched by identity: matched by `ObjectIdentifier`, a freed
/// picture's entry matched a new picture at the same address.
public struct RecentPictures<Picture: AnyObject> {
    private struct Entry {
        weak var picture: Picture?
        let mainMs: Double
    }

    private let limit: Int
    private var entries: [Entry] = []

    public init(limit: Int) {
        self.limit = limit
    }

    /// Pictures still alive in the list.
    public var live: Int { entries.filter { $0.picture != nil }.count }

    public mutating func add(_ picture: Picture, mainMs: Double) {
        entries.removeAll { $0.picture == nil }
        entries.append(Entry(picture: picture, mainMs: mainMs))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    /// `picture`'s main time, once; nil if it isn't one of the last pictures.
    public mutating func take(_ picture: Picture) -> Double? {
        guard let i = entries.firstIndex(where: { $0.picture === picture }) else { return nil }
        return entries.remove(at: i).mainMs
    }
}

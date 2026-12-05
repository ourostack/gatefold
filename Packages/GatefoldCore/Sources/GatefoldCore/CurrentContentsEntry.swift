/// Which contents entry the reader is in: the one whose anchor is above the first line on screen, else the file's own
/// entry, else the chapter by progression.
///
/// The model keeps the answer and works it out again only when the place, the anchor or the contents change. Before,
/// every Contents row asked for it, and each answer filtered the whole contents, normalizing each link's URL: a render
/// was O(n²), up to 176 ms of main in each Contents open on the iPad (profile run 47472578113). Each entry's file is
/// normalized once here, when the contents are read.
public struct CurrentContentsEntry: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let id: Int
        /// The entry's file, normalized (`ContentsIndex.sameResource`'s rule): no fragment, no leading slash, unescaped.
        let resource: String
        public let fragment: String?
        public let level: Int

        /// `href`: the entry's link without its fragment; `fragment`: the link's own fragment, if it has one.
        public init(id: Int, href: String, fragment: String?, level: Int) {
            self.id = id
            resource = ContentsIndex.normalize(href)
            self.fragment = fragment
            self.level = level
        }
    }

    public let entries: [Entry]
    private let chapterIDs: [Int]

    public init(entries: [Entry]) {
        self.entries = entries
        chapterIDs = entries.filter { $0.level == 0 }.map(\.id)
    }

    /// `href`: the page's file; `fragment`: the contents anchor above the first line on screen; `chapter`: the index
    /// of the chapter the page is in by progression (`ChapterMap.chapterIndex(at:)`), asked only when neither of the
    /// first two names an entry.
    public func id(href: String?, fragment: String?, chapter: () -> Int?) -> Int? {
        if let href {
            let resource = ContentsIndex.normalize(href)
            let here = entries.filter { $0.resource == resource }
            if let fragment, let hit = here.last(where: { $0.fragment == fragment }) { return hit.id }
            if let whole = here.first(where: { $0.fragment == nil }) { return whole.id }
        }
        guard let i = chapter(), i >= 0, i < chapterIDs.count else { return nil }
        return chapterIDs[i]
    }
}

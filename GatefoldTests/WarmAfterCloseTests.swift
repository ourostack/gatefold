import Testing
@testable import Gatefold

/// The books that wait open behind the shelf, after a book closes onto it.
@MainActor struct WarmAfterCloseTests {
    static let shelf = ["pride", "moby", "frankenstein", "emma"]

    /// While the closed book zooms back onto its cover, no book opens behind the shelf: each is a reader's setup on main
    /// and a page load, and the closed book's chapter beside and the next book's each a new page process. They started
    /// 0.4 s and 2.0 to 2.4 s after the close's tap, inside the close's longest frames (414 ms at 2.18 s, 199 ms at
    /// 1.42 s; probe run 47961571131).
    @Test func noBookOpensBehindTheShelfWhileTheClosedBookZoomsBackOntoIt() {
        let leaving = RootView.warmKeys(onboarded: true, readerUp: false, opening: false, askedFor: nil, leaving: true, off: false,
                                        readingNow: Self.shelf)
        #expect(leaving.isEmpty, "books opened behind the shelf while the closed book zoomed back onto it: \(leaving)")
        let after = RootView.warmKeys(onboarded: true, readerUp: false, opening: false, askedFor: nil, leaving: false, off: false,
                                      readingNow: Self.shelf)
        #expect(after == ["pride", "moby", "frankenstein"], "once the zoom is over, Reading Now's first three open behind the shelf")
    }
}

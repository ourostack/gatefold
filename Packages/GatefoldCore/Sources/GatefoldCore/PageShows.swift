/// What the open book's page shows him, read off the screen as it is now: its words, Readium's loading
/// spinner, or neither (a bare page, gatefold#38). For UI tests that judge a jump's veil let go mid-load
/// (`reader.screen`).
///
/// The words probe (`reader.visibleText`) can't judge it: it is written once the page's location report
/// comes in and its words have been read, which on a starved runner came 0.76 s after Readium showed the
/// page and stopped its spinner (probe run 46245496638). A look in that gap found no words and no spinner
/// on a page that showed its words (run 46236533019, `samples=17 bare=1`).
public enum PageShows: String, Sendable {
    case words, spinner, bare

    /// One web view of the open book.
    public struct WebPage: Sendable {
        /// Any part of it is inside the page's bounds.
        public var inView: Bool
        /// Readium has shown it: it and every view above it are unhidden and opaque. Readium keeps a
        /// spread's page transparent while it loads, and shows it once its page is in place.
        public var shown: Bool
        public init(inView: Bool, shown: Bool) {
            self.inView = inView
            self.shown = shown
        }
    }

    /// `pages`: the open book's web views. `spinner`: Readium's spinner turns in view.
    public static func judge(pages: [WebPage], spinner: Bool) -> PageShows {
        if pages.contains(where: { $0.inView && $0.shown }) { return .words }
        return spinner ? .spinner : .bare
    }
}

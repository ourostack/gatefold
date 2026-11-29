import Testing
@testable import GatefoldCore

struct PageShowsTests {
    @Test func aShownPageShowsItsWordsBeforeTheyAreReported() {
        // Readium has shown the page and stopped its spinner; its words aren't reported yet.
        let shows = PageShows.judge(pages: [.init(inView: true, shown: true)], spinner: false)
        #expect(shows == .words, "a page that shows its words was judged \(shows)")
    }

    @Test func aPageStillLoadingShowsTheSpinner() {
        let shows = PageShows.judge(pages: [.init(inView: true, shown: false)], spinner: true)
        #expect(shows == .spinner)
    }

    @Test func aHiddenPageWithNoSpinnerIsBare() {
        let shows = PageShows.judge(pages: [.init(inView: true, shown: false)], spinner: false)
        #expect(shows == .bare)
    }

    @Test func aShownPageOutOfViewShowsNothing() {
        // The spread beside this one, laid out but off the screen.
        let shows = PageShows.judge(pages: [.init(inView: false, shown: true), .init(inView: true, shown: false)], spinner: false)
        #expect(shows == .bare)
    }

    @Test func wordsInViewCountOverASpinner() {
        let shows = PageShows.judge(pages: [.init(inView: true, shown: true)], spinner: true)
        #expect(shows == .words)
    }
}

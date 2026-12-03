import Testing
@testable import GatefoldCore

/// The open's reveal took up to 17 pictures of the page to judge whether it had painted: 10.3 s of main on
/// ipad-place-rest, 5 waits of 1 s or more (verify run 47050233026, gatefold#850). The page now says itself when it is
/// ready; every visible web view is asked at once, and the wait is one.
struct PageReadyTests {
    private func answer(_ href: String, settled: Bool = true) -> PageReady.Answer {
        PageReady.Answer(href: href, frames: 2, settled: settled)
    }

    @Test func readyOnlyWhenEveryVisiblePageSaysSo() {
        let asked = ["book/a.html", "book/a.html"]
        #expect(PageReady.judge(asked: asked, answers: [answer("book/a.html"), answer("book/a.html")], timedOut: false) == .ready)
        #expect(PageReady.judge(asked: [], answers: [], timedOut: false) == .fallback("no page in view"))
    }

    @Test func aPageReplacedWhileItWasAskedIsStale() {
        let asked = ["book/a.html", "book/b.html"]
        #expect(PageReady.judge(asked: asked, answers: [answer("book/a.html"), answer("book/c.html")], timedOut: false)
                == .fallback("stale: page 2 is book/c.html, asked of book/b.html"))
        #expect(PageReady.judge(asked: asked, answers: [answer("book/a.html"), nil], timedOut: false)
                == .fallback("stale: page 2 gave no answer"))
    }

    @Test func noAnswerByTheDeadlineFallsBack() {
        #expect(PageReady.judge(asked: ["book/a.html"], answers: [nil], timedOut: true) == .fallback("no answer in time"))
    }

    @Test func aPageStillResizingAtTheCapFallsBack() {
        #expect(PageReady.judge(asked: ["book/a.html"], answers: [answer("book/a.html", settled: false)], timedOut: false)
                == .fallback("page 1 still resizing at the cap"))
    }
}

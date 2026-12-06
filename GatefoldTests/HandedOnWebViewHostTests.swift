import ReadiumNavigator
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// A closing book hands its page's web view on to the next book's first spread (Readium's
/// `EPUBNavigatorViewController.handsOnWebViewWhenRemoved`), its page process already through its first page: on CI
/// every open after the first waited 3 to 6 s for a new page process, and with the hand-off a later open's page showed
/// in a median 88 ms rather than 5259 ms (gatefold#1084).
@MainActor @Suite(.serialized) struct HandedOnWebViewHostTests {
    private static func webViews(in view: UIView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }

    @Test(.timeLimit(.minutes(5)), .noPageCount) func theNextBookOpensInTheClosedBooksWebView() async throws {
        let first = try await LastResortHostTests.rig("handed-on-first")
        // Its first spread took any web view kept before it.
        try #require(!EPUBNavigatorViewController.hasWarmWebView, "a web view was kept while a book was open")
        let its = Self.webViews(in: first.host.navigator.view)
        try #require(!its.isEmpty, "the first book's page has a web view")

        first.model.close()
        first.window.isHidden = true
        #expect(EPUBNavigatorViewController.hasWarmWebView, "the closed book kept no web view for the next")

        let next = try await LastResortHostTests.rig("handed-on-next")
        defer { next.model.close(); next.window.isHidden = true }
        #expect(next.host.navigator.firstSpreadWebView == .handedOn,
                "the next book's first spread's web view came \(String(describing: next.host.navigator.firstSpreadWebView))")
        let nextWebViews = Self.webViews(in: next.host.navigator.view)
        #expect(nextWebViews.contains { web in its.contains { $0 === web } },
                "the next book's page isn't in a web view the closed book had")
    }
}

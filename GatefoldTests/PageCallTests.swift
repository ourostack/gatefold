import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// A script that waits on its page (a frame, a timer) is asked with a deadline of the app's own (`PageCall`). A page out
/// of every window has its process suspended by WebKit: its frames and timers stop, and a call awaiting it never
/// answers. A reader's task that awaited the page's hit map that way, as its book closed, held the reader, its
/// navigator and the web view handed on to the next book for good (NavigatorReleaseTests, run 47645117846).
@MainActor
@Suite(.serialized)
struct PageCallTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var finished = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    }

    private func until(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func page() async throws -> (WKWebView, Loaded) {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let loaded = Loaded()
        web.navigationDelegate = loaded
        web.loadHTMLString("<html><body>page</body></html>", baseURL: nil)
        await until(10) { loaded.finished }
        try #require(loaded.finished, "the page loaded")
        return (web, loaded)
    }

    @Test func aCallGivesThePagesAnswer() async throws {
        let (web, loaded) = try await page()
        defer { withExtendedLifetime(loaded) {} }
        let answer = await PageCall.ask(web, "return 'yes';", within: .seconds(5)) { $0 as? String }
        #expect(answer == "yes")
    }

    /// A page that never answers: the call gives up at its deadline, and holds nothing of the page after.
    @Test func aCallThePageNeverAnswersEndsAtItsDeadlineHoldingNothing() async throws {
        weak var gone: WKWebView?
        var started = Date()
        var answer: String?
        do {
            let (web, loaded) = try await page()
            gone = web
            started = Date()
            answer = await PageCall.ask(web, "await new Promise(() => {}); return 'never';", within: .milliseconds(300)) {
                $0 as? String
            }
            withExtendedLifetime(loaded) {}
        }
        let took = Date().timeIntervalSince(started)
        #expect(answer == nil)
        #expect(took < 3, "the call ended \(took) s after it was asked")
        await until(10) { gone == nil }
        #expect(gone == nil, "the web view outlived its unanswered call")
    }
}

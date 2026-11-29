import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// WebKit's first layout of a chapter in columns can leave a table row a line too tall: on CI's folded Duo the title
/// page's "London / George Allen." row was 95 points for 62 on 19 of 20 searches (probe run 46263127158). The next
/// change to the body (Readium's first mark) laid the chapter out again, the row shrank, and every word after it
/// moved back, a search's match a page back after it had landed. So the page script lays the chapter out again once,
/// with an empty element added to the body and taken away, before it reads the page; and again only once Readium's
/// settings or the page's size have changed.
@MainActor
@Suite(.serialized)
struct LayoutSettleTests {
    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=300, height=200, initial-scale=1, maximum-scale=1, user-scalable=no">
    <style>
    :root { height: 100vh; column-width: 100vw; column-gap: 0; column-fill: auto; overflow: hidden; }
    body { margin: 0; padding: 0 12px; font: 20px/24px Menlo, monospace; }
    </style></head><body><p>\((0..<200).map { "word\($0)" }.joined(separator: " "))</p></body></html>
    """

    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    private func eval(_ web: WKWebView, _ js: String) async -> Any? {
        try? await web.evaluateJavaScript(js)
    }

    /// How many elements were added to the body and taken away since the last count, as the page script's reads did.
    private static let nudges = """
    (function () {
      const n = window.__nudges || 0; window.__nudges = 0; return n;
    })()
    """

    private static let watch = """
    (function () {
      window.__nudges = 0;
      new MutationObserver(function (records) {
        records.forEach(function (r) { if (r.target === document.body) { window.__nudges += r.addedNodes.length; } });
      }).observe(document.body, { childList: true });
      return true;
    })()
    """

    @Test func theChapterIsLaidOutAgainOnceBeforeItIsReadAndOnceMoreAfterASettingChanges() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 200, width: 300, height: 200)
        let web = WKWebView(frame: window.bounds)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.addSubview(web)
        window.isHidden = false
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(Self.page, baseURL: nil)
        }
        _ = await eval(web, Self.watch)
        _ = await eval(web, ReaderJS.install)

        _ = await eval(web, ReaderJS.pageRange)
        // Mutation records arrive after the script that made them returns.
        let first = await eval(web, Self.nudges) as? Int
        #expect(first == 1, "the first read didn't lay the chapter out again (\(first ?? -1) elements added)")
        #expect(await eval(web, "document.body.children.length") as? Int == 1, "the element added to lay it out again was left in the page")

        _ = await eval(web, ReaderJS.pageRange)
        _ = await eval(web, ReaderJS.visibleText)
        let again = await eval(web, Self.nudges) as? Int
        #expect(again == 0, "reads of a chapter already laid out again laid it out again (\(again ?? -1) elements added)")

        // Readium's settings are on the root's style: a change lays the chapter out from the start.
        _ = await eval(web, "document.documentElement.style.setProperty('--USER__fontSize', '120%'); true")
        _ = await eval(web, ReaderJS.pageRange)
        let changed = await eval(web, Self.nudges) as? Int
        #expect(changed == 1, "a read after Readium's settings changed didn't lay the chapter out again (\(changed ?? -1) elements added)")

        window.isHidden = true
    }
}

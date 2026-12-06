import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The count's second look at the chapter in view waits for the page to settle (`ReaderJS.layoutSettles`), not a fixed
/// 200 ms: until its fonts have loaded and its width is the same across a layout pass, at most its cap, so a page that
/// never settles can't hang the count. Each wait says why it ended: "still", "resize", "fonts" or "cap".
@MainActor
@Suite(.serialized)
struct PageSettlesTests {
    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=300, height=200, initial-scale=1, maximum-scale=1, user-scalable=no">
    <style>
    :root { height: 100vh; column-width: 100vw; column-gap: 0; column-fill: auto; overflow: hidden; }
    body { margin: 0; padding: 0 12px; font: 20px/24px Menlo, monospace; }
    </style></head><body><p id="words">\((0..<200).map { "word\($0)" }.joined(separator: " "))</p></body></html>
    """

    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    private static func loaded() async throws -> (UIWindow, WKWebView) {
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
        return (window, web)
    }

    private static func settles(_ web: WKWebView, capMs: Int) async -> (reason: String, ms: Int)? {
        guard let answer = (try? await web.callAsyncJavaScript(ReaderJS.layoutSettles, arguments: ["ms": capMs], contentWorld: .page)) as? String
        else { return nil }
        let parts = answer.split(separator: " ")
        guard parts.count == 2, let ms = Int(parts[1]) else { return nil }
        return (String(parts[0]), ms)
    }

    @Test func aStillPageSettlesAtOnce() async throws {
        let (window, web) = try await Self.loaded()
        defer { window.isHidden = true }
        let settled = await Self.settles(web, capMs: 1000)
        #expect(settled?.reason == "still", "a page laid out and still: \(String(describing: settled))")
        #expect((settled?.ms ?? .max) < 1000, "a still page waited out the cap: \(String(describing: settled))")
    }

    @Test func aPageThatGrowsSettlesOnceItStopsGrowing() async throws {
        let (window, web) = try await Self.loaded()
        defer { window.isHidden = true }
        // The chapter grows for 5 frames, a paragraph each, then stops: its width changes, then holds.
        _ = try? await web.evaluateJavaScript("""
        (function () { let n = 0; const grow = () => { if (n++ >= 5) return;
          const p = document.createElement('p'); p.textContent = document.getElementById('words').textContent;
          document.body.appendChild(p); requestAnimationFrame(grow); }; requestAnimationFrame(grow); return true; })()
        """)
        let settled = await Self.settles(web, capMs: 3000)
        let widths = (try? await web.evaluateJavaScript("[document.body.children.length, document.scrollingElement.scrollWidth]")) as? [Int]
        #expect(settled?.reason == "resize", "a page that grew then stopped: \(String(describing: settled)), [paragraphs, width] \(widths ?? [])")
        #expect(widths?.first == 6, "it settled before the page stopped growing: [paragraphs, width] \(widths ?? [])")
    }

    @Test func aPageThatNeverSettlesEndsAtTheCap() async throws {
        let (window, web) = try await Self.loaded()
        defer { window.isHidden = true }
        // A paragraph every frame, for good: the width never holds across a layout pass.
        _ = try? await web.evaluateJavaScript("""
        (function () { const grow = () => {
          const p = document.createElement('p'); p.textContent = document.getElementById('words').textContent;
          document.body.appendChild(p); requestAnimationFrame(grow); }; requestAnimationFrame(grow); return true; })()
        """)
        let settled = await Self.settles(web, capMs: 300)
        #expect(settled?.reason == "cap", "a page that never settles: \(String(describing: settled))")
        #expect((settled?.ms ?? 0) >= 290 && (settled?.ms ?? .max) < 2000, "it didn't end at its cap of 300 ms: \(String(describing: settled))")
    }
}

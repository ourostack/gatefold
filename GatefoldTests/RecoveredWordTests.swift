import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// A dropped press's recovered word (`ReaderJS.selectWord`) against the press's own click. WebKit sends a press it
/// didn't take as a tap: mousedown, mouseup and click on the page 10-42 ms after the reader selected the word (probe run
/// 47177731474, 4 of 4 launches), and that mousedown cleared the word and took its menu (verify runs 47133262800 and
/// 47158880860). Only a dropped press's own click is kept off, and only at the press's point.
@MainActor
@Suite(.serialized)
struct RecoveredWordTests {
    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=300, height=200, initial-scale=1">
    <style>body { margin: 0; padding: 12px; font: 20px/24px Menlo, monospace; }</style></head>
    <body><p>It is a truth universally acknowledged, that a single man in possession of a good fortune.</p></body></html>
    """

    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    private func loadedPage() async throws -> (UIWindow, WKWebView) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 200, width: 300, height: 200)
        let web = WKWebView(frame: window.bounds)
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

    /// How old the recovered word is, in ms, when WebKit's own click for its press comes: 10-42 ms in probe run
    /// 47177731474. The test sets it (`age`), so the runner's speed never decides whether a click is in the window.
    private static let ownClickAge = 30

    /// A mousedown at the press's point, as WebKit's tap sends it: whether the page let it go ahead (not
    /// default-prevented), and what is selected after. With `age`, the recovered word is made exactly `age` ms old in
    /// the same script, just before the mousedown, however long the runner took to get there.
    private func mousedown(_ web: WKWebView, _ x: Int, _ y: Int, age: Int? = nil) async -> String {
        let pin = age.map { "if (window.gatefoldRecoveredClick) window.gatefoldRecoveredClick.at = performance.now() - \($0);" } ?? ""
        return (try? await web.evaluateJavaScript("""
        (function () {
          \(pin)
          const e = new MouseEvent("mousedown", { bubbles: true, cancelable: true, clientX: \(x), clientY: \(y) });
          const went = document.elementFromPoint(\(x), \(y)).dispatchEvent(e);
          return (went ? "went" : "kept") + " " + String(window.getSelection());
        })()
        """) as? String) ?? "nil"
    }

    @Test func thePresssOwnClickLeavesItsWordSelected() async throws {
        let (window, web) = try await loadedPage()
        defer { window.isHidden = true }
        let json = try #require(try await web.evaluateJavaScript(ReaderJS.selectWord(x: 40, y: 24, clickToCome: true)) as? String)
        #expect(json.contains(#""w":"#), "a word under the press: \(json)")
        let word = try #require(try await web.evaluateJavaScript("String(window.getSelection())") as? String)
        #expect(!word.isEmpty)

        // The press's own click, just after and at its point: kept off the word.
        let own = await mousedown(web, 40 + 12, 24 - 12, age: Self.ownClickAge)
        #expect(own == "kept \(word)")
        // Once only: the next mousedown is his.
        #expect(await mousedown(web, 40, 24).hasPrefix("went"))
    }

    @Test func aMousedownPastTheWindowIsHis() async throws {
        let (window, web) = try await loadedPage()
        defer { window.isHidden = true }
        _ = try await web.evaluateJavaScript(ReaderJS.selectWord(x: 40, y: 24, clickToCome: true))
        // The recovery 1 ms older than the window the press's own click comes in.
        let late = await mousedown(web, 40, 24, age: Int(RecoveredPress.ownClickWindow * 1000) + 1)
        #expect(late.hasPrefix("went"), "\(late)")
    }

    @Test func aMousedownAwayFromThePressIsHis() async throws {
        let (window, web) = try await loadedPage()
        defer { window.isHidden = true }
        _ = try await web.evaluateJavaScript(ReaderJS.selectWord(x: 40, y: 24, clickToCome: true))
        let away = 40 + Int(RecoveredPress.ownClickRadius) + 1
        // Inside the window, so only the distance lets it go ahead.
        let far = await mousedown(web, away, 24, age: Self.ownClickAge)
        #expect(far.hasPrefix("went"), "\(far)")
    }

    /// A late press's menu comes 1.5 s after its lift: its own click came and went long before.
    @Test func aLatePresssWordTakesNoClickAsItsOwn() async throws {
        let (window, web) = try await loadedPage()
        defer { window.isHidden = true }
        _ = try await web.evaluateJavaScript(ReaderJS.selectWord(x: 40, y: 24, clickToCome: false))
        let click = await mousedown(web, 40, 24, age: Self.ownClickAge)
        #expect(click.hasPrefix("went"), "\(click)")
    }
}

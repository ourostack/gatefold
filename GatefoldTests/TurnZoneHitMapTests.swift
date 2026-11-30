import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The turn-zone catch trusts a page's hit map to know every link and highlight a finger in a turn zone must still
/// reach; a box missing from a map that is trusted is a dead tap, neither the link's nor a turn.
@MainActor
@Suite(.serialized)
struct TurnZoneHitMapTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    /// A 400 x 200 page in its own window.
    private func load(_ body: String) async throws -> (UIWindow, WKWebView) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 200, width: 400, height: 200)
        let web = WKWebView(frame: window.bounds)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        window.addSubview(web)
        window.isHidden = false
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString("""
            <!doctype html><html><head><meta name="viewport" content="width=400, initial-scale=1">
            <style>body { margin: 0; font: 14px/18px Menlo, monospace; }</style></head><body>\(body)</body></html>
            """, baseURL: nil)
        }
        return (window, web)
    }

    /// Loads another page into a web view `load` made, as Readium does with a web view it reuses.
    private func loadAgain(_ web: WKWebView, _ body: String) async throws {
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString("""
            <!doctype html><html><head><meta name="viewport" content="width=400, initial-scale=1">
            <style>body { margin: 0; font: 14px/18px Menlo, monospace; }</style></head><body>\(body)</body></html>
            """, baseURL: nil)
        }
        withExtendedLifetime(loaded) {}
    }

    /// A fixed-layout page is an iframe in Readium's wrapper page, and a script run in the wrapper sees none of its
    /// links: no map, so the page keeps every tap.
    @Test func aPageInAFrameHasNoMap() async throws {
        let (window, _) = try await load("""
        <iframe style="border: 0; width: 400px; height: 200px" srcdoc="<a href='#there' style='position: absolute; left: 350px; top: 20px'>link</a>"></iframe>
        """)
        defer { window.isHidden = true }
        let map = await TurnZoneTaps.readHitMap(in: window)
        #expect(map == nil, "read \(String(describing: map))")
    }

    /// Readium draws a new highlight in its next animation frame: a map read straight after it is applied has it.
    @Test func aHighlightDrawnInTheNextFrameIsInTheMap() async throws {
        let (window, web) = try await load("<p>words</p>")
        defer { window.isHidden = true }
        _ = try? await web.evaluateJavaScript("""
        requestAnimationFrame(() => {
          const group = document.createElement('div'); group.setAttribute('data-group', 'highlights');
          const item = document.createElement('div'); const box = document.createElement('div');
          box.style.cssText = 'position: absolute; left: 350px; top: 60px; width: 30px; height: 20px';
          item.appendChild(box); group.appendChild(item); document.body.appendChild(group);
        }); 0
        """)
        let map = try #require(await TurnZoneTaps.readHitMap(in: window))
        #expect(map.contains { $0.rect.minX == 350 && $0.rect.minY == 60 && !$0.inBook }, "read \(map)")
    }

    /// Text that moves after the map is read (here a block put in above the link from script, as a picture that
    /// finishes loading would push it down): the page says so. What the host does with the word (a new key, a new
    /// read) isn't tested here.
    @Test func aPageWhoseContentMovesSaysSo() async throws {
        let (window, web) = try await load("<p id='top'>words</p><p><a href='#there'>link</a></p>")
        defer { window.isHidden = true }
        var moves = 0
        let watch = PageMoveWatch { _ in moves += 1 }
        _ = try #require(await TurnZoneTaps.readHitMap(in: window, watch: watch))
        try await Task.sleep(for: .milliseconds(300))
        #expect(moves == 0, "a page that sat still said it moved \(moves) times")
        _ = try? await web.evaluateJavaScript("""
        const tall = document.createElement('div'); tall.style.height = '60px';
        document.body.insertBefore(tall, document.getElementById('top')); 0
        """)
        for _ in 0..<60 where moves == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(moves > 0, "the link moved 60 pt down and the page never said so")
    }

    /// Every turn reads the same page's map again, with its handler still on: the second read neither fails nor
    /// makes the page say it moved, and a move after it is still heard.
    @Test func aSecondReadOfTheSamePageKeepsOneWatch() async throws {
        let (window, web) = try await load("<p id='top'>words</p><p><a href='#there'>link</a></p>")
        defer { window.isHidden = true }
        var moves = 0
        let watch = PageMoveWatch { _ in moves += 1 }
        _ = try #require(await TurnZoneTaps.readHitMap(in: window, watch: watch))
        _ = try #require(await TurnZoneTaps.readHitMap(in: window, watch: watch), "the second read of the same page")
        try await Task.sleep(for: .milliseconds(300))
        #expect(moves == 0, "a page read twice, sitting still, said it moved \(moves) times")
        _ = try? await web.evaluateJavaScript("""
        const tall = document.createElement('div'); tall.style.height = '60px';
        document.body.insertBefore(tall, document.getElementById('top')); 0
        """)
        for _ in 0..<60 where moves == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(moves > 0, "after a second read the page's move went unheard")
    }

    /// Readium hands a web view to the next chapter (`reusesWebView`) and takes every script handler off it first
    /// (`prepareForReuse`): the next chapter's page must still be able to say it moved.
    @Test func aReusedWebViewsNextPageStillSaysItMoved() async throws {
        let (window, web) = try await load("<p>first chapter</p>")
        defer { window.isHidden = true }
        var moves = 0
        let watch = PageMoveWatch { _ in moves += 1 }
        _ = try #require(await TurnZoneTaps.readHitMap(in: window, watch: watch))
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        try await loadAgain(web, "<p id='top'>second chapter</p><p><a href='#there'>link</a></p>")
        _ = try #require(await TurnZoneTaps.readHitMap(in: window, watch: watch))
        try await Task.sleep(for: .milliseconds(300))
        moves = 0
        _ = try? await web.evaluateJavaScript("""
        const tall = document.createElement('div'); tall.style.height = '60px';
        document.body.insertBefore(tall, document.getElementById('top')); 0
        """)
        for _ in 0..<60 where moves == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(moves > 0, "the reused web view's new page moved its link and never said so")
    }
}

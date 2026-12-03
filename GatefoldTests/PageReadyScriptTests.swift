import Foundation
import GatefoldCore
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The page says itself when it is ready to be shown (`ReaderJS.pageReady`), so the open's reveal no longer takes
/// pictures to judge it: 101 pictures and 10.3 s of main on ipad-place-rest (verify run 47050233026, gatefold#850).
@MainActor
@Suite(.serialized)
struct PageReadyScriptTests {
    /// Serves the test's pages, and holds the page's font until `release()`.
    private final class Server: NSObject, WKURLSchemeHandler {
        static let scheme = "gatefold-ready"
        var pages: [String: String] = [:]
        private var heldFont: WKURLSchemeTask?
        private(set) var fontAsked = false
        private var released = false

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            if url.path.hasSuffix(".woff") {
                fontAsked = true
                if released { fail(task) } else { heldFont = task }
                return
            }
            let body = Data((pages[url.path] ?? "").utf8)
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: body.count, textEncodingName: "utf-8"))
            task.didReceive(body)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
            if heldFont === task { heldFont = nil }
        }

        /// The font's request ends (as a font that fails to load): the page's fonts are then done loading.
        func release() {
            released = true
            if let task = heldFont { fail(task) }
            heldFont = nil
        }

        private func fail(_ task: WKURLSchemeTask) {
            task.didFailWithError(URLError(.fileDoesNotExist))
        }
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    /// A web view on screen (a page off screen gets no frames) showing `path`.
    private func show(_ path: String, server: Server) async throws -> (WKWebView, UIWindow) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 200, width: 320, height: 240)
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: Server.scheme)
        let web = WKWebView(frame: window.bounds, configuration: config)
        window.addSubview(web)
        window.isHidden = false
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.load(URLRequest(url: URL(string: "\(Server.scheme)://book\(path)")!))
        }
        return (web, window)
    }

    /// Asks `web` whether it is ready, the answer landing in `answer` when it comes.
    private final class Asked { var answer: PageReady.Answer?; var came = false }
    private func ask(_ web: WKWebView) -> Asked {
        let asked = Asked()
        Task { @MainActor in
            let reply = try? await web.callAsyncJavaScript(ReaderJS.pageReady, arguments: [:], contentWorld: .page)
            asked.answer = ReaderJS.readyAnswer(reply)
            asked.came = true
        }
        return asked
    }

    private func until(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func aPageWhoseFontIsStillLoadingIsNotReadyUntilItLoads() async throws {
        let server = Server()
        server.pages["/a.html"] = """
        <!doctype html><html><head><style>
        @font-face { font-family: Held; src: url(\(Server.scheme)://book/held.woff); }
        body { font: 24px Held, serif; }
        </style></head><body><p>Call me Ishmael.</p></body></html>
        """
        let (web, window) = try await show("/a.html", server: server)
        defer { window.isHidden = true }
        await until(2) { server.fontAsked }
        try #require(server.fontAsked, "the page asked for its font")
        let asked = ask(web)
        try? await Task.sleep(for: .milliseconds(600))
        #expect(!asked.came, "no answer while the page's font is still loading")
        server.release()
        await until(3) { asked.came }
        let answer = try #require(asked.answer, "an answer once the font's load ended")
        #expect(answer.href == "\(Server.scheme)://book/a.html")
        #expect(answer.settled)
    }

    @Test func aPageThatKeepsResizingAnswersAtTheCapUnsettled() async throws {
        let server = Server()
        server.pages["/b.html"] = """
        <!doctype html><html><body><p id=p>Words.</p><script>
        let h = 10; const grow = () => { h += 5; document.body.style.height = h + 'px'; requestAnimationFrame(grow); };
        requestAnimationFrame(grow);
        </script></body></html>
        """
        let (web, window) = try await show("/b.html", server: server)
        defer { window.isHidden = true }
        let asked = ask(web)
        await until(3) { asked.came }
        let answer = try #require(asked.answer)
        #expect(!answer.settled, "still resizing at the cap")
        #expect(answer.frames == 20)
    }

    @Test func aStillPageIsReadyAfterTwoQuietFrames() async throws {
        let server = Server()
        server.pages["/c.html"] = "<!doctype html><html><body><p>Still words.</p></body></html>"
        let (web, window) = try await show("/c.html", server: server)
        defer { window.isHidden = true }
        let asked = ask(web)
        await until(3) { asked.came }
        let answer = try #require(asked.answer)
        #expect(answer.settled)
        #expect(answer.frames == 2)
    }
}

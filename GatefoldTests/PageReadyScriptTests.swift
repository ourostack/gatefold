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
        var finished = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    }

    /// A web view showing `path`, on screen unless `onScreen` is false (a page off screen gets no frames). Waits for the
    /// page's load to finish, at most 5 s, unless `untilLoaded` is false: a held font holds the load back.
    private func show(_ path: String, server: Server, onScreen: Bool = true,
                      untilLoaded: Bool = true) async throws -> (WKWebView, UIWindow?, Loaded) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: Server.scheme)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: config)
        var window: UIWindow?
        if onScreen {
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            window = UIWindow(windowScene: scene)
            window?.frame = CGRect(x: 0, y: 200, width: 320, height: 240)
            window?.addSubview(web)
            window?.isHidden = false
        }
        let loaded = Loaded()
        web.navigationDelegate = loaded
        web.load(URLRequest(url: URL(string: "\(Server.scheme)://book\(path)")!))
        if untilLoaded {
            await until(5) { loaded.finished }
            try #require(loaded.finished, "\(path) loaded")
        }
        return (web, window, loaded)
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
        let (web, window, loaded) = try await show("/a.html", server: server, untilLoaded: false)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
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
        let (web, window, loaded) = try await show("/b.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        let asked = ask(web)
        await until(3) { asked.came }
        let answer = try #require(asked.answer)
        #expect(!answer.settled, "still resizing at the cap")
        #expect(answer.frames == 20)
    }

    /// Two quiet frames counted from the observer's first report, which comes after the first frame: counted from the
    /// ask, a page that grew every frame answered settled after 2 (run 47062562857), its first growth swallowed as that
    /// first report.
    @Test func aStillPageIsReadyAfterTwoQuietFrames() async throws {
        let server = Server()
        server.pages["/c.html"] = "<!doctype html><html><body><p>Still words.</p></body></html>"
        let (web, window, loaded) = try await show("/c.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        let asked = ask(web)
        await until(3) { asked.came }
        let answer = try #require(asked.answer)
        #expect(answer.settled)
        #expect(answer.frames == 3, "the first report's frame, then two quiet ones")
    }

    /// A page that gets no frames (its web view off screen, as a closed reader's is) still answers, unsettled, by its
    /// own deadline: a call left waiting held the web view, and with it a closed reader's page (NavigatorReleaseTests,
    /// 2 of 3 closed readers' web views still alive in run 47057503560).
    @Test func aPageWithNoFramesAnswersUnsettledByItsOwnDeadline() async throws {
        let server = Server()
        server.pages["/d.html"] = "<!doctype html><html><body><p>Words off screen.</p></body></html>"
        let (web, _, loaded) = try await show("/d.html", server: server, onScreen: false)
        defer { withExtendedLifetime(loaded) {} }
        let asked = ask(web)
        await until(8) { asked.came }
        let answer = try #require(asked.answer, "an answer from a page that gets no frames")
        #expect(!answer.settled)
        #expect(answer.frames < 2)
    }

    /// Asking leaves nothing holding the web views once the deadline has passed: a closed reader's web view goes.
    @Test func askingAPageWithNoFramesLetsGoOfItsWebViewAtTheDeadline() async throws {
        let server = Server()
        server.pages["/e.html"] = "<!doctype html><html><body><p>Words off screen.</p></body></html>"
        weak var gone: WKWebView?
        let loaded: Loaded
        do {
            let (web, _, shownLoaded) = try await show("/e.html", server: server, onScreen: false)
            loaded = shownLoaded
            gone = web
            let started = Date()
            let (answers, timedOut) = await ReaderHostController.askReady([web], deadline: .milliseconds(300))
            #expect(timedOut)
            #expect(answers == [nil])
            #expect(Date().timeIntervalSince(started) < 2, "the deadline ends the wait")
        }
        defer { withExtendedLifetime(loaded) {} }
        await until(10) { gone == nil }
        #expect(gone == nil, "the asked web view is freed once nothing else holds it")
    }
}

import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The page says when its layout has what it is laid out from (`ReaderJS.layoutSettled`): its load, its stylesheets
/// and its fonts, heard on their own events and never on frames, so a hidden page that gets no frames settles too.
/// A page measured before its stylesheets came was laid out again once they did, and his anchor moved two pages on
/// after the last resort's check (run 47676665399).
@MainActor
@Suite(.serialized)
struct LayoutSettledScriptTests {
    /// Serves the test's pages, holding back the answer to each path in `held` until `release()`. A font is always
    /// answered as one that fails to load, which ends its load as surely.
    private final class Server: NSObject, WKURLSchemeHandler {
        static let scheme = "gatefold-settle"
        var files: [String: String] = [:]
        var held: Set<String> = []
        private(set) var asked: Set<String> = []
        private var waiting: [WKURLSchemeTask] = []

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            asked.insert(url.path)
            if held.contains(url.path) { waiting.append(task); return }
            answer(task)
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
            waiting.removeAll { $0 === task }
        }

        /// Every held request is answered, and nothing is held from now on.
        func release() {
            held = []
            let tasks = waiting
            waiting = []
            tasks.forEach(answer)
        }

        private func answer(_ task: WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            if url.path.hasSuffix(".woff") || url.path.contains("missing") { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            let body = Data((files[url.path] ?? "").utf8)
            let mime = url.path.hasSuffix(".css") ? "text/css" : "text/html"
            task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: body.count, textEncodingName: "utf-8"))
            task.didReceive(body)
            task.didFinish()
        }
    }

    /// A web view showing `path`, on screen unless `onScreen` is false (a page off screen gets no frames). Returns once
    /// the page has asked for `asks` (its parse has reached them), at most 5 s.
    private func show(_ path: String, server: Server, onScreen: Bool = true, asks: Set<String> = []) async throws -> (WKWebView, UIWindow?) {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: {
            let config = WKWebViewConfiguration()
            config.setURLSchemeHandler(server, forURLScheme: Server.scheme)
            return config
        }())
        var window: UIWindow?
        if onScreen {
            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            window = UIWindow(windowScene: scene)
            window?.frame = CGRect(x: 0, y: 200, width: 320, height: 240)
            window?.addSubview(web)
            window?.isHidden = false
        }
        web.load(URLRequest(url: URL(string: "\(Server.scheme)://book\(path)")!))
        let wanted = asks.union([path])
        await until(5) { wanted.isSubset(of: server.asked) }
        try #require(wanted.isSubset(of: server.asked), "the page asked for \(wanted.subtracting(server.asked))")
        // The page's scripts answer once its document has begun.
        await until(5) { (try? await web.evaluateJavaScript("1")) != nil }
        return (web, window)
    }

    /// Asks `web` whether its layout has settled, within `ms`, the answer landing in `answer` when it comes.
    private final class Asked { var answer: ReaderJS.LayoutSettle?; var came = false }
    private func ask(_ web: WKWebView, ms: Int) -> Asked {
        let asked = Asked()
        Task { @MainActor in
            let reply = try? await web.callAsyncJavaScript(ReaderJS.layoutSettled, arguments: ["ms": ms], contentWorld: .page)
            asked.answer = ReaderJS.settleAnswer(reply)
            asked.came = true
        }
        return asked
    }

    private func until(_ seconds: Double, _ done: () async -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while await !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// A page whose words are laid out from a stylesheet: each paragraph a page tall once it has come.
    private static let styled = """
    <!doctype html><html><head><link rel="stylesheet" href="/late.css"></head>
    <body><p id=a>Call me Ishmael.</p><p id=b>Some years ago.</p></body></html>
    """
    private static let late = "body { margin: 0; } p { height: 240px; margin: 0; }"

    @Test func aPageWhoseStylesheetIsStillLoadingIsNotSettledUntilItLoads() async throws {
        let server = Server()
        server.files = ["/a.html": Self.styled, "/late.css": Self.late]
        server.held = ["/late.css"]
        let (web, window) = try await show("/a.html", server: server, asks: ["/late.css"])
        defer { window?.isHidden = true }
        let asked = ask(web, ms: 5_000)
        try? await Task.sleep(for: .milliseconds(600))
        #expect(!asked.came, "no answer while the page's stylesheet is still loading")
        server.release()
        await until(3) { asked.came }
        let answer = try #require(asked.answer, "an answer once the stylesheet came")
        #expect(answer.settled, "\(answer)")
        #expect(answer.waiting.isEmpty)
        // Laid out from the stylesheet once settled: the second paragraph a page down.
        let top = try await web.evaluateJavaScript("document.getElementById('b').getBoundingClientRect().top") as? Double
        #expect(top == 240, "the second paragraph at \(top.map { "\($0)" } ?? "none"), laid out without its stylesheet")
    }

    /// A page that gets no frames (its web view in no window) still settles, on its stylesheet's load: a wait for frames
    /// would run to its limit there, as a hidden page's scroll did before ourostack/swift-toolkit#42.
    @Test func aPageWithNoFramesSettlesOnItsStylesheetsLoad() async throws {
        let server = Server()
        server.files = ["/b.html": Self.styled, "/late.css": Self.late]
        server.held = ["/late.css"]
        let (web, _) = try await show("/b.html", server: server, onScreen: false, asks: ["/late.css"])
        let asked = ask(web, ms: 5_000)
        try? await Task.sleep(for: .milliseconds(300))
        server.release()
        await until(4) { asked.came }
        let answer = try #require(asked.answer, "an answer from a page that gets no frames")
        #expect(answer.settled, "\(answer)")
        #expect(answer.ms < 4_000, "settled on the stylesheet's load, not at the limit: \(answer)")
    }

    /// A stylesheet that never comes ends the wait at its limit, named in what was still owed.
    @Test func aStylesheetThatNeverComesEndsTheWaitAtTheLimitAndIsNamed() async throws {
        let server = Server()
        server.files = ["/c.html": Self.styled, "/late.css": Self.late]
        server.held = ["/late.css"]
        let (web, window) = try await show("/c.html", server: server, asks: ["/late.css"])
        defer { window?.isHidden = true; server.release() }
        let asked = ask(web, ms: 400)
        await until(3) { asked.came }
        let answer = try #require(asked.answer)
        #expect(answer.ended == "limit")
        #expect(answer.ms >= 400)
        #expect(answer.waiting.contains("stylesheet /late.css"), "\(answer.waiting)")
        #expect(answer.waiting.contains("load"), "\(answer.waiting)")
    }

    /// A page already loaded, with nothing owed, answers at once.
    @Test func aLoadedPageSettlesAtOnce() async throws {
        let server = Server()
        server.files = ["/d.html": Self.styled, "/late.css": Self.late]
        let (web, window) = try await show("/d.html", server: server, asks: ["/late.css"])
        defer { window?.isHidden = true }
        await until(5) { (try? await web.evaluateJavaScript("document.readyState")) as? String == "complete" }
        let asked = ask(web, ms: 5_000)
        await until(3) { asked.came }
        let answer = try #require(asked.answer)
        #expect(answer.settled)
        #expect(answer.ms < 200, "\(answer)")
    }

    /// A stylesheet that fails to load ends its wait as surely as one that loads.
    @Test func aStylesheetThatFailsEndsItsWait() async throws {
        let server = Server()
        server.files = ["/e.html": """
        <!doctype html><html><head><link rel="stylesheet" href="/missing.css"><link rel="stylesheet" href="/late.css"></head>
        <body><p>Words.</p></body></html>
        """, "/late.css": Self.late]
        server.held = ["/late.css"]
        let (web, window) = try await show("/e.html", server: server, asks: ["/late.css", "/missing.css"])
        defer { window?.isHidden = true }
        let asked = ask(web, ms: 5_000)
        try? await Task.sleep(for: .milliseconds(200))
        server.release()
        await until(4) { asked.came }
        let answer = try #require(asked.answer)
        #expect(answer.settled, "\(answer)")
    }

    /// A font still loading holds the wait until its load ends.
    @Test func aFontStillLoadingHoldsTheWait() async throws {
        let server = Server()
        server.files = ["/f.html": """
        <!doctype html><html><head><style>
        @font-face { font-family: Held; src: url(\(Server.scheme)://book/held.woff); }
        body { font: 24px Held, serif; }
        </style></head><body><p>Call me Ishmael.</p></body></html>
        """]
        server.held = ["/held.woff"]
        let (web, window) = try await show("/f.html", server: server, asks: ["/held.woff"])
        defer { window?.isHidden = true }
        let asked = ask(web, ms: 5_000)
        try? await Task.sleep(for: .milliseconds(600))
        #expect(!asked.came, "no answer while the page's font is still loading")
        server.release()
        await until(3) { asked.came }
        let answer = try #require(asked.answer, "an answer once the font's load ended")
        #expect(answer.settled, "\(answer)")
    }

    /// Work a page does in a task its own load handler sets going is in before the wait ends. Readium's load handler
    /// sets its page's width and appends its viewport meta, and its work goes on after the handler returns; a settle
    /// that ended with the load event's own handlers measured before that work (gatefold#1097). Asked and answered
    /// inside the page, so the answer's own trip back to the app can't give the page's task time to run.
    @Test func aTaskThePagesLoadHandlerSetsGoingIsInBeforeItSettles() async throws {
        let server = Server()
        server.files = ["/g.html": """
        <!doctype html><html><head>
        <script>addEventListener('load', () => setTimeout(() => { document.body.dataset.after = 'done'; }, 0));</script>
        <link rel="stylesheet" href="/late.css"></head>
        <body><p id=a>Call me Ishmael.</p></body></html>
        """, "/late.css": Self.late]
        server.held = ["/late.css"]
        let (web, window) = try await show("/g.html", server: server, asks: ["/late.css"])
        defer { window?.isHidden = true }
        final class Seen { var answer: [String]?; var came = false }
        let seen = Seen()
        Task { @MainActor in
            let body = """
            const settle = await (async () => {
            \(ReaderJS.layoutSettled)
            })();
            return [settle.ended, document.body.dataset.after || 'not yet'];
            """
            seen.answer = (try? await web.callAsyncJavaScript(body, arguments: ["ms": 5_000], contentWorld: .page)) as? [String]
            seen.came = true
        }
        try? await Task.sleep(for: .milliseconds(300))
        server.release()
        await until(4) { seen.came }
        let answer = try #require(seen.answer, "an answer once the stylesheet came")
        #expect(answer == ["settled", "done"], "the wait ended before the load handler's task ran: \(answer)")
    }

    @Test func anAnswerIsReadAsItComesBack() {
        #expect(ReaderJS.settleAnswer(["ended": "limit", "ms": 401, "waiting": ["load"]] as [String: Any])
                == ReaderJS.LayoutSettle(ended: "limit", ms: 401, waiting: ["load"]))
        #expect(ReaderJS.settleAnswer(["ended": "settled", "ms": 3] as [String: Any])?.settled == true)
        #expect(ReaderJS.settleAnswer("settled") == nil)
    }
}

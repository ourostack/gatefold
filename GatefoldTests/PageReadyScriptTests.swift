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
    /// Serves the test's pages, holding back the answer to each path in `held` until `release()`. A font is always
    /// answered as one that fails to load, which ends its load as surely.
    private final class Server: NSObject, WKURLSchemeHandler {
        static let scheme = "gatefold-ready"
        var pages: [String: String] = [:]
        /// JPEG pictures by path, answered as they are.
        var jpegs: [String: Data] = [:]
        var held: Set<String> = []
        private(set) var asked: Set<String> = []
        private var waiting: [WKURLSchemeTask] = []
        private var released = false
        var fontAsked: Bool { asked.contains { $0.hasSuffix(".woff") } }
        /// A picture's path (`.png`) is answered with a one-pixel PNG.
        static let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

        func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            asked.insert(url.path)
            if held.contains(url.path), !released { waiting.append(task); return }
            answer(task)
        }

        func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
            waiting.removeAll { $0 === task }
        }

        /// Every held request is answered.
        func release() {
            released = true
            let tasks = waiting
            waiting = []
            tasks.forEach(answer)
        }

        private func answer(_ task: WKURLSchemeTask) {
            guard let url = task.request.url else { return }
            if url.path.hasSuffix(".woff") || url.path.contains("missing") { task.didFailWithError(URLError(.fileDoesNotExist)); return }
            if let jpeg = jpegs[url.path] {
                task.didReceive(URLResponse(url: url, mimeType: "image/jpeg", expectedContentLength: jpeg.count, textEncodingName: nil))
                task.didReceive(jpeg)
                task.didFinish()
                return
            }
            let png = url.path.hasSuffix(".png")
            let body = png ? Self.pixel : Data((pages[url.path] ?? "").utf8)
            task.didReceive(URLResponse(url: url, mimeType: png ? "image/png" : "text/html", expectedContentLength: body.count,
                                        textEncodingName: png ? nil : "utf-8"))
            task.didReceive(body)
            task.didFinish()
        }
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        var finished = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    }

    /// A web view showing `path`, on screen unless `onScreen` is false (a page off screen gets no frames). Waits for the
    /// page's load to finish, at most 5 s, unless `untilLoaded` is false: a held font holds the load back. With
    /// `readersScripts`, the page has the scripts the reader adds at each page's start (`ReaderJS.pageStartScripts`).
    private func show(_ path: String, server: Server, onScreen: Bool = true, untilLoaded: Bool = true,
                      readersScripts: Bool = false) async throws -> (WKWebView, UIWindow?, Loaded) {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: Server.scheme)
        if readersScripts {
            for source in ReaderJS.pageStartScripts {
                config.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                                                        forMainFrameOnly: true))
            }
        }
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
        server.held = ["/held.woff"]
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

    /// A page asked while its document is still loading is asked once the load has ended, of the document it loaded:
    /// asked during the load, the call ran in the document being replaced and failed or never answered, and 8 of 14
    /// reveals fell back on ipad-place-rest (verify run 47062793779), each asked 1 to 2 s before its chapter loaded.
    @Test func aPageAskedWhileItsDocumentLoadsIsAskedOnceItHasLoaded() async throws {
        let server = Server()
        server.pages["/f.html"] = "<!doctype html><html><body><p>Words at last.</p></body></html>"
        server.held = ["/f.html"]
        let (web, window, loaded) = try await show("/f.html", server: server, untilLoaded: false)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        await until(2) { server.asked.contains("/f.html") }
        try #require(web.isLoading, "the document is still loading")
        final class Result { var ask: ReaderHostController.ReadyAsk? }
        let result = Result()
        Task { @MainActor in
            result.ask = await ReaderHostController.askReadyOnceLoaded([web], loadLimit: .seconds(5), deadline: .seconds(2))
        }
        try? await Task.sleep(for: .milliseconds(500))
        #expect(result.ask == nil, "no answer while the document is still loading")
        server.release()
        await until(6) { result.ask != nil }
        let ask = try #require(result.ask)
        #expect(ask.loaded)
        #expect(!ask.timedOut)
        #expect(ask.asked == ["\(Server.scheme)://book/f.html"])
        #expect(ask.answers.first??.href == "\(Server.scheme)://book/f.html")
        #expect(ask.answers.first??.settled == true)
    }

    /// A web view whose spread's own load has yet to commit is still loading, though WebKit says it isn't: Reading Now's
    /// first book, handed the warm-up's web view before it loaded, sat with `isLoading` false while its chapter's
    /// request took 5.4 to 5.7 s to reach the server, the wait took it as loaded, Readium kept it hidden past the show's
    /// 2 s, and the fallback's pictures held main 505 to 2103 ms (probe run 47917929639). The show's share starts once
    /// the load has committed.
    @Test func aPageWhoseOwnLoadHasNotCommittedIsStillLoading() async throws {
        let server = Server()
        server.pages["/c.html"] = "<!doctype html><html><body><p>Committed late.</p></body></html>"
        let (web, window, loaded) = try await show("/c.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        try #require(!web.isLoading, "WebKit says the page isn't loading")
        web.scrollView.alpha = 0
        final class Result { var ask: ReaderHostController.ReadyAsk?; var committed = false }
        let result = Result()
        Task { @MainActor in
            result.ask = await ReaderHostController.askReadyOnceLoaded([web], loadLimit: .seconds(8), deadline: .seconds(2),
                                                                       notYetLoaded: { _ in !result.committed })
        }
        // Past the show's 2 s share, still uncommitted: no fallback yet.
        try? await Task.sleep(for: .milliseconds(2500))
        #expect(result.ask == nil, "no answer and no fallback while the page's own load has yet to commit")
        result.committed = true
        try? await Task.sleep(for: .milliseconds(300))
        web.scrollView.alpha = 1
        await until(5) { result.ask != nil }
        let ask = try #require(result.ask)
        #expect(ask.loaded)
        #expect(ask.loadMs >= 2400, "the load counted until it committed: \(ask.loadMs) ms")
        #expect(ask.shown, "the show's share started at the commit")
        #expect(!ask.timedOut)
        #expect(ask.answers.first??.settled == true)
    }

    /// A page Readium still keeps hidden is asked once Readium shows it. Readium keeps a spread's scroll view at alpha 0
    /// until its load is done and it has gone to its place (`EPUBSpreadView.showSpread`), and the page can say it's
    /// ready before then: 7 of 30 reveals that waited on their chapter's load lifted onto bare paper (verify run
    /// 47097864366, ipad-place-rest and ipad-rotate-restore).
    @Test func aPageReadiumKeepsHiddenIsAskedOnceItIsShown() async throws {
        let server = Server()
        server.pages["/h.html"] = "<!doctype html><html><body><p>Words behind the veil.</p></body></html>"
        let (web, window, loaded) = try await show("/h.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        web.scrollView.alpha = 0
        final class Result { var ask: ReaderHostController.ReadyAsk? }
        let result = Result()
        Task { @MainActor in
            result.ask = await ReaderHostController.askReadyOnceLoaded([web], loadLimit: .seconds(5), deadline: .seconds(2))
        }
        try? await Task.sleep(for: .milliseconds(500))
        #expect(result.ask == nil, "no answer while Readium keeps the page hidden")
        web.scrollView.alpha = 1
        await until(4) { result.ask != nil }
        let ask = try #require(result.ask)
        #expect(!ask.timedOut)
        #expect(ask.answers.first??.settled == true)
    }

    /// The wait for Readium to show the page has its own share, and the page's time to answer starts once it is shown:
    /// a show that took 1.4 to 1.6 s left the cover too little of the 2 s to answer, and both reveals fell back (verify
    /// run 47154069849, ipad-place-rest). Here the page stays hidden longer than its whole time to answer.
    @Test func aSlowShowLeavesThePageItsWholeTimeToAnswer() async throws {
        let server = Server()
        server.pages["/s.html"] = "<!doctype html><html><body><p>Shown late.</p></body></html>"
        let (web, window, loaded) = try await show("/s.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        web.scrollView.alpha = 0
        final class Result { var ask: ReaderHostController.ReadyAsk? }
        let result = Result()
        Task { @MainActor in
            result.ask = await ReaderHostController.askReadyOnceLoaded([web], loadLimit: .seconds(5), deadline: .milliseconds(800))
        }
        try? await Task.sleep(for: .milliseconds(1000))
        web.scrollView.alpha = 1
        await until(4) { result.ask != nil }
        let ask = try #require(result.ask)
        #expect(ask.shown, "shown after 1 s, inside the show's own share")
        #expect(!ask.timedOut, "answered: the 0.8 s to answer starts once the page is shown")
        #expect(ask.answers.first??.settled == true)
    }

    /// A page Readium never shows still falls back: the show's share is capped, and nothing is asked.
    @Test(.timeLimit(.minutes(2))) func aPageNeverShownFallsBackAtTheShowsCap() async throws {
        let server = Server()
        server.pages["/n.html"] = "<!doctype html><html><body><p>Never shown.</p></body></html>"
        let (web, window, loaded) = try await show("/n.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        web.scrollView.alpha = 0
        // Never shown, the show's cap is its only way out: falling back at all is falling back at the cap, and the
        // test's limit guards a hang. A fixed 4 s bar on how soon raced a busy runner.
        let ask = await ReaderHostController.askReadyOnceLoaded([web], loadLimit: .seconds(5), deadline: .seconds(2))
        #expect(!ask.shown)
        #expect(ask.timedOut)
    }

    /// A page of only a picture (a book's cover) never shows words: the restore takes it as laid out at once, not after
    /// its 3 s wait for words to appear, which kept the reader's view hidden under the opening cover (gatefold#964).
    /// Judged by the document, never by what has rendered: a chapter whose words lay out late (`BookStyle.layingOutLate`,
    /// `layingOutParagraphsLate`) has words, however bare it looks now, and must never be taken as laid out early.
    @Test func onlyAPageOfPicturesWithNoWordsInItsDocumentIsWordless() async throws {
        let server = Server()
        let words = "<!doctype html><html><head></head><body><p>It is a truth universally acknowledged.</p><p>That a single man.</p></body></html>"
        server.pages["/cover.html"] = """
        <!doctype html><html><head><script>var t = "words";</script></head><body>
        <div><svg width="100" height="150"><rect width="100" height="150" fill="teal"/></svg></div>
        <script>var u = "more words";</script></body></html>
        """
        server.pages["/words.html"] = words
        server.pages["/late.html"] = BookStyle.layingOutLate(words, seconds: 30)
        server.pages["/lateParagraphs.html"] = BookStyle.layingOutParagraphsLate(words, seconds: 30)
        server.pages["/hiddenWords.html"] = """
        <!doctype html><html><body><svg width="100" height="150"><rect width="100" height="150"/></svg>
        <p style="display: none">Words not shown yet.</p></body></html>
        """
        server.pages["/empty.html"] = "<!doctype html><html><body> </body></html>"
        for (path, wordless) in [("/cover.html", 1), ("/words.html", 0), ("/late.html", 0), ("/lateParagraphs.html", 0),
                                 ("/hiddenWords.html", 0), ("/empty.html", 0)] {
            let (web, window, loaded) = try await show(path, server: server)
            defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
            let answer = try await web.evaluateJavaScript(ReaderJS.wordless) as? Int
            #expect(answer == wordless, "\(path)")
        }
    }

    /// A book's cover is often an SVG `<image>` (Project Gutenberg's are), which `document.images` doesn't list: the page
    /// said it was ready before its cover had come in, and a lift then showed bare paper (gatefold#964).
    @Test func aPageWaitsForAnSVGPictureInView() async throws {
        // The picture is asked for once the page has loaded and is drawing frames: held back while its document loads,
        // the page drew no frames at all, so it couldn't answer early even without waiting for the picture (the
        // first form of this test passed on the code it was written against, run 47259352668).
        let server = Server()
        server.pages["/cover.html"] = """
        <!doctype html><html><body style="margin: 0"><svg width="200" height="200" viewBox="0 0 200 200"
        xmlns:xlink="http://www.w3.org/1999/xlink"><image id="cover" width="200" height="200"/></svg></body></html>
        """
        server.held = ["/held.png"]
        let (web, window, loaded) = try await show("/cover.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        _ = try await web.evaluateJavaScript(
            "document.getElementById('cover').setAttributeNS('http://www.w3.org/1999/xlink', 'href', 'held.png'); 1")
        await until(2) { server.asked.contains("/held.png") }
        try #require(server.asked.contains("/held.png"), "the page asked for its picture")
        let asked = ask(web)
        try? await Task.sleep(for: .milliseconds(600))
        #expect(!asked.came, "no answer while the cover's picture is still coming")
        server.release()
        await until(3) { asked.came }
        let answer = try #require(asked.answer, "an answer once the picture came")
        #expect(answer.settled)
    }

    /// An SVG picture whose source fails (a broken link) or has none never holds the answer: its decode failing counts as
    /// done, and the page answers settled, well before its own deadline.
    @Test func anSVGPictureThatFailsToLoadDoesNotHoldTheAnswer() async throws {
        let server = Server()
        server.pages["/broken.html"] = """
        <!doctype html><html><body style="margin: 0"><svg width="200" height="200" viewBox="0 0 200 200">
        <image width="200" height="100" xlink:href="missing.png" xmlns:xlink="http://www.w3.org/1999/xlink"/>
        <image width="200" height="100" y="100"/></svg>
        </body></html>
        """
        let (web, window, loaded) = try await show("/broken.html", server: server)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        let started = Date()
        let asked = ask(web)
        await until(3) { asked.came }
        let answer = try #require(asked.answer, "an answer though the picture failed")
        #expect(answer.settled)
        #expect(Date().timeIntervalSince(started) < 1.5, "answered without waiting for its deadline")
    }

    /// A big picture, as a book's cover is (Pride and Prejudice's is 1482 x 2304), drawn much smaller than it is: teal
    /// grain, so any of it on screen shows, and its decode takes a while, as a photograph's does.
    private static func bigPicture(width: Int = 4000, height: Int = 6000) -> Data {
        // Teal noise, tiled: a solid colour decodes in no time, a photograph's grain doesn't.
        let side = 512
        var tile = [UInt8](repeating: 0, count: side * side * 4)
        tile.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        for i in stride(from: 0, to: tile.count, by: 4) {
            tile[i] = tile[i] % 40
            tile[i + 1] = 100 + tile[i + 1] % 100
            tile[i + 2] = 100 + tile[i + 2] % 100
            tile[i + 3] = 255
        }
        let tileImage: CGImage? = tile.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            guard let tileImage else { return }
            for y in stride(from: 0, to: height, by: side) {
                for x in stride(from: 0, to: width, by: side) {
                    ctx.cgContext.draw(tileImage, in: CGRect(x: x, y: y, width: side, height: side))
                }
            }
        }
        return image.jpegData(compressionQuality: 0.95) ?? Data()
    }

    /// The share of `image`'s pixels in its middle third that are teal (the picture), not the white page.
    private static func pictured(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return 0 }
        var teal = 0, all = 0
        for y in (h / 3)..<(2 * h / 3) {
            for x in (w / 3)..<(2 * w / 3) {
                let i = (y * w + x) * 4
                all += 1
                if px[i] < 60, px[i + 1] > 90, px[i + 2] > 90 { teal += 1 }
            }
        }
        return all == 0 ? 0 : Double(teal) / Double(all)
    }

    /// A page that is mostly one big picture (a book's cover) says it is ready only once that picture is painted, not
    /// only decoded: WebKit decoded the cover for `decode()`, then painted it smaller from a decode of its own, off the
    /// page's thread, and the frames counted after the first came with the picture still missing. The opening cover lifted
    /// onto the cover page bare (gatefold#1092, job 146033874556: settled=true, and bare a second later). Without the
    /// reader's page-start scripts, one local run in several answered settled after 3 frames with none of the picture
    /// on screen, and all of it there half a second later.
    @Test func aBigPictureIsOnScreenWhenThePageSaysItIsReady() async throws {
        let server = Server()
        server.jpegs["/big.jpg"] = Self.bigPicture()
        server.pages["/cover.html"] = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"/></head>
        <body style="margin: 0; background: #fff"><div style="text-align: center">
        <img src="big.jpg" alt="" style="height: 240px"/></div></body></html>
        """
        let (web, window, loaded) = try await show("/cover.html", server: server, readersScripts: true)
        defer { window?.isHidden = true; withExtendedLifetime(loaded) {} }
        let asked = ask(web)
        await until(4) { asked.came }
        let answer = try #require(asked.answer, "the page answered")
        #expect(answer.settled)
        // What the screen shows at the answer: the web view's own snapshot, from the layers WebKit has handed the app.
        let shot = try await web.takeSnapshot(configuration: nil)
        let share = Self.pictured(shot)
        #expect(share > 0.9, "the page said it was ready with \(Int(share * 100))% of its picture's middle on screen")
        // Whether WebKit's own decode loses that race depends on the machine, so the cause is checked too: the picture
        // paints from a decode made as it is painted, not one WebKit makes later off the page's thread.
        let decoding = try await web.evaluateJavaScript("Array.from(document.images).map((i) => i.decoding).join(',')") as? String
        #expect(decoding == "sync", "the picture paints from a decode of WebKit's own, later (decoding \(decoding ?? "unread"))")
    }
}

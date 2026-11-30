import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// gatefold#109: a script waiting on a page that a jump or reflow replaced never runs there. Our Readium
/// fork answers it at once with `spreadNotLoaded` (stock Readium kept it waiting forever, and the page with
/// it), and the reader runs its scripts again on the page that replaced it. Taken as an empty answer
/// instead, the anchor had no words, and the reader never said its first page was ready.
@MainActor @Suite(.serialized) struct SpreadChangeTests {
    private final class Asked {
        var anchor: ReadingAnchor?
        var done = false
    }

    private static func webViews(in view: UIView) -> [WKWebView] {
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap(webViews)
    }

    private static func file(_ href: String) -> String { (href as NSString).lastPathComponent }

    /// Whether a web view's document, loaded or loading, is this chapter's.
    private static func shows(_ web: WKWebView, _ chapter: ReadiumShared.Link) -> Bool {
        web.url.map { $0.lastPathComponent == file(chapter.href) } ?? false
    }

    /// What the reader's page holds, in counts only (never the book's words), for a precondition that fails.
    private static func state(of host: ReaderHostController) async -> String {
        let webs = webViews(in: host.navigator.view)
        let probe = "JSON.stringify([typeof window.gatefold, (document.body && document.body.innerText || '').length, location.pathname.split('/').pop()])"
        let page = (try? await host.navigator.evaluateJavaScript(probe).get()) as? String ?? "no answer"
        let anchor = (try? await host.navigator.evaluateJavaScript(ReaderJS.anchor(column: 0)).get()) as? String
        return "location \(host.navigator.currentLocation?.href.string ?? "none"), \(webs.count) web views (\(webs.filter(\.isLoading).count) loading), "
            + "page [gatefold, body chars, file] \(page), anchor json \(anchor?.count ?? -1) chars, frame \(host.navigator.view.frame)"
    }

    @Test func anAnchorAskedAsItsPageIsReplacedComesFromThePageThatReplacedIt() async throws {
        let publication = try await HighlightTests.publication()
        let order = publication.readingOrder
        try #require(order.count > 12, "the book has chapters to jump between")
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "spread-\(UUID().uuidString)"))
        let cloud = CloudBook(fastHash: "spread-change", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")
        await app.library.merge([cloud])
        let entry = try #require(app.library.book("spread-change"))
        let model = ReaderModel(book: entry, publication: publication, app: app)
        let host = try #require(model.hostController)
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        defer {
            model.close()
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }

        // The book opens on its cover, a picture with no words: first a chapter with words. 2 min is only a hang
        // guard, kept on the clock: counted in turns of a loop, a starved runner stretched it (gatefold#751).
        var deadline = ContinuousClock.now + .seconds(120)
        var shown = false
        while !shown, ContinuousClock.now < deadline {
            shown = host.navigator.currentLocation != nil && !Self.webViews(in: host.navigator.view).contains { $0.isLoading }
            if !shown { try await Task.sleep(for: .milliseconds(100)) }
        }
        let notShown = shown ? "" : await Self.state(of: host)
        try #require(shown, "the first page loaded: \(notShown)")
        _ = await host.navigator.go(to: order[3], options: .init(animated: false))
        deadline = ContinuousClock.now + .seconds(120)
        var opened = false
        while !opened, ContinuousClock.now < deadline {
            opened = await host.currentAnchor()?.0.text != nil
            if !opened { try await Task.sleep(for: .milliseconds(100)) }
        }
        let notOpened = opened ? "" : await Self.state(of: host)
        try #require(opened, "a chapter's page answered with its words: \(notOpened)")
        // The reader is still opening until its first page is ready (it waits out Readium's loading and the settle,
        // then lifts the cover). A jump sent before that raced the opening: on 2026-11-29 both of gatefold#746's
        // unit runs saw the reader become ready 4.6 and 7.4 s into the jump and never saw the jump's page; of 9
        // passing runs that day, 4 were ready before the jump and 5 not until after the test. So the jumps start
        // once the reader has opened, as his would.
        deadline = ContinuousClock.now + .seconds(120)
        while !model.pageReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        let notReady = model.pageReady ? "" : await Self.state(of: host)
        try #require(model.pageReady, "the reader finished opening its first page: \(notReady)")

        // A jump to a chapter, and the anchor asked while its page is still loading (only the page on
        // screen is loaded here, so the jump loads a new one).
        // The jump's page is told by the chapter it loads, never by being a new web view: our Readium fork loads a
        // jump in the web view of the spread it took down (ourostack/swift-toolkit#11), and a set of web view
        // identifiers let a page the jump freed give its address to the jump's new page.
        let jumpedTo = order[6], replacedBy = order[10]
        Task { _ = await host.navigator.go(to: jumpedTo, options: .init(animated: false)) }
        var loading: WKWebView?
        deadline = ContinuousClock.now + .seconds(120) // until the jump's page exists; 2 min is only a hang guard
        while loading == nil, ContinuousClock.now < deadline {
            await Task.yield()
            loading = Self.webViews(in: host.navigator.view).first { $0.isLoading && Self.shows($0, jumpedTo) }
            if loading == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        let noPage = loading == nil ? await Self.state(of: host) : ""
        let first = try #require(loading, "the jump loaded its chapter's page: \(noPage)")
        let asked = Asked()
        let (answered, signal) = AsyncStream<Void>.makeStream()
        Task { @MainActor in
            asked.anchor = await host.currentAnchor()?.0
            asked.done = true
            signal.yield()
        }
        for _ in 0..<3 { await Task.yield() }
        // A page that loaded before the second jump proves nothing about a replaced one.
        try #require(first.isLoading && !asked.done, "the anchor's script was waiting on a page still loading")
        // A second jump replaces that page while the anchor's script waits on it.
        let second = Task { await host.navigator.go(to: replacedBy, options: .init(animated: false)) }

        // On stock Readium the script waits forever: 2 min is only a hang guard.
        let hangGuard = Task { try? await Task.sleep(for: .seconds(120)); signal.finish() }
        for await _ in answered { break }
        hangGuard.cancel()
        #expect(asked.done, "the anchor came back")
        let jumped = await second.value
        #expect(jumped, "the second jump went through")
        #expect(!Self.webViews(in: host.navigator.view).contains { Self.shows($0, jumpedTo) }, "so the page the anchor waited on was replaced")
        #expect(asked.anchor?.text != nil, "with words, from the page that replaced the one it waited on")
    }
}

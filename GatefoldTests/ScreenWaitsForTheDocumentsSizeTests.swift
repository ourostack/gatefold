import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// gatefold#1097's cause, off the last resort's path: a reused, handed-on or hidden web view's scroll view can keep the
/// size of the page it held before, a one-page cover's, after its new document has loaded (App run 47718999012: the
/// last resort read his anchor down the page because its scroll view was still a page wide, while the chapter was 23766
/// pt across). Every read of the screen off the scroll view (`screenNow`), and so the open's lift check and a jump's or
/// landing's check of the screen (`ReaderModel.placeAsShown`), would take that size as the chapter's and name the wrong
/// place. A screen is read off the scroll view only once its content is the document's length.
@MainActor @Suite(.serialized) struct ScreenWaitsForTheDocumentsSizeTests {
    private static func webViews(in view: UIView) -> [WKWebView] {
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap(webViews)
    }

    private static func file(_ href: String) -> String { (href as NSString).lastPathComponent }

    @Test func aScrollViewStillTheCoversSizeIsNotReadAsHisScreen() async throws {
        let publication = try await HighlightTests.publication()
        let order = publication.readingOrder
        try #require(order.count > 12, "the book has long chapters")
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "screen-size-\(UUID().uuidString)"))
        let cloud = CloudBook(fastHash: "screen-size", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")
        await app.library.merge([cloud])
        let entry = try #require(app.library.book("screen-size"))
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
        // 2 min is only a hang guard, kept on the clock (gatefold#751).
        var deadline = ContinuousClock.now + .seconds(120)
        while !model.pageReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(model.pageReady, "the reader finished opening its first page")
        let chapter = order[10]
        _ = await host.navigator.go(to: chapter, options: .init(animated: false))
        var web: WKWebView?
        var pageWidth = 0.0
        deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            let shown = Self.webViews(in: host.navigator.view).first {
                $0.window != nil && !$0.isHidden && !$0.isLoading && $0.url?.lastPathComponent == Self.file(chapter.href)
                    && $0.convert($0.bounds, to: host.navigator.view).intersects(host.navigator.view.bounds)
            }
            if let shown, host.screenNow() != nil,
               let width = (try? await shown.evaluateJavaScript("document.scrollingElement.scrollWidth")) as? NSNumber,
               abs(shown.scrollView.contentSize.width - CGFloat(width.doubleValue)) < 1 {
                web = shown
                pageWidth = width.doubleValue
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let scroll = try #require(web?.scrollView, "the chapter's page loaded, its scroll view as wide as the page")
        let viewport = scroll.bounds.width
        try #require(pageWidth >= 10 * Double(viewport), "the chapter is at least 10 screens long (\(pageWidth) of \(viewport) pt)")
        // The cover's size: one page across, as the web view held a one-page cover before this chapter. Held there for
        // the test, as WebKit leaves it on a web view whose new document hasn't reached its scroll view.
        scroll.contentSize.width = viewport
        let hold = scroll.observe(\.contentSize, options: [.new]) { s, _ in
            MainActor.assumeIsolated { if s.contentSize.width != viewport { s.contentSize.width = viewport } }
        }
        defer { hold.invalidate() }
        let now = host.screenNow()
        #expect(now == nil, "the screen was read off a scroll view still \(Int(viewport)) pt across, as \(now.map { "\(Int($0.scrollLeft)) of \(Int($0.scrollWidth)) pt" } ?? "-"), while the chapter is \(Int(pageWidth)) pt")
        // The open's lift check: it reads the screen and checks Readium's place against it.
        await host.checkReadiumAtOpenLift()
        let lift = host.openLiftScreenForTest
        #expect(lift.map { abs($0.scrollWidth - pageWidth) < 1 } ?? true,
                "the open's lift check took the screen as \(lift.map { "\(Int($0.scrollLeft)) of \(Int($0.scrollWidth)) pt" } ?? "-"), while the chapter is \(Int(pageWidth)) pt")
        // A jump's and a landing's check of the screen (`placeAsShown`), on the same read.
        let named = try #require(host.navigator.currentLocation).copy(locations: { $0.progression = 0.5 })
        let shown = model.placeAsShown(naming: named)
        #expect(shown == nil, "a jump's check named the screen \(shown.map { "\(Self.file($0.href.string)) @\($0.locations.progression ?? -1)" } ?? "-") off a scroll view still the cover's size")
    }

    /// WebKit sets its scroll view's content size on each commit of the page's layers, to the size it already has when
    /// nothing changed length. Each set cleared the scroll view's agreement with its document, and the screen read nil
    /// until the page answered again: a script's round trip, which on a starved runner takes seconds. Unit run
    /// 48049606503: the unfold's restore had placed his words, and the screen read just after it came back nil
    /// (`UnfoldRestoreHostTests`, line 69). A set to the same size changes nothing the screen is read from.
    @Test func aScrollViewSetAgainToTheSizeItHasIsStillReadAsHisScreen() async throws {
        let publication = try await HighlightTests.publication()
        let order = publication.readingOrder
        try #require(order.count > 12, "the book has long chapters")
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "screen-same-size-\(UUID().uuidString)"))
        let cloud = CloudBook(fastHash: "screen-same-size", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")
        await app.library.merge([cloud])
        let entry = try #require(app.library.book("screen-same-size"))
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
        // 2 min is only a hang guard, kept on the clock (gatefold#751).
        var deadline = ContinuousClock.now + .seconds(120)
        while !model.pageReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(model.pageReady, "the reader finished opening its first page")
        let chapter = order[10]
        _ = await host.navigator.go(to: chapter, options: .init(animated: false))
        var web: WKWebView?
        deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            let shown = Self.webViews(in: host.navigator.view).first {
                $0.window != nil && !$0.isHidden && !$0.isLoading && $0.url?.lastPathComponent == Self.file(chapter.href)
                    && $0.convert($0.bounds, to: host.navigator.view).intersects(host.navigator.view.bounds)
            }
            if let shown, host.screenNow() != nil {
                web = shown
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let scroll = try #require(web?.scrollView, "the chapter's page loaded and its screen was read")

        // WebKit's own sets, for the record: the page's layers commit as its scroll view moves a page on.
        var same = 0, changed = 0
        let count = scroll.observe(\.contentSize, options: [.old, .new]) { _, change in
            MainActor.assumeIsolated { if change.oldValue == change.newValue { same += 1 } else { changed += 1 } }
        }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x + scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
        try await Task.sleep(for: .seconds(2))
        count.invalidate()
        print("SAMESIZE WebKit set the scroll view's content size \(same) times to the size it had and \(changed) times to another, in 2 s after a move of a page")
        deadline = ContinuousClock.now + .seconds(30)
        while host.screenNow() == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(host.screenNow() != nil, "the screen was read again after the move")

        // A commit that changed no length: the scroll view set again to the size it has.
        scroll.contentSize = scroll.contentSize
        let now = host.screenNow()
        #expect(now != nil, "the scroll view set again to its own \(Int(scroll.contentSize.width)) pt read as no screen")
    }
}

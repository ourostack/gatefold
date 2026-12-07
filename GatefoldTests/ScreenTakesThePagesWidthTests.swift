import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// gatefold#1079, the cause: main run 47602411844 at e8ef39e0, "Unfold at 0.31 / Place" (job 145949887986). After an
/// early unfold the page had laid out at 39942 pt and its script said so ("the page, on answering, at [offset, width]
/// [5706,39942]"), while the scroll view still had 48501 pt from a layout before. The late look put the scroll view on his
/// words' spread by the scroll view's measure, 6657 of 48501 pt; once the scroll view took the page's 39942 pt, 6657 was
/// the spread after his (5706), and the reflow's check lost his words. A spread worked out from the scroll view's width
/// is the page's spread only once that width is the page's.
@MainActor @Suite(.serialized) struct ScreenTakesThePagesWidthTests {
    private static func webViews(in view: UIView) -> [WKWebView] {
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap(webViews)
    }

    private static func file(_ href: String) -> String { (href as NSString).lastPathComponent }

    /// A chapter at least 10 screens long, open on screen with its scroll view as wide as its page: `body` gets the host,
    /// that scroll view, the page's width, and a place a little way into the 7th screen.
    private func onALongChapter(_ body: @MainActor (ReaderHostController, UIScrollView, Double, Locator) async throws -> Void) async throws {
        let publication = try await HighlightTests.publication()
        let order = publication.readingOrder
        try #require(order.count > 12, "the book has long chapters")
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "screen-width-\(UUID().uuidString)"))
        let cloud = CloudBook(fastHash: "screen-width", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")
        await app.library.merge([cloud])
        let entry = try #require(app.library.book("screen-width"))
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
            // The screen readable off its scroll view (`screenNow`: no chapter loading, no Readium spinner), as it is
            // when a late look puts it on his spread; before that, `bringScreen` has nothing to move (red run 47619108964).
            if let shown, let now = host.screenNow(), ScreenPageGeometry.document(now.path, isChapter: chapter.href),
               await host.currentAnchor()?.0.text != nil,
               let width = (try? await shown.evaluateJavaScript("document.scrollingElement.scrollWidth")) as? NSNumber,
               abs(shown.scrollView.contentSize.width - CGFloat(width.doubleValue)) < 1 {
                web = shown
                pageWidth = width.doubleValue
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let scroll = try #require(web?.scrollView, "the chapter's page loaded, its scroll view as wide as the page")
        let viewport = Double(scroll.bounds.width)
        try #require(pageWidth >= 10 * viewport, "the chapter is at least 10 screens long (\(pageWidth) of \(viewport) pt)")
        // His words a little way into the 7th screen, as 0.144928 of 39942 pt was 87 pt into the 951 pt spread at 5706.
        let progression = 6.1 * viewport / pageWidth
        let place = try #require(host.navigator.currentLocation).copy(locations: { $0.progression = progression })
        try await body(host, scroll, pageWidth, place)
    }

    @Test func theScrollViewIsPutOnHisSpreadByThePagesWidthNotAWidthFromBefore() async throws {
        try await onALongChapter { host, scroll, pageWidth, place in
            let viewport = Double(scroll.bounds.width)
            let progression = try #require(place.locations.progression)
            // A layout from before leaves the scroll view wider than the page (48501 pt for the page's 39942), and it takes
            // the page's width a beat later, as WebKit's next commit gives it.
            scroll.contentSize.width = CGFloat(pageWidth * 48501 / 39942)
            let catchUp = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                scroll.contentSize.width = CGFloat(pageWidth)
            }
            let came = await host.bringScreen(to: place)
            let moved = Double(scroll.contentOffset.x)
            await catchUp.value
            let left = Double(scroll.contentOffset.x)
            print("SCREENWIDTH bringScreen \(came), the scroll view at \(Int(moved)) as it returned and \(Int(left)) once it took the page's \(Int(pageWidth)) pt (screen \(Int(viewport)) pt)")
            try #require(moved > 0, "bringScreen never moved the scroll view (\(came)); this test no longer sets up the failure")
            #expect(ScreenPageGeometry.shows(progression: progression, scrollWidth: pageWidth, scrollLeft: left, viewportWidth: viewport),
                    "the scroll view was put at \(Int(left)) of \(Int(pageWidth)) pt, screen \(Int((left / viewport).rounded())), not on his words' screen 6 (at \(Int(progression * pageWidth)) pt)")
        }
    }

    /// gatefold#1140: a change of the scroll view's size between its width agreeing with the page's and the screen's
    /// read clears the agreement (KVO), and the read is nil. `bringScreen` said the screen came, with the scroll view
    /// never moved: "SCREENWIDTH bringScreen true, the scroll view at 0 as it returned" (PR run 47817842620). It waits for
    /// the agreement again, and puts the scroll view on his words.
    @Test func aSizeChangeBeforeTheReadIsWaitedOutNotTakenAsCome() async throws {
        try await onALongChapter { host, scroll, pageWidth, place in
            let viewport = Double(scroll.bounds.width)
            let progression = try #require(place.locations.progression)
            let changes = Changes()
            host.afterTheScreenTookThePagesWidthForTest = { [weak scroll] in
                guard let scroll else { return }
                changes.count += 1
                // WebKit's next commit, at the size the page already has: the agreement is cleared all the same.
                scroll.contentSize.width += 1
                scroll.contentSize.width -= 1
            }
            defer { host.afterTheScreenTookThePagesWidthForTest = nil }
            let came = await host.bringScreen(to: place)
            let left = Double(scroll.contentOffset.x)
            print("SCREENWIDTH after a size change: bringScreen \(came), the scroll view at \(Int(left)) of \(Int(pageWidth)) pt (screen \(Int(viewport)) pt)")
            #expect(changes.count == 1, "the size changed between the width's agreement and the read")
            #expect(came, "the screen came")
            #expect(left > 0, "bringScreen moved the scroll view (it said \(came))")
            #expect(ScreenPageGeometry.shows(progression: progression, scrollWidth: pageWidth, scrollLeft: left, viewportWidth: viewport),
                    "the scroll view was put at \(Int(left)) of \(Int(pageWidth)) pt, not on his words' screen 6 (at \(Int(progression * pageWidth)) pt)")
        }
    }
}

/// How many times a unit test's hook ran.
@MainActor private final class Changes {
    var count = 0
}

import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// #109: a navigator taken out of the reader lets go of its web views, and with them their web content
/// processes. Every typography reflow retires the page counters (6 then, 3 now); when their web views stayed alive, one
/// Fine-Tune test left 187 web content processes (4.8 GB) on a 7 GB runner, and its UI queries timed out (#28).
@MainActor @Suite(.serialized, .ownWarmWebView) struct NavigatorReleaseTests {
    /// When this test began (Swift Testing makes the suite anew for each test): a failure that gave up on WebKit
    /// says whether the log since then shows the machine starving it.
    private let began = Date()
    private var starved: String { ProcessLog.starvedNote(since: began) }

    /// A weak hold on any object, to say which of a closed reader's parts outlive it.
    private final class Weakly {
        weak var object: AnyObject?
        init(_ object: AnyObject?) { self.object = object }
    }

    private final class Held {
        weak var web: UIView?
        init(_ web: UIView) { self.web = web }
    }

    /// Rides on a web view as an associated object, and signals as the web view is freed.
    private final class Gone {
        let signal: AsyncStream<Void>.Continuation
        init(_ signal: AsyncStream<Void>.Continuation) { self.signal = signal }
        deinit { signal.yield() }
    }

    /// Watches web views and waits for each one's release: the event itself, not a span of wall time,
    /// so a slow runner only makes the wait longer, never the verdict different.
    @MainActor private final class Releases {
        nonisolated(unsafe) private static let key = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
        private(set) var held: [Held] = []
        private let events: AsyncStream<Void>
        private let signal: AsyncStream<Void>.Continuation

        init() { (events, signal) = AsyncStream<Void>.makeStream() }

        func watch(_ webs: [UIView]) {
            // A web view a reader took from the one closed before it (gatefold#1084) is watched once.
            for web in webs where !held.contains(where: { $0.web === web }) {
                held.append(Held(web))
                objc_setAssociatedObject(web, Self.key, Gone(signal), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
        }

        /// Releases heard so far, across calls to `alive`.
        private var gone = 0

        /// How many watched web views are still alive once all but `leaving` of them have been freed, or once
        /// `hangGuard` has passed with more still held (only so a leak fails rather than hangs).
        func alive(leaving: Int = 0, hangGuard: Duration = .seconds(120)) async -> Int {
            let signal = self.signal
            // Only a guard that ran out ends the stream: one cancelled as its wait ended must leave it open for the next.
            let guardTask = Task {
                guard (try? await Task.sleep(for: hangGuard)) != nil else { return }
                signal.finish()
            }
            defer { guardTask.cancel() }
            if gone < held.count - leaving {
                for await _ in events {
                    gone += 1
                    if gone >= held.count - leaving { break }
                }
            }
            return held.filter { $0.web != nil }.count
        }
    }

    /// The view as it is on screen, drawn through the render server as the screen is.
    private static func render(_ view: UIView) -> CGImage? {
        UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }.cgImage
    }

    private static func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        bytes.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    /// Of a picture's pixels, the share that differ from its paper (its commonest colour): the page's ink.
    private static func ink(_ image: CGImage) -> Double {
        let p = pixels(image)
        var counts: [UInt32: Int] = [:]
        for i in stride(from: 0, to: p.count, by: 4 * 97) {
            counts[UInt32(p[i]) << 16 | UInt32(p[i + 1]) << 8 | UInt32(p[i + 2]), default: 0] += 1
        }
        guard let paper = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
        let rgb = [Int(paper >> 16 & 0xff), Int(paper >> 8 & 0xff), Int(paper & 0xff)]
        // Through the buffer, one comparison per channel: the test bundle is built without optimisation, where a closure
        // and a checked index per channel made each look take seconds (unit run 47995155956: 16.5 s from the page shown
        // to the close, then 7.4 s to the next round).
        let (r, g, b) = (rgb[0], rgb[1], rgb[2])
        let inked = p.withUnsafeBufferPointer { px in
            var n = 0
            for i in stride(from: 0, to: px.count, by: 4)
                where abs(Int(px[i]) - r) > 24 || abs(Int(px[i + 1]) - g) > 24 || abs(Int(px[i + 2]) - b) > 24 {
                n += 1
            }
            return n
        }
        return Double(inked) / Double(p.count / 4)
    }

    /// The share of pixels that differ between two pictures of the same size.
    private static func change(_ a: CGImage, _ b: CGImage) -> Double {
        let p = pixels(a), q = pixels(b)
        guard p.count == q.count else { return 1 }
        // As `ink`: through the buffers, one comparison per channel.
        let changed = p.withUnsafeBufferPointer { a in
            q.withUnsafeBufferPointer { b in
                var n = 0
                for i in stride(from: 0, to: a.count, by: 4)
                    where abs(Int(a[i]) - Int(b[i])) > 24 || abs(Int(a[i + 1]) - Int(b[i + 1])) > 24
                    || abs(Int(a[i + 2]) - Int(b[i + 2])) > 24 {
                    n += 1
                }
                return n
            }
        }
        return Double(changed) / Double(p.count / 4)
    }

    /// The page's web views as a failure finds them: still loading, and what they hold.
    private static func pageState(_ webs: [WKWebView]) -> String {
        "web views " + webs.map { "[loading \($0.isLoading), progress \(Int($0.estimatedProgress * 100))%, \($0.url?.lastPathComponent ?? "no page")]" }
            .joined(separator: " ")
    }

    private static func webViews(in view: UIView) -> [WKWebView] {
        if let web = view as? WKWebView { return [web] }
        return view.subviews.flatMap(webViews)
    }

    /// Retired once its page has loaded. This passed on Readium 3.11.1 before the fix too (run 42509490935):
    /// it guards the plain path; the mid-load case below is the one that leaked.
    /// The watch waits for each release however many times it is asked. Its first wait's hang guard, cancelled as that
    /// wait ended, still closed the stream of releases, so every later wait returned at once: a web view the memory
    /// warning freed a moment after it was posted counted as leaked (#1158's run 47912165014, gatefold#1161).
    @Test func aSecondWaitWaitsForAReleaseThatComesLater() async throws {
        let releases = Releases()
        var first: UIView? = UIView()
        var second: UIView? = UIView()
        releases.watch([first!, second!])
        first = nil
        let afterTheFirst = await releases.alive(leaving: 1)
        #expect(afterTheFirst == 1, "the first wait didn't see the first release")
        // Held only by this task, which lets go 200 ms after the second wait begins.
        Task { @MainActor [second] in
            try? await Task.sleep(for: .milliseconds(200))
            withExtendedLifetime(second) {}
        }
        second = nil
        let afterTheSecond = await releases.alive(hangGuard: .seconds(10))
        #expect(afterTheSecond == 0, "the second wait returned before the release that came 200 ms later")
    }

    @Test func retiredNavigatorsLetGoOfTheirWebViews() async throws {
        let publication = try await HighlightTests.publication()
        // In the app's scene, as the reader's window is.
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let releases = Releases()
        // Three rounds, as three reflows each retire the counters they started.
        for _ in 0..<3 {
            let navigator = try ReaderHostController.makeNavigator(publication: publication, at: nil, preferences: EPUBPreferences(), keep: OwnWarmWebView.keep)
            host.addChild(navigator)
            navigator.view.frame = host.view.bounds
            host.view.addSubview(navigator.view)
            navigator.didMove(toParent: host)
            var webs: [WKWebView] = []
            let made = HangGuard() // until it has one; 2 min on the clock is only a hang guard
            while webs.isEmpty, !made.hasPassed {
                try await Task.sleep(for: .milliseconds(100))
                webs = Self.webViews(in: navigator.view)
            }
            try #require(!webs.isEmpty, "the navigator made a web view\(starved)")
            releases.watch(webs)
            ReaderHostController.retire(navigator)
        }
        let alive = await releases.alive()
        #expect(alive == 0, "\(alive) of \(releases.held.count) retired web views are still alive\(starved)")
    }

    private final class Flag { var done = false }

    /// Retired mid-load, with a script waiting for the page to load (the standby's `ready`, or a counter on a
    /// chapter still loading): the web views go too. Readium kept the waiter, and with it the page, forever.
    @Test func aNavigatorRetiredMidLoadLetsGoOfItsWebViews() async throws {
        let publication = try await HighlightTests.publication()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let releases = Releases()
        var waited = 0
        for _ in 0..<3 {
            let navigator = try ReaderHostController.makeNavigator(publication: publication, at: nil, preferences: EPUBPreferences(), keep: OwnWarmWebView.keep)
            host.addChild(navigator)
            navigator.view.frame = host.view.bounds
            host.view.addSubview(navigator.view)
            navigator.didMove(toParent: host)
            var webs: [WKWebView] = []
            let made = HangGuard() // until it has one; 2 min on the clock is only a hang guard
            while webs.isEmpty, !made.hasPassed {
                try await Task.sleep(for: .milliseconds(5))
                webs = Self.webViews(in: navigator.view)
            }
            try #require(!webs.isEmpty, "the navigator made a web view\(starved)")
            releases.watch(webs)
            let flag = Flag()
            Task { @MainActor in
                _ = await navigator.evaluateJavaScript("1")
                flag.done = true
            }
            for _ in 0..<3 { await Task.yield() }
            if !flag.done { waited += 1 }
            ReaderHostController.retire(navigator)
        }
        // A page that loaded before its script asked proves nothing about the waiter.
        try #require(waited > 0, "no script was left waiting on a page still loading")
        let alive = await releases.alive()
        #expect(alive == 0, "\(alive) of \(releases.held.count) web views retired mid-load are still alive (\(waited) waited)\(starved)")
    }

    /// #275: a reader closed before its page has been drawn even once still leaves a picture in the page's place.
    /// The page's own snapshot needs a drawn page (UIKit logs "has not been rendered at least once"), so a close
    /// in that first moment, as on CI's loaded runner 350 ms after the open, left the page's place empty.
    @Test func aReaderClosedBeforeItsFirstFrameStillLeavesAPicture() async throws {
        let publication = try await HighlightTests.publication()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "first-frame-\(UUID().uuidString)"))
        let cloud = CloudBook(fastHash: "first-frame", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")
        await app.library.merge([cloud])
        let entry = try #require(app.library.book("first-frame"))
        let model = ReaderModel(book: entry, publication: publication, app: app)
        let host = try #require(model.hostController)
        // Shown and closed in one turn of the main thread: no frame is drawn between the two.
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        try #require(host.navigator.viewIfLoaded != nil, "the reader's page is in its view")
        model.close()
        let picture = try #require(host.closePicture, "the reader closed before its first frame shows a picture of its page")
        #expect(host.view.subviews.last === picture, "over everything the reader draws")
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
    }

    /// Open a book, close it, and the close itself retires its page, so the page's web views go: three times
    /// over, as he opens and closes books in a session.
    @Test func aClosedReaderLetsGoOfItsWebViews() async throws {
        let keep = try OwnWarmWebView.keep
        let publication = try await HighlightTests.publication()
        // In the app's scene, as the reader's window is.
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let releases = Releases()
        let pictures = Releases()
        // Kept alive to the end, so the web views go because the close retired them, not because the model did.
        var models: [ReaderModel?] = []
        // Each closed reader's parts, held weakly, so a leak says which part outlived it.
        var parts: [(String, Weakly)] = []
        func outliving() -> String {
            parts.filter { $0.1.object != nil }.map(\.0).joined(separator: ", ")
        }
        for round in 0..<3 {
            let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "release-\(UUID().uuidString)"))
            let cloud = CloudBook(fastHash: "release-\(round)", name: "pride-and-prejudice.epub", title: "Pride and Prejudice")
            await app.library.merge([cloud])
            let entry = try #require(app.library.book("release-\(round)"))
            var model: ReaderModel? = ReaderModel(book: entry, publication: publication, app: app)
            let host = try #require(model?.hostController)
            // As SwiftUI shows the reader: a child controller whose view is in the window.
            root.addChild(host)
            host.view.frame = root.view.bounds
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
            var webs: [WKWebView] = []
            let made = HangGuard() // until it has one; 2 min on the clock is only a hang guard
            while webs.isEmpty, !made.hasPassed {
                try await Task.sleep(for: .milliseconds(100))
                webs = Self.webViews(in: host.view)
            }
            try #require(!webs.isEmpty, "the reader made a web view\(starved)")
            releases.watch(webs)
            // The first round films the close's own frame: the page drawn, then the picture in its place.
            var before: CGImage?
            if round == 0, let model {
                // Until the reader says its page is shown (`pageReady`, its own signal, not a guess from pixels): on a
                // starved runner the shots before it came back blank and ran out the guard (main 504762c8, run
                // 46337663533: 12 shots, 12 blank, with WebKit's page process 10.2 s to launch and then unresponsive).
                // 2 min on the clock is only a hang guard.
                let shown = HangGuard()
                while !model.pageReady, !shown.hasPassed { try await Task.sleep(for: .milliseconds(100)) }
                try #require(model.pageReady, "the reader showed its page before the close: \(Self.pageState(webs))\(starved)")
                // Then until two shots in a row agree, so no fade is caught midway: the page is up, so this is the
                // page settling, not the page loading.
                var last: CGImage?
                var shots = 0, blank = 0, leastChange = 1.0
                let still = HangGuard()
                while !still.hasPassed {
                    shots += 1
                    if let shot = Self.render(host.view), Self.ink(shot) > 0.005 {
                        if let last {
                            let change = Self.change(last, shot)
                            leastChange = min(leastChange, change)
                            if change < 0.01 { before = shot; break }
                        }
                        last = shot
                    } else {
                        blank += 1
                        last = nil
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                try #require(before != nil, "the shown page drew and held still before the close: \(shots) shots, \(blank) blank or not rendered, least change \(String(format: "%.3f", leastChange)); \(Self.pageState(webs))\(starved)")
            }
            // As the app closes it: the model first, then SwiftUI takes the reader off screen.
            model?.close()
            if let before {
                let after = try #require(Self.render(host.view))
                let changed = Self.change(before, after)
                #expect(changed < 0.01, "the close left the page drawn: \(Int(changed * 1000)) per mille of pixels changed (ink \(Int(Self.ink(before) * 1000)) to \(Int(Self.ink(after) * 1000)) per mille)")
            }
            // The picture that holds the screen as the reader leaves: freed with the reader.
            let picture = try #require(host.closePicture, "the closed reader shows a picture of its page")
            #expect(host.view.subviews.last === picture, "over everything the reader draws")
            pictures.watch([picture])
            parts += [("host \(round)", Weakly(host)), ("navigator \(round)", Weakly(host.navigator)),
                      ("model \(round)", Weakly(model)), ("host view \(round)", Weakly(host.view))]
            // Retired by the close itself, at once and with the reader still on screen: not by a view
            // lifecycle call (which came after the removal in CI run 42513920212), nor by the model going away.
            #expect(host.navigator.parent == nil, "the closed reader's navigator is retired")
            #expect(host.navigator.viewIfLoaded?.subviews.isEmpty ?? true, "and its pagination view is out of it (not proof that no page is made later: #116)")
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
            models.append(model)
            model = nil
        }
        // All but one: the last closed reader handed its page's web view on to the next book's first spread, and
        // Readium keeps it until a book takes it (gatefold#1084). Each round's reader took the one before's.
        let alive = await releases.alive(leaving: 1)
        #expect(alive == 1, "\(alive) of \(releases.held.count) closed readers' web views are still alive\(starved)")
        #expect(keep.isKept, "the last closed reader kept no web view for the next book")
        do {
            // Held only in here: the memory warning below must find nothing of the test's holding it.
            let kept = releases.held.first { $0.web != nil }?.web
            #expect(kept != nil && kept === keep.prewarm(), "the one alive isn't the one kept for the next book")
        }
        withExtendedLifetime(models) {}
        // Then the readers go, and with them the pictures that stood in for their pages: the web view kept for the next
        // book holds nothing of theirs.
        try #require(!pictures.held.isEmpty, "a closed reader on screen put a picture in its page's place")
        models.removeAll()
        let pictured = await pictures.alive()
        #expect(pictured == 0, "\(pictured) of \(pictures.held.count) close pictures outlived their readers; alive: \(outliving())")
        // And the kept one goes as a memory warning lets it go (Readium's `aMemoryWarningLetsAKeepOfItsOwnGo`), leaving
        // nothing of the readers' alive. Not the warning itself: every keep hears it, and it emptied the keeps of the
        // tests running beside this one.
        keep.release()
        let left = await releases.alive()
        #expect(left == 0, "a memory warning left \(left) closed readers' web views alive (a web view kept: \(keep.isKept)); alive: \(outliving())\(starved)")
    }
}

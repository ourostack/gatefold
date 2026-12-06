import GatefoldCore
import UIKit
import WebKit

/// Catches a turn zone's tap before WebKit's own tap sees it (`TurnZoneCatch`). WebKit's single tap made the page's
/// web view first responder on every tap's turn, 590 ms of main's time over six turns on CI's iPad (gatefold probe
/// run 46350457539), and did nothing else a turn needs: the turn comes from the page's touches, which still reach
/// the page and Readium's tap observer. Each web view's single tap waits on this one, which only takes a touch the
/// page has no use for, so every other tap goes to WebKit as before.
@MainActor final class TurnZoneTaps: NSObject, UIGestureRecognizerDelegate {
    private(set) lazy var recognizer: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(caught(_:)))
        // It only stands in front of WebKit's own tap: the page's touches go on to the page.
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        return tap
    }()

    /// What a touch at this point in the recognizer's view is.
    private let verdict: (CGPoint) -> TurnZoneCatch.Verdict
    /// WebKit taps already waiting on this one, held weakly: a chapter's web view goes, and a new one's tap may take
    /// its address.
    private let bound = NSHashTable<UIGestureRecognizer>.weakObjects()
    /// The touch the catch took, and when it went down (`UITouch.timestamp`, the system's uptime).
    private weak var touch: UITouch?
    private var touchBegan: TimeInterval?
    private(set) var caughtCount = 0
    private(set) var pageCount = 0
    var onCount: (() -> Void)?

    init(verdict: @escaping (CGPoint) -> TurnZoneCatch.Verdict) {
        self.verdict = verdict
    }

    /// Makes the single tap of every web view under `root` wait on this one. Readium makes a web view for each
    /// chapter as it comes near, so this runs as each page comes up.
    func bindWebViews(in root: UIView) {
        var found = 0
        func walk(_ view: UIView) {
            if String(describing: type(of: view)).hasPrefix("WKContentView") {
                for tap in view.gestureRecognizers ?? [] where Self.isWebKitsSingleTap(tap) {
                    found += 1
                    guard !bound.contains(tap) else { continue }
                    bound.add(tap)
                    tap.require(toFail: recognizer)
                }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        if found == 0, !root.subviews.isEmpty, !warnedNoTap {
            warnedNoTap = true
            readerLog.notice("turn-zone taps: no WebKit single tap found; WebKit keeps every tap")
        }
    }

    private var warnedNoTap = false

    /// WebKit's single tap, the one that makes its page first responder (`-[WKContentView _singleTapRecognized:]`).
    static func isWebKitsSingleTap(_ recognizer: UIGestureRecognizer) -> Bool {
        String(describing: type(of: recognizer)) == "WKSyntheticTapGestureRecognizer"
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: gestureRecognizer.view)
        let verdict = verdict(point)
        switch verdict {
        case .caught:
            self.touch = touch
            touchBegan = touch.timestamp
            return true
        case .page(.middle), .page(.scrolling): return false
        case let .page(reason):
            pageCount += 1
            onCount?()
            readerLog.notice("turn-zone tap: the page's (\(reason.rawValue, privacy: .public)) at x \(Int(point.x), privacy: .public) y \(Int(point.y), privacy: .public)")
            return false
        }
    }

    /// A tap recognizes as its finger lifts: one held as long as a long press is WebKit's (a selection), so the
    /// catch fails and WebKit's own recognizers have it.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let began = touchBegan else { return true }
        // From down to lift: the touch's timestamp is its last phase's, so a busy main thread that reaches this late
        // doesn't make a quick tap look held.
        let held = (touch?.timestamp ?? ProcessInfo.processInfo.systemUptime) - began
        guard TurnZoneCatch.isTap(heldFor: held) else {
            readerLog.notice("turn-zone tap: a press held \(Int(held * 1000), privacy: .public) ms is the page's")
            return false
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Alongside everything but WebKit's single tap, which waits on it.
        !Self.isWebKitsSingleTap(other)
    }

    @objc private func caught(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended else { return }
        caughtCount += 1
        onCount?()
        let point = tap.location(in: tap.view)
        readerLog.notice("turn-zone tap: caught before WebKit's at x \(Int(point.x), privacy: .public) y \(Int(point.y), privacy: .public)")
    }
}

extension TurnZoneTaps {
    /// Whether `web` shows in `host`: shown, not faded out, and over some of it.
    static func isOnScreen(_ web: WKWebView, in host: UIView) -> Bool {
        !web.isHidden && web.alpha > 0.01 && web.isDescendant(of: host) && web.convert(web.bounds, to: host).intersects(host.bounds)
    }

    /// How long a page has to say where its links and highlights are: it answers within two frames, or 100 ms on a
    /// page that gets none, unless its process is suspended (out of every window, as a closed book's is), when it
    /// never does (`PageCalls`).
    static let hitMapLimit: Duration = .seconds(5)

    /// The page's links and highlights on screen, from each visible web view, in `host`'s coordinates: what a finger
    /// in a turn zone must still reach, each with whether it is a link to a place in the book. Nil when a page can't be
    /// read (a zoomed fixed-layout page, a script that fails, or `calls` ended first: its reader closed).
    static func readHitMap(in host: UIView, watch: PageMoveWatch? = nil,
                           calls: PageCalls? = nil) async -> [(rect: CGRect, inBook: Bool)]? {
        let calls = calls ?? PageCalls()
        var webs: [WKWebView] = []
        func walk(_ v: UIView) {
            if let web = v as? WKWebView {
                if isOnScreen(web, in: host) { webs.append(web) }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        guard !webs.isEmpty else { return nil }
        var rects: [(rect: CGRect, inBook: Bool)] = []
        for web in webs {
            watch?.watch(web)
            // Client rects are in CSS pixels; only an unzoomed page's are its points.
            guard abs(web.scrollView.zoomScale - 1) < 0.001,
                  let json = await calls.ask("hit map", web, ReaderJS.hitMap, arguments: ["watch": watch != nil],
                                             within: hitMapLimit, { $0 as? String }),
                  let quads = try? JSONDecoder().decode([[Double]].self, from: Data(json.utf8)) else { return nil }
            for q in quads where q.count == 5 {
                let p0 = web.convert(CGPoint(x: q[0], y: q[1]), to: host)
                let p1 = web.convert(CGPoint(x: q[2], y: q[3]), to: host)
                rects.append((CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y), q[4] == 1))
            }
        }
        return rects
    }
}

/// Hears a page say its content moved after its hit map was read: a picture or a font that loads late, or a script
/// that changes the page, can move a link without changing anything the map's key holds. The page says so from
/// observers the map's read leaves behind (`ReaderJS.hitMap`), once a frame at most.
@MainActor final class PageMoveWatch: NSObject, WKScriptMessageHandler {
    static let name = "gatefoldMoved"
    private let onMove: (WKWebView) -> Void

    init(onMove: @escaping (WKWebView) -> Void) {
        self.onMove = onMove
    }

    /// Lets `web`'s page say it moved, at every read: Readium hands a web view to the next chapter with every handler
    /// taken off (`prepareForReuse`), so one added once is gone by the next chapter. A name added twice throws, so the
    /// old one goes first (taking off a name that isn't there does nothing).
    func watch(_ web: WKWebView) {
        let controller = web.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.name, contentWorld: .page)
        // The controller holds its handler strongly; the handler holds nothing of the page.
        controller.add(WeakHandler(self), contentWorld: .page, name: Self.name)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web = message.webView else { return }
        onMove(web)
    }

    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: PageMoveWatch?
        init(_ target: PageMoveWatch) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { target?.userContentController(controller, didReceive: message) }
        }
    }
}

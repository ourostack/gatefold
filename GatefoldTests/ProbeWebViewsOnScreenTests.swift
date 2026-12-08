import Testing
import UIKit
import WebKit
@testable import Gatefold

/// UI tests' probes ask only the web views he can see. The chapter kept beside the page (#1142) sits off screen in a web
/// view whose new page process is still launching or loading, and a script sent to it waits for that: the underline
/// probe asked it first and stood still for over 3 s, so `reader.underline` was still empty, or still its 0 from before
/// the mark, when the test read it, with "Darcy's" marked on the page (main run 47887912628, probe run 47917674061).
@MainActor struct ProbeWebViewsOnScreenTests {
    @Test func aWebViewOffScreenIsNotAsked() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 466, height: 543))
        let page = WKWebView(frame: host.bounds)
        let kept = WKWebView(frame: host.bounds.offsetBy(dx: -466, dy: 0))
        host.addSubview(kept)
        host.addSubview(page)
        #expect(ReaderHostController.webViewsOnScreen(in: host) == [page])
    }

    @Test func aHiddenOrClearWebViewIsNotAsked() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 466, height: 543))
        let page = WKWebView(frame: host.bounds)
        let hidden = WKWebView(frame: host.bounds)
        hidden.isHidden = true
        let clear = WKWebView(frame: host.bounds)
        clear.alpha = 0
        [hidden, clear, page].forEach(host.addSubview)
        #expect(ReaderHostController.webViewsOnScreen(in: host) == [page])
    }
}

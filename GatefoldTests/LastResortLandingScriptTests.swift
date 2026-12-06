import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// Where the last resort's landing script says it took the page (`ReaderHostController.landingScript`). Right after a
/// script's scroll, WebKit lays the page out at the new place at once, but its `scrollX` can still say the old one until
/// its next scroll event. In #1097's red run (47699752864 attempt 2) Readium's `scrollToId` moved the page to 4194, his
/// anchor's box read 24, and `scrollX` in the same turn said 0. The landing took 0 as where the page went, waited for
/// the scroll view to reach 0, where it already was, and the page was revealed at its chapter's head. WebKit's late
/// `scrollX` can't be made to come on demand, so the page's scroll here sets `scrollX` back to 0 after it scrolls
/// (`scrollX` is replaceable), as WebKit's still said.
@MainActor
@Suite(.serialized)
struct LastResortLandingScriptTests {
    /// A page 466 wide and 23766 across, his anchor 4218 in: on the tenth page, 24 from its left edge, as in the red run.
    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
    <style>html, body { margin: 0; height: 100%; } body { width: 23766px; position: relative; }
    #a { position: absolute; left: 4218px; top: 40px; }</style></head>
    <body><span id="a">Chapter IX</span></body></html>
    """

    private func show() async throws -> (WKWebView, UIWindow) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let web = WKWebView(frame: window.bounds)
        window.addSubview(web)
        window.isHidden = false
        web.loadHTMLString(Self.page, baseURL: nil)
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if (try? await web.evaluateJavaScript("document.readyState === 'complete' && !!document.getElementById('a')")) as? Bool == true { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return (web, window)
    }

    private func land(_ web: WKWebView, reached: String) async throws -> [Any] {
        // Readium's scroll, its scrollX still saying the page's old place in the same turn.
        let scroll = "(function(){ document.scrollingElement.scrollLeft = 4194; window.scrollX = 0; return true; })()"
        let script = ReaderHostController.landingScript(anchor: "document.getElementById('a')", scroll: scroll, reached: reached)
        let json = try #require(try await web.evaluateJavaScript("JSON.stringify(\(script))") as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any])
    }

    @Test func aScrollWhoseScrollXStillSaysTheOldPlaceLandsWhereItsLayoutIs() async throws {
        let (web, window) = try await show()
        defer { window.isHidden = true }
        let read = try await land(web, reached: ReaderHostController.pageScrollInLayout(across: true, rtl: false))
        let landed = (read.first as? NSNumber)?.doubleValue
        let box = (read.dropFirst(2).first as? NSNumber)?.doubleValue
        #expect(box == 24, "his anchor's box after the scroll: \(read)")
        let after = read.dropFirst(9).first as? [Any]
        #expect((after?.first as? NSNumber)?.doubleValue == 0, "the page's scrollX still said its old place: \(read)")
        #expect(landed == 4194, "the landing took where the page's layout is, not its scrollX: \(read)")
    }

    /// The page's scroll in its layout's terms, across and down, is the page's scroll once nothing is late.
    @Test func thePagesScrollInItsLayoutIsItsScrollOnceNothingIsLate() async throws {
        let (web, window) = try await show()
        defer { window.isHidden = true }
        _ = try await web.evaluateJavaScript("document.scrollingElement.scrollLeft = 932; 0")
        let across = try await web.evaluateJavaScript(ReaderHostController.pageScrollInLayout(across: true, rtl: false)) as? Double
        let down = try await web.evaluateJavaScript(ReaderHostController.pageScrollInLayout(across: false, rtl: false)) as? Double
        #expect(across == 932)
        #expect(down == 0)
        #expect(ReaderHostController.pageScrollInLayout(across: true, rtl: true) == "window.scrollX")
    }
}

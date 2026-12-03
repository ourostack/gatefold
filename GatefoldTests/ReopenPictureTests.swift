import Foundation
import GatefoldCore
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The reopen picture is drawn on main each time Gatefold stops being active: a pull of Control Center, a banner, the
/// app switcher. Drawn from the window's layer tree, it took 3.4 to 6 s on CI's iPad (the shelf under the reader's
/// cover and its shadows blurred on the CPU, in extended range), and left the page's web view bare, so a second
/// snapshot of the page and a composite were needed too (gatefold#850).
@MainActor
@Suite(.serialized)
struct ReopenPictureTests {
    private static let paper = ReaderTheme.vellum.uiBackground

    /// A page of large black words on the vellum paper.
    private static let page = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, user-scalable=no">
    <style>body { margin: 12px; background: #\(hex(paper)); color: #000; font: bold 30px/36px Georgia, serif; }</style>
    </head><body><p>\(String(repeating: "Call me Ishmael. Some years ago, never mind how long precisely. ", count: 8))</p></body></html>
    """

    private static func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    /// A layer that counts its drawings: one of the shelf's, under the reader's cover.
    private final class CountedLayer: CALayer {
        nonisolated(unsafe) static var drawings = 0
        override func draw(in ctx: CGContext) { Self.drawings += 1 }
    }

    /// What the signature makes of `rect` (in points) of `image`: "black", "bare" (paper only) or "words".
    private func looks(_ image: UIImage, in rect: CGRect) -> String {
        let s = image.scale
        guard let cg = image.cgImage?.cropping(to: CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s)),
              let signature = PageSignature(cg) else { return "undrawn" }
        let paper = PageSignature.rgb(Self.paper)
        return signature.isBlack(paper: paper) ? "black" : signature.isBare(paper: paper) ? "bare" : "words"
    }

    /// The picture is what the screen shows, copied: nothing in the window is drawn again for it on the CPU, not the
    /// shelf under the reader's cover nor its shadows. It holds the page's words, so no second snapshot of the page is
    /// needed; and it is drawn in standard range, 8 bits a channel, as the screen shows the paper.
    @Test func theWindowsPictureCopiesTheScreenAndDrawsNothingAgain() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 200, width: 320, height: 240)
        window.backgroundColor = Self.paper
        // The shelf, with a shadowed cover on it, under the reader's opaque cover.
        let shelf = UIView(frame: window.bounds)
        let counted = CountedLayer()
        counted.frame = CGRect(x: 40, y: 40, width: 120, height: 160)
        counted.shadowOpacity = 0.12
        counted.shadowRadius = 12
        shelf.layer.addSublayer(counted)
        window.addSubview(shelf)
        let reader = UIView(frame: window.bounds)
        reader.backgroundColor = Self.paper
        reader.isOpaque = true
        window.addSubview(reader)
        let frame = CGRect(x: 20, y: 20, width: 280, height: 200)
        let web = WKWebView(frame: frame)
        web.isOpaque = false
        web.backgroundColor = Self.paper
        web.scrollView.contentInsetAdjustmentBehavior = .never
        reader.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(Self.page, baseURL: nil)
        }
        // On screen: the page's own snapshot shows its words.
        var shown = "undrawn"
        for _ in 0..<50 {
            if let image = try? await web.takeSnapshot(configuration: nil) {
                shown = looks(image, in: CGRect(origin: .zero, size: frame.size))
                if shown == "words" { break }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try #require(shown == "words", "the page never showed its words on screen: \(shown)")
        try? await Task.sleep(for: .milliseconds(200))

        // The shelf's cover has not been drawn yet: anything drawing the window's layers draws it now.
        counted.setNeedsDisplay()
        CountedLayer.drawings = 0
        let picture = try #require(ReopenSnapshot.windowPicture(of: window))
        #expect(CountedLayer.drawings == 0, "the picture drew the shelf under the reader's cover again, \(CountedLayer.drawings) times")
        #expect(picture.size == window.bounds.size)
        #expect(looks(picture, in: frame) == "words", "the window's picture shows the page's words, as the screen does")
        #expect(picture.cgImage?.bitsPerComponent == 8, "drawn in standard range: \(picture.cgImage?.bitsPerComponent ?? 0) bits a channel")
    }
}

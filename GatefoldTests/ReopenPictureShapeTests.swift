import SwiftUI
import Testing
import UIKit
@testable import Gatefold

/// The reopen picture keeps his page's shape in every frame of a turn of the iPad (gatefold#1018). The turn animates
/// the picture's frame from the upright window's shape to the turned one's, and a picture drawn into its layer at one
/// size showed stretched while that frame moved: 1.279 times as wide to tall in main run 47424842351, until the
/// drawing at the new size landed. Held as the layer's own image, fitted to whatever frame the layer has, it can't be.
@MainActor
struct ReopenPictureShapeTests {
    /// A layer whose own image is `image`, if any, under `view`.
    private func layer(showing image: CGImage, in view: UIView) -> CALayer? {
        func find(_ layer: CALayer) -> CALayer? {
            // The image itself or a copy UIKit decoded from it: the picture's pixels, whole.
            if let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID,
               (contents as! CGImage).width == image.width, (contents as! CGImage).height == image.height { return layer }
            return layer.sublayers?.lazy.compactMap(find).first
        }
        return find(view.layer)
    }

    @Test func thePictureIsFittedToItsFrameInEveryFrameOfATurn() async throws {
        let size = CGSize(width: 300, height: 400)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill(); ctx.fill(CGRect(x: 40, y: 40, width: 220, height: 320))
        }
        let cg = try #require(image.cgImage)
        let host = UIHostingController(rootView: ReopenPictureView(image: image))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // The iPad turned: the window takes the other shape.
        window.frame = CGRect(x: 0, y: 0, width: size.height, height: size.width)
        var shown: CALayer?
        for _ in 0..<40 where shown == nil {
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            shown = layer(showing: cg, in: host.view)
        }
        let picture = try #require(shown, "no layer holds the picture itself, so a frame of the turn can show a drawing of it at another size")
        #expect(picture.contentsGravity == .resizeAspect, "the picture is fitted to its layer's frame as that frame moves, not stretched: \(picture.contentsGravity.rawValue)")
    }
}

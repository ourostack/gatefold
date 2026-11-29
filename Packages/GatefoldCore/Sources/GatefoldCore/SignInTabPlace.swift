#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif

/// Where the sign-in tab stands while he reads, and how it sits in that frame: in the running head's own place, which
/// it takes over until the ask goes (the head comes back then), so it is in the page's top margin, clear of the camera
/// and of every line (gatefold#654). Beside the camera, the head's side of it, at the leading edge; else in the last
/// page's head band, centred. Only where neither band holds it whole (a scrolling page, a margin set too small) does
/// it float at the top centre, over text he can scroll or turn out from under it, or put away with its cross. A
/// tabletop page fills the screen, so there it stands as on a flat single page (#638).
public enum SignInTabPlace {
    public enum Alignment: Sendable { case leading, center }

    /// - Parameters:
    ///   - camera: the camera's band at the screen's top, if there is one.
    ///   - textTop: where the page's first line starts.
    ///   - headBand: the height of the band above the first line that the running head stands in.
    ///   - slipTop: where a floating slip's top goes.
    public static func place(layout: ReaderLayout, camera: CGRect?, textTop: CGFloat, headBand: CGFloat, scrolling: Bool,
                             screenWidth: CGFloat, slipTop: CGFloat, tabHeight: CGFloat) -> (frame: CGRect, alignment: Alignment) {
        let side: CGFloat = 24, gap: CGFloat = 2
        let frame = layout.pageFrame
        // Centred in the camera's band, the glass ends half its height below the band's middle.
        if !scrolling, let camera, camera.midY + tabHeight / 2 + gap <= textTop {
            let left = (frame.minX + side, min(frame.maxX - side, camera.minX - 14))
            let right = (max(frame.minX + side, camera.maxX + 14), frame.maxX - side)
            let (start, end) = left.1 - left.0 >= right.1 - right.0 ? left : right
            return (CGRect(x: start, y: camera.minY, width: max(0, end - start), height: camera.height), .leading)
        }
        if !scrolling, headBand >= tabHeight + 2 * gap {
            let last = layout.gutter.map { g in CGRect(x: g.midX, y: frame.minY, width: frame.maxX - g.midX, height: frame.height) } ?? frame
            return (CGRect(x: last.minX + 48, y: last.minY, width: max(0, last.width - 96), height: headBand), .center)
        }
        let width = min(screenWidth - 32, 160)
        return (CGRect(x: (screenWidth - width) / 2, y: slipTop, width: width, height: 44), .center)
    }
}

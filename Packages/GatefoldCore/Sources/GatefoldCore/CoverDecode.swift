#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

/// A cover read from disk ready to draw: decoded, no larger than it is drawn, in the pixel format the screen takes.
///
/// `UIImage(contentsOfFile:)` decodes nothing: the JPEG was decoded on main the first time the shelf drew it, inside
/// RenderBox's commit (`RB::TextureCache::prepare_cgimage` → `AppleJPEGReadPlugin`), which held main 181 s in all over
/// 94 holds of 1 s or more in 7 main runs, most just after "shelf placement" (desk evidence jank-rank,
/// main-holds-by-view-2026-12-04.md). Read this way, off main, nothing is left to decode when it is drawn.
public enum CoverDecode {
    /// The image in `url`, its longer side at most `maxPixelSize` (never scaled up), decoded into a 32-bit bitmap in the
    /// screen's own order (BGRA, little-endian, alpha premultiplied first), or nil when it isn't an image.
    public static func decoded(contentsOf url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let read = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return drawn(read)
    }

    /// `image` drawn into a bitmap in ``isDisplayReady``'s format, so whoever draws it next finds pixels, not a file.
    public static func drawn(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// Whether `image` is in the format ``decoded(contentsOf:maxPixelSize:)`` draws into. An image straight from a JPEG
    /// (`UIImage(contentsOfFile:)`, `CGImageSourceCreateImageAtIndex`) is not: ImageIO hands it over as 8-bit RGB in
    /// big-endian order, to be decoded when first drawn.
    public static func isDisplayReady(_ image: CGImage) -> Bool {
        image.bitsPerPixel == 32 && image.bitmapInfo.contains(.byteOrder32Little)
            && image.alphaInfo == .premultipliedFirst
    }

    private static let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                                                 | CGImageAlphaInfo.premultipliedFirst.rawValue)
}
#endif

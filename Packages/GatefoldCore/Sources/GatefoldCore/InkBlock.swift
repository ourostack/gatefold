/// The block of words in a grey picture of the screen: the box around its ink. A page's words keep the block's shape
/// however large it is drawn, so a picture of his page drawn into a frame of another shape (the iPad turned under it)
/// shows as a block of another shape, stretched (gatefold#970).
public enum InkBlock {
    /// Darker than the running head's grey: ink.
    public static let ink: UInt8 = 90

    /// The block's width over its height in `gray` (one byte a pixel, `width` a row), from the rows and columns with
    /// at least two pixels of ink; nil when there is no block (a blank picture).
    public static func ratio(gray: [UInt8], width: Int, height: Int) -> Double? {
        guard width > 0, height > 0, gray.count >= width * height else { return nil }
        var rows = [Int](repeating: 0, count: height), cols = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where gray[y * width + x] < ink {
                rows[y] += 1
                cols[x] += 1
            }
        }
        guard let top = rows.firstIndex(where: { $0 >= 2 }), let bottom = rows.lastIndex(where: { $0 >= 2 }),
              let left = cols.firstIndex(where: { $0 >= 2 }), let right = cols.lastIndex(where: { $0 >= 2 }),
              bottom > top, right > left else { return nil }
        return Double(right - left + 1) / Double(bottom - top + 1)
    }

    /// How far a drawing of the page may change its block's shape: stretched into the turned iPad it was 2.3 times
    /// (probe run 47291203680).
    public static let tolerance = 0.08

    /// Whether a block `ratio` wide to tall is the page's own block, `of`, at another size.
    public static func keepsShape(_ ratio: Double, of picture: Double) -> Bool {
        picture > 0 && abs(ratio / picture - 1) <= tolerance
    }
}

#if canImport(CoreGraphics)
import CoreGraphics

extension InkBlock {
    /// Points along the screen's bottom edge left out of a screenshot's block: the home indicator, drawn by iOS in
    /// black or white as the page beneath asks, is no word of the page. Black, it stretched the block of a correct
    /// picture to the screen's bottom (fix-verify run 47333848734, its second reopen).
    public static let homeIndicator = 24.0

    /// The block of words in a picture of the screen `points` in size, drawn by `draw` into a grey context of one
    /// pixel a point whose origin is its top left (as UIKit draws), `leavingOutBottom` points along its bottom edge
    /// left out. One pixel a point keeps a line of words as dark as the screen shows it, upright or turned: drawn 400
    /// pixels wide, the turned iPad's 1376 points, its words were too light to be ink, a correct picture read as
    /// blank (fix-verify run 47333848734).
    public static func ratio(points: CGSize, leavingOutBottom bottom: Double = 0,
                             draw: (CGContext, CGRect) -> Void) -> Double? {
        let w = Int(points.width.rounded()), h = Int(points.height.rounded())
        let kept = h - Int(bottom.rounded())
        guard w > 0, kept > 0 else { return nil }
        var gray = [UInt8](repeating: 255, count: w * h)
        let drawn: Bool = gray.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            draw(ctx, CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? ratio(gray: Array(gray[0..<(w * kept)]), width: w, height: kept) : nil
    }
}
#endif

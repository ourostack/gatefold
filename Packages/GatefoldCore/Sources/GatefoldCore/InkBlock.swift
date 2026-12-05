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
        let corners = screenCorners(gray: gray, width: width, height: height)
        var rows = [Int](repeating: 0, count: height), cols = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where gray[y * width + x] < ink && !corners.contains(y * width + x) {
                rows[y] += 1
                cols[x] += 1
            }
        }
        guard let top = rows.firstIndex(where: { $0 >= 2 }), let bottom = rows.lastIndex(where: { $0 >= 2 }),
              let left = cols.firstIndex(where: { $0 >= 2 }), let right = cols.lastIndex(where: { $0 >= 2 }),
              bottom > top, right > left else { return nil }
        return Double(right - left + 1) / Double(bottom - top + 1)
    }

    /// The ink reached from the picture's four corner pixels: the screen's rounded corners, black around the window
    /// as iOS turns it (verify run 47470787721), never words, which stand inside the page's margins.
    static func screenCorners(gray: [UInt8], width: Int, height: Int) -> Set<Int> {
        var seen = Set<Int>()
        var stack = [0, width - 1, (height - 1) * width, height * width - 1].filter { gray[$0] < ink }
        while let at = stack.popLast() {
            guard seen.insert(at).inserted else { continue }
            let x = at % width, y = at / width
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
            where nx >= 0 && nx < width && ny >= 0 && ny < height && gray[ny * width + nx] < ink {
                stack.append(ny * width + nx)
            }
        }
        return seen
    }

    /// The words' shape in `gray` from its lines: the width of their column over the pitch from one line to the next
    /// (the median, so a paragraph's gap is no line's). Unlike the block's box, a page cut off by the screen's edge
    /// keeps it, and columns of solid ink (a window's room not yet drawn, black) are no words. Nil with fewer than
    /// three lines (a blank picture).
    public static func lineShape(gray: [UInt8], width: Int, height: Int) -> Double? {
        guard width > 0, height > 0, gray.count >= width * height else { return nil }
        let cols = inkColumns(gray: gray, width: width, height: height)
        let words = cols.map { $0 >= 2 && !isSolid($0, height: height) }
        guard let left = words.firstIndex(of: true), let right = words.lastIndex(of: true), right > left else { return nil }
        var starts: [Int] = [], run = 0
        for y in 0...height {
            var inked = 0
            if y < height {
                for x in left...right where words[x] && gray[y * width + x] < ink { inked += 1 }
            }
            if inked >= 2 { run += 1; continue }
            if run >= minimumLine { starts.append(y - run) }
            run = 0
        }
        guard starts.count >= 3 else { return nil }
        let pitches = zip(starts, starts.dropFirst()).map { $1 - $0 }.sorted()
        return Double(right - left + 1) / Double(pitches[pitches.count / 2])
    }

    /// The columns of solid ink in `gray`: a window's room not yet drawn, black, never words. Nil for no picture.
    public static func solidColumns(gray: [UInt8], width: Int, height: Int) -> Int? {
        guard width > 0, height > 0, gray.count >= width * height else { return nil }
        return inkColumns(gray: gray, width: width, height: height).filter { isSolid($0, height: height) }.count
    }

    /// Ink nine rows in ten deep is no column of words.
    private static func isSolid(_ ink: Int, height: Int) -> Bool { Double(ink) >= 0.9 * Double(height) }

    private static func inkColumns(gray: [UInt8], width: Int, height: Int) -> [Int] {
        var cols = [Int](repeating: 0, count: width)
        for y in 0..<height {
            for x in 0..<width where gray[y * width + x] < ink { cols[x] += 1 }
        }
        return cols
    }

    /// Rows of ink fewer than this are no line of words (a comma's tail, a rule).
    static let minimumLine = 4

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
        guard let (gray, w, h) = gray(points: points, leavingOutBottom: bottom, draw: draw) else { return nil }
        return ratio(gray: gray, width: w, height: h)
    }

    /// The words' shape from their lines (`lineShape(gray:)`) in a picture of the screen `points` in size, drawn as
    /// `ratio(points:)` draws it: for a frame copied from the screen as the iPad turns, which can show the upright page
    /// cut off by the turned window (verify run 47346237893).
    public static func lineShape(points: CGSize, draw: (CGContext, CGRect) -> Void) -> Double? {
        guard let (gray, w, h) = gray(points: points, draw: draw) else { return nil }
        return lineShape(gray: gray, width: w, height: h)
    }

    /// The columns of solid ink (`solidColumns(gray:)`) in a picture of the screen `points` in size, drawn as
    /// `ratio(points:)` draws it.
    public static func solidColumns(points: CGSize, draw: (CGContext, CGRect) -> Void) -> Int? {
        guard let (gray, w, h) = gray(points: points, draw: draw) else { return nil }
        return solidColumns(gray: gray, width: w, height: h)
    }

    private static func gray(points: CGSize, leavingOutBottom bottom: Double = 0,
                             draw: (CGContext, CGRect) -> Void) -> ([UInt8], Int, Int)? {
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
        return drawn ? (Array(gray[0..<(w * kept)]), w, kept) : nil
    }
}
#endif

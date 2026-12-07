import UIKit
import XCTest

/// How well the words on screen read, measured in a screenshot: each word's ink against the colour around it, as WCAG 2
/// counts contrast. A panel's quiet grey is drawn over glass, which takes its colour from whatever is under it, so its
/// contrast can only be read off the screen, never off a colour's name.
///
/// For each element that shows something, the background is the commonest colour in its frame. A word is a run of
/// pixels that differ from it, cut into lines by empty rows and into words by gaps; its ink is the commonest colour among
/// those pixels, which is the colour of its strokes (their edges blend into the background and spread over many
/// colours). Strokes too thin to have a solid core read lower than they are, so the measure errs strict. A run that
/// reads under `wordFloor` is no word anyone can see, such as the blurred page under a panel's glass.
enum WordContrast {
    struct RGB: Equatable {
        var r: Double, g: Double, b: Double
        var hex: String { String(format: "#%02X%02X%02X", Int(r.rounded()), Int(g.rounded()), Int(b.rounded())) }
        var luminance: Double {
            func lin(_ c: Double) -> Double {
                let whole = c.rounded()
                if whole == c, whole >= 0, whole <= 255 { return RGB.linear[Int(whole)] }
                let c = c / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        }
        /// Each 8-bit channel value, linear.
        static let linear: [Double] = (0...255).map { v in
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func contrast(_ o: RGB) -> Double {
            let a = luminance, b = o.luminance
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
    }

    /// One element's worst word.
    struct Reading {
        var screen: String
        var element: String
        var ratio: Double
        /// 4.5, or 3 for large text (a word at least `largeWordPoints` tall).
        var needed: Double
        var ink: RGB
        var paper: RGB
        var words: Int
        /// The element's frame, in points.
        var frame: CGRect = .zero
        var passes: Bool { ratio >= needed }
        var line: String {
            String(format: "%@ | %@ | %.2f:1 | needs %.1f | ink %@ on %@ | %d words", screen, element, ratio, needed,
                   ink.hex, paper.hex, words)
        }
    }

    /// WCAG's large text is 18 pt, which is 24 CSS pixels and so 24 iOS points; a word with an ascender or a descender
    /// stands about 0.9 of its size, so 22 points tall.
    static let largeWordPoints: CGFloat = 22

    /// The screen's pixels, in sRGB.
    struct Pixels {
        let width: Int, height: Int
        let scale: CGFloat
        private let data: [UInt8]

        init?(_ shot: XCUIScreenshot, pointsWide: CGFloat) {
            guard let image = shot.image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let w = image.width, h = image.height
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: w * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard drawn else { return nil }
            width = w
            height = h
            scale = CGFloat(w) / pointsWide
            data = bytes
        }

        func rgb(_ x: Int, _ y: Int) -> RGB {
            let i = (y * width + x) * 4
            return RGB(r: Double(data[i]), g: Double(data[i + 1]), b: Double(data[i + 2]))
        }

        /// A point rectangle in whole pixels, inside the screen.
        func pixelRect(_ r: CGRect) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
            let x0 = max(0, Int((r.minX * scale).rounded(.up))), y0 = max(0, Int((r.minY * scale).rounded(.up)))
            let x1 = min(width, Int((r.maxX * scale).rounded(.down))), y1 = min(height, Int((r.maxY * scale).rounded(.down)))
            return x1 - x0 >= 4 && y1 - y0 >= 4 ? (x0, y0, x1, y1) : nil
        }
    }

    private static func key(_ c: RGB) -> Int { (Int(c.r) >> 2) << 12 | (Int(c.g) >> 2) << 6 | Int(c.b) >> 2 }

    /// The commonest colour among `colours`, as the mean of those in its bucket.
    private static func commonest(_ colours: [RGB]) -> (RGB, Int)? {
        var buckets: [Int: (n: Int, r: Double, g: Double, b: Double)] = [:]
        for c in colours {
            let k = key(c)
            let s = buckets[k] ?? (0, 0, 0, 0)
            buckets[k] = (s.n + 1, s.r + c.r, s.g + c.g, s.b + c.b)
        }
        guard let top = buckets.values.max(by: { $0.n < $1.n }) else { return nil }
        let n = Double(top.n)
        return (RGB(r: top.r / n, g: top.g / n, b: top.b / n), top.n)
    }

    /// Under this, a run of ink is no word anyone can see (see above).
    static let wordFloor = 1.5

    /// A pixel this far from the background, or more, is ink. Not less: glass over a book's page carries the page's
    /// words blurred, about 1.2:1 from the glass at night, and at 1.15 they joined a result's lines into one block
    /// (Dusk, run 47731950149).
    static let inkThreshold = wordFloor

    /// The worst word in `rect` (points), or nil when it shows no word. Pixels inside `skip` (a field's clear button
    /// or its magnifying glass, which are drawings, not words) count as background.
    static func read(_ pixels: Pixels, rect: CGRect, skip: [CGRect] = [], screen: String, element: String,
                     frame: CGRect? = nil) -> Reading? {
        guard let p = pixels.pixelRect(rect) else { return nil }
        var all: [RGB] = []
        all.reserveCapacity((p.x1 - p.x0) * (p.y1 - p.y0))
        for y in p.y0..<p.y1 { for x in p.x0..<p.x1 { all.append(pixels.rgb(x, y)) } }
        guard let (paper, _) = commonest(all) else { return nil }
        let w = p.x1 - p.x0
        let skipped = skip.compactMap { pixels.pixelRect($0) }
        var mask = all.map { $0.contrast(paper) >= inkThreshold }
        for s in skipped {
            let y0 = max(s.y0, p.y0), y1 = min(s.y1, p.y1), x0 = max(s.x0, p.x0), x1 = min(s.x1, p.x1)
            guard y0 < y1, x0 < x1 else { continue }
            for y in y0..<y1 { for x in x0..<x1 { mask[(y - p.y0) * w + (x - p.x0)] = false } }
        }
        func isInk(_ x: Int, _ y: Int) -> Bool { mask[(y - p.y0) * w + (x - p.x0)] }

        // Lines: runs of rows with ink.
        var lines: [(Int, Int)] = []
        var start: Int?
        for y in p.y0...p.y1 {
            let inked = y < p.y1 && (p.x0..<p.x1).contains { isInk($0, y) }
            if inked, start == nil { start = y }
            if !inked, let s = start { lines.append((s, y)); start = nil }
        }
        var worst: Reading?
        var words = 0
        for (top, bottom) in lines {
            let lineHeight = bottom - top
            guard lineHeight >= 6 else { continue }
            // Words: runs of columns with ink, cut at gaps of a third of the line's height.
            let gap = max(3, lineHeight / 3)
            var runs: [(Int, Int)] = []
            var runStart: Int?, lastInk = -1
            for x in p.x0...p.x1 {
                let inked = x < p.x1 && (top..<bottom).contains { isInk(x, $0) }
                if inked {
                    if runStart == nil { runStart = x }
                    lastInk = x
                } else if let s = runStart, x - lastInk > gap || x == p.x1 {
                    runs.append((s, lastInk + 1)); runStart = nil
                }
            }
            for (left, right) in runs {
                var ink: [RGB] = []
                var rowsWithInk = Set<Int>()
                for y in top..<bottom {
                    for x in left..<right where isInk(x, y) {
                        ink.append(all[(y - p.y0) * w + (x - p.x0)])
                        rowsWithInk.insert(y)
                    }
                }
                let height = (rowsWithInk.max() ?? 0) - (rowsWithInk.min() ?? 0) + 1
                let area = (right - left) * height
                // Not a word: a hairline, a speck, or a filled shape (a selected segment, a field's fill).
                guard height >= 6, right - left >= 3, Double(ink.count) < 0.85 * Double(area),
                      let (colour, _) = commonest(ink) else { continue }
                let ratio = colour.contrast(paper)
                guard ratio >= wordFloor else { continue }
                words += 1
                let needed = CGFloat(height) / pixels.scale >= largeWordPoints ? 3.0 : 4.5
                let reading = Reading(screen: screen, element: element, ratio: ratio, needed: needed, ink: colour,
                                      paper: paper, words: 0, frame: frame ?? rect)
                if worst.map({ ratio / needed < $0.ratio / $0.needed }) ?? true { worst = reading }
            }
        }
        worst?.words = words
        return worst
    }

    /// Subtrees that hold no words of the app's: a book's page (its theme's own colours, checked by `ContrastTests`)
    /// and the keyboard.
    static let notOurs: Set<XCUIElement.ElementType> = [.webView, .keyboard]

    /// Element types read whole, with what they hold: a field's words and its prompt.
    static let fields: Set<XCUIElement.ElementType> = [.searchField, .textField, .secureTextField, .textView]

    /// The words under `root`: each static text, and each field read whole, and whether it is in a list. A button's or
    /// a picture's pixels are drawings and glass, measured by no word rule, so only the words in them are read.
    static func words(_ root: XCUIElementSnapshot) -> [(word: XCUIElementSnapshot, inList: Bool)] {
        var found: [(XCUIElementSnapshot, Bool)] = []
        func walk(_ node: XCUIElementSnapshot, _ inList: Bool) {
            if notOurs.contains(node.elementType) { return }
            if fields.contains(node.elementType) || node.elementType == .staticText {
                if node.frame.width >= 2, node.frame.height >= 2 { found.append((node, inList)) }
                return
            }
            for child in node.children { walk(child, inList || lists.contains(node.elementType)) }
        }
        walk(root, false)
        return found
    }

    /// A list's rows, which scroll up under a panel's header.
    static let lists: Set<XCUIElement.ElementType> = [.cell, .collectionView, .table]

    /// Where a field's words are: inside its outline, whose rim is glass, not a word.
    static func inside(field: XCUIElementSnapshot) -> CGRect {
        field.frame.insetBy(dx: min(field.frame.height / 2, field.frame.width / 4), dy: 3)
    }

    /// A field's drawings: its buttons and pictures, read as background.
    static func drawings(in field: XCUIElementSnapshot) -> [CGRect] {
        field.children.flatMap { child -> [CGRect] in
            [.button, .image].contains(child.elementType) ? [child.frame] : drawings(in: child)
        }
    }

    /// The panel that holds the element `id`: its outermost ancestor smaller than the window.
    static func panel(holding id: String, in root: XCUIElementSnapshot) -> XCUIElementSnapshot? {
        let window = root.frame
        func path(_ node: XCUIElementSnapshot) -> [XCUIElementSnapshot]? {
            if node.identifier == id { return [node] }
            for child in node.children { if let p = path(child) { return [node] + p } }
            return nil
        }
        guard let chain = path(root) else { return nil }
        return chain.first { $0.frame.width < window.width - 1 || $0.frame.height < window.height - 1 }
    }

    static func name(_ e: XCUIElementSnapshot) -> String {
        let label = e.label.count > 40 ? String(e.label.prefix(40)) + "…" : e.label
        return e.identifier.isEmpty ? "\(e.elementType.rawValue) '\(label)'" : "\(e.identifier) '\(label)'"
    }
}

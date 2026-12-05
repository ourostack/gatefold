import SwiftUI
import UIKit

/// UI tests (`-GatefoldCheckTopFrame`, gatefold#1044): a turn's leaf kept as its web view's own picture, drawn by the curl
/// at its frame on the paper, against the same leaf drawn as the whole page on the paper (the path every leaf took
/// before). Each is drawn by `CurlOverlay` itself, shader and all, at the turn's first frame and at a frame mid-curl.
/// They match when no byte of the two pictures is more than 1 level apart.
///
/// Two controls keep a match from being a check that can't see: the mid-curl frame must differ from the first one (the
/// shader drew a curl), and the leaf moved 2 points from its frame must differ from the whole page (the comparison sees
/// where the picture sits).
@MainActor
struct TopFrameCheck {
    /// Bytes more than 1 level apart, and the largest difference, between two drawn frames.
    struct Difference {
        var over1 = 0
        var largest = 0
        var line: String { "\(over1) bytes over 1 level (largest \(largest))" }
    }

    let first: Difference
    let midCurl: Difference
    /// The whole page's first frame against its mid-curl frame: differs when the shader drew a curl.
    let curled: Difference
    /// The leaf 2 points off its frame against the whole page's first frame: differs when the comparison sees the leaf.
    let moved: Difference

    var matched: Bool { first.over1 == 0 && midCurl.over1 == 0 }
    var sees: Bool { curled.over1 > 0 && moved.over1 > 0 }
    var line: String {
        "first frame \(first.line); mid-curl \(midCurl.line); controls: curled \(curled.line), moved 2 pt \(moved.line)"
    }

    /// `model` is the turn's curl as its first frame draws it, with `topFrame` set; `whole` is its top drawn on the paper
    /// as the whole page.
    init(_ model: CurlModel, whole: UIImage, scale: CGFloat) {
        let size = model.size
        let mid = CGPoint(x: size.width * 0.7, y: size.height * 0.85)
        func drawn(_ change: (CurlModel) -> Void) -> CGImage? {
            let m = model.copied()
            m.isActive = true
            change(m)
            let renderer = ImageRenderer(content: CurlOverlay(model: m))
            renderer.scale = scale
            renderer.proposedSize = ProposedViewSize(size)
            renderer.isOpaque = true
            return renderer.cgImage
        }
        let asWhole: (CurlModel) -> Void = { $0.top = whole; $0.topFrame = nil }
        let framedFirst = drawn { _ in }
        let wholeFirst = drawn(asWhole)
        let framedMid = drawn { $0.finger = mid }
        let wholeMid = drawn { asWhole($0); $0.finger = mid }
        let movedFirst = drawn { $0.topFrame = $0.topFrame?.offsetBy(dx: 2, dy: 2) }
        first = Self.difference(framedFirst, wholeFirst)
        midCurl = Self.difference(framedMid, wholeMid)
        curled = Self.difference(wholeFirst, wholeMid)
        moved = Self.difference(movedFirst, wholeFirst)
    }

    /// Both pictures drawn into the same 8-bit RGBA bitmap and compared byte by byte. A picture missing or of another
    /// size counts as every byte apart.
    static func difference(_ a: CGImage?, _ b: CGImage?) -> Difference {
        guard let a, let b, a.width == b.width, a.height == b.height,
              let pa = rgba(a), let pb = rgba(b) else { return Difference(over1: Int.max, largest: 255) }
        var d = Difference()
        for i in 0..<pa.count {
            let gap = abs(Int(pa[i]) - Int(pb[i]))
            if gap > 1 { d.over1 += 1 }
            if gap > d.largest { d.largest = gap }
        }
        return d
    }

    private static func rgba(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drew: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drew ? bytes : nil
    }
}

extension CurlModel {
    /// A copy of the curl as it is now, for drawing it again off screen (`TopFrameCheck`).
    func copied() -> CurlModel {
        let m = CurlModel()
        m.isActive = isActive
        m.style = style
        m.top = top
        m.beneath = beneath
        m.beneathFrame = beneathFrame
        m.topFrame = topFrame
        m.mirrored = mirrored
        m.size = size
        m.isSpread = isSpread
        m.corner = corner
        m.finger = finger
        m.fade = fade
        m.paper = paper
        m.ink = ink
        m.isDark = isDark
        m.holding = holding
        return m
    }
}

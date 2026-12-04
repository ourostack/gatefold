import GatefoldCore
import QuartzCore
import UIKit

/// UI tests only (gatefold#970): every frame of a turn of the device while the reopen picture shows, copied from the
/// screen as it last drew it (`drawHierarchy`, no new render, as the open's lift check copies it, gatefold#964) and
/// judged by its block of words (`InkBlock`) against the picture's own: blank, or stretched out of its shape.
/// Runs from the turn's start (`viewWillTransition`) until its animation completes, or until the picture lifts.
@MainActor
final class ReopenTurnFrames: NSObject {
    /// What the turn showed, frame by frame, for `reader.reopenTurnFrames`.
    struct Report {
        var frames = 0, blank = 0, stretched = 0
        var worst = 1.0
        let picture: Double

        var text: String {
            "frames \(frames), blank \(blank), stretched \(stretched), worst \(String(format: "%.3f", worst)) times the picture's "
                + String(format: "%.3f", picture)
        }
    }

    private let window: UIWindow
    private let pictureShows: () -> Bool
    private let done: (Report) -> Void
    private var report: Report
    private var link: CADisplayLink?
    /// The copy's width: enough to find the block, small enough to copy each frame. At 240 the page's words, drawn
    /// that small, were too light for ink: no block, even in the picture itself (red run 47323803210 judged nothing).
    private static let width = 400

    /// Starts watching, or returns nil with no picture to judge against.
    init?(window: UIWindow, picture: UIImage, pictureShows: @escaping () -> Bool, done: @escaping (Report) -> Void) {
        guard let own = Self.block(of: picture) else { return nil }
        self.window = window
        self.pictureShows = pictureShows
        self.done = done
        report = Report(picture: own)
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The turn's animation completed: one last frame as it ends, then the report.
    func finish() {
        guard link != nil else { return }
        frame()
        stop()
    }

    @objc private func frame() {
        guard pictureShows() else { stop(); return }
        let size = window.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let height = max(1, Int((Double(Self.width) * size.height / size.width).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let copy = UIGraphicsImageRenderer(size: CGSize(width: Self.width, height: height), format: format).image { _ in
            window.drawHierarchy(in: CGRect(x: 0, y: 0, width: Self.width, height: height), afterScreenUpdates: false)
        }
        report.frames += 1
        guard let ratio = Self.block(of: copy) else { report.blank += 1; return }
        if !InkBlock.keepsShape(ratio, of: report.picture) { report.stretched += 1 }
        let off = ratio / report.picture
        if abs(off - 1) > abs(report.worst - 1) { report.worst = off }
    }

    private func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        done(report)
    }

    /// The block of words in `image`, drawn grey at the copy's width.
    static func block(of image: UIImage) -> Double? {
        guard image.size.width > 0 else { return nil }
        let w = width, h = max(1, Int((Double(width) * image.size.height / image.size.width).rounded()))
        var gray = [UInt8](repeating: 255, count: w * h)
        let drawn: Bool = gray.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            image.draw(in: CGRect(x: 0, y: 0, width: w, height: h))
            UIGraphicsPopContext()
            return true
        }
        return drawn ? InkBlock.ratio(gray: gray, width: w, height: h) : nil
    }
}

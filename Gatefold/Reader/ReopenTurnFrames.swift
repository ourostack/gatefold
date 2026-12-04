import GatefoldCore
import QuartzCore
import UIKit

/// UI tests only (gatefold#970): every frame of a turn of the device while the reopen picture shows, copied from the
/// screen as it last drew it (`drawHierarchy`, no new render, as the open's lift check copies it, gatefold#964) and
/// judged by its words' shape from their lines (`InkBlock.lineShape`) against the picture's own: blank, or stretched out
/// of its shape. By lines, not the block's box: a frame as the turn begins shows the upright page cut off by the turned
/// window, beside its room not yet drawn, black (verify run 47346237893), which the box read 1.56 times as wide.
/// Runs from the turn's start (`viewWillTransition`) until its animation completes, or until the picture lifts.
@MainActor
final class ReopenTurnFrames: NSObject {
    /// What the turn showed, frame by frame, for `reader.reopenTurnFrames`.
    struct Report {
        var frames = 0, blank = 0, stretched = 0, undrawn = 0, uncopied = 0
        var worst = 1.0
        let picture: Double

        var text: String {
            "frames \(frames), blank \(blank), stretched \(stretched), undrawn \(undrawn), uncopied \(uncopied), worst \(String(format: "%.3f", worst)) times the picture's "
                + String(format: "%.3f", picture)
        }
    }

    private let window: UIWindow
    private let pictureShows: () -> Bool
    private let done: (Report) -> Void
    private var report: Report
    private var link: CADisplayLink?
    private let began = CACurrentMediaTime()
    /// Starts watching, or returns nil with no picture to judge against.
    init?(window: UIWindow, picture: UIImage, pictureShows: @escaping () -> Bool, done: @escaping (Report) -> Void) {
        guard let own = Self.shape(of: picture) else { return nil }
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
        // One pixel a point, as the lines are measured (`InkBlock.lineShape(points:)`).
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // Filled first with a colour nothing draws, so room the copy never drew isn't read as black (an opaque
        // renderer's own fill).
        let copy = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            Self.uncopiedColor.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        report.frames += 1
        let at = Int((CACurrentMediaTime() - began) * 1000)
        keep(copy, at: at)
        guard let ratio = Self.shape(of: copy) else {
            report.blank += 1
            readerLog.notice("reopen: the turn's frame \(self.report.frames, privacy: .public) at \(at, privacy: .public) ms: blank")
            return
        }
        let (undrawn, uncopied) = Self.columns(copy)
        readerLog.notice("reopen: the turn's frame \(self.report.frames, privacy: .public) at \(at, privacy: .public) ms: \(String(format: "%.3f", ratio), privacy: .public) wide to its lines' pitch, \(undrawn, privacy: .public) columns undrawn, \(uncopied, privacy: .public) never copied")
        if uncopied >= Self.undrawnColumns { report.uncopied += 1 }
        if !InkBlock.keepsShape(ratio, of: report.picture) { report.stretched += 1 }
        // The window's room not yet drawn shows its own colour, never black (verify run 47363988586: 344 columns).
        if undrawn >= Self.undrawnColumns { report.undrawn += 1 }
        let off = ratio / report.picture
        if abs(off - 1) > abs(report.worst - 1) { report.worst = off }
    }

    /// Each frame kept where the test asks (`GATEFOLD_REOPEN_TURN_SHOTS`), to be looked at.
    private func keep(_ copy: UIImage, at ms: Int) {
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_REOPEN_TURN_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let name = "reopen-turn-\(ProcessInfo.processInfo.processIdentifier)-frame\(report.frames)-\(ms)ms.jpg"
        try? copy.jpegData(compressionQuality: 0.8)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        done(report)
    }

    /// Magenta: no page, paper or picture is drawn in it.
    private static let uncopiedColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)

    /// Columns of `image` at least 90% black (`undrawn`: black the app drew) and wholly the uncopied colour
    /// (`uncopied`: room `drawHierarchy` left as it found it).
    static func columns(_ image: UIImage) -> (undrawn: Int, uncopied: Int) {
        guard let cg = image.cgImage else { return (0, 0) }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return (0, 0) }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return (0, 0) }
        var undrawn = 0, uncopied = 0
        for x in 0..<w {
            var magenta = 0, black = 0
            for y in 0..<h {
                let i = (y * w + x) * 4
                let r = px[i], g = px[i + 1], b = px[i + 2]
                if r >= 240, g <= 15, b >= 240 { magenta += 1 } else if r < 40, g < 40, b < 40 { black += 1 }
            }
            if magenta == h { uncopied += 1 }
            if Double(black) >= 0.9 * Double(h) { undrawn += 1 }
        }
        return (undrawn, uncopied)
    }

    /// Columns of solid black a frame may show before it counts as undrawn: none of a page's words is a column.
    static let undrawnColumns = 20

    /// The words' shape in `image` from their lines, as the screen shows it (`InkBlock.lineShape(points:)`).
    static func shape(of image: UIImage) -> Double? {
        InkBlock.lineShape(points: image.size) { ctx, rect in
            UIGraphicsPushContext(ctx)
            image.draw(in: rect)
            UIGraphicsPopContext()
        }
    }
}

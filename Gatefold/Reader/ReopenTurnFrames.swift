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
    private let began = CACurrentMediaTime()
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
        // One pixel a point, as the block is measured (`InkBlock.ratio(points:)`).
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let copy = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        report.frames += 1
        let at = Int((CACurrentMediaTime() - began) * 1000)
        keep(copy, at: at)
        guard let ratio = Self.block(of: copy) else {
            report.blank += 1
            readerLog.notice("reopen: the turn's frame \(self.report.frames, privacy: .public) at \(at, privacy: .public) ms: blank")
            return
        }
        readerLog.notice("reopen: the turn's frame \(self.report.frames, privacy: .public) at \(at, privacy: .public) ms: \(String(format: "%.3f", ratio), privacy: .public) wide to tall")
        if !InkBlock.keepsShape(ratio, of: report.picture) { report.stretched += 1 }
        let off = ratio / report.picture
        if abs(off - 1) > abs(report.worst - 1) { report.worst = off }
    }

    /// Tests only: each frame kept where the test asks (`GATEFOLD_REOPEN_TURN_SHOTS`), to be looked at, and the turns
    /// on the screen's layers as the frame was copied.
    private func keep(_ copy: UIImage, at ms: Int) {
        readerLog.notice("reopen: the turn's frame \(self.report.frames, privacy: .public) layers: \(Self.turns(of: self.window.layer), privacy: .public)")
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_REOPEN_TURN_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let name = "reopen-turn-\(ProcessInfo.processInfo.processIdentifier)-frame\(report.frames)-\(ms)ms.jpg"
        try? copy.jpegData(compressionQuality: 0.8)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// Every layer down four deep whose presented transform isn't the identity: its kind, angle and presented size.
    private static func turns(of layer: CALayer, depth: Int = 0) -> String {
        let shown = layer.presentation() ?? layer
        var out: [String] = []
        let t = shown.transform
        if !CATransform3DIsIdentity(t) {
            let angle = atan2(t.m12, t.m11) * 180 / .pi
            out.append("\(depth):\(layer.delegate.map { String(describing: type(of: $0)) } ?? String(describing: type(of: layer))) \(String(format: "%.1f", angle))deg "
                + "\(Int(shown.bounds.width))x\(Int(shown.bounds.height)) scale \(String(format: "%.3f", hypot(t.m11, t.m12)))")
        }
        guard depth < 4 else { return out.joined(separator: "; ") }
        for sub in layer.sublayers ?? [] {
            let inner = turns(of: sub, depth: depth + 1)
            if !inner.isEmpty { out.append(inner) }
        }
        return out.isEmpty ? (depth == 0 ? "none" : "") : out.joined(separator: "; ")
    }

    private func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        done(report)
    }

    /// The block of words in `image`, as the screen shows it (`InkBlock.ratio(points:)`): the home indicator left out,
    /// as from a screenshot, so the picture's own block and a frame's are measured alike.
    static func block(of image: UIImage) -> Double? {
        InkBlock.ratio(points: image.size, leavingOutBottom: InkBlock.homeIndicator) { ctx, rect in
            UIGraphicsPushContext(ctx)
            image.draw(in: rect)
            UIGraphicsPopContext()
        }
    }
}

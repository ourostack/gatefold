import GatefoldCore
import QuartzCore
import UIKit

/// UI tests only (gatefold#970): the frames of a turn of the device while the reopen picture shows, copied from the
/// screen as it last drew it (`drawHierarchy`, no new render, as the open's lift check copies it, gatefold#964) and
/// judged by its words' shape from their lines (`InkBlock.lineShape`) against the picture's own: blank, or stretched out
/// of its shape. By lines, not the block's box: a frame as the turn begins shows the upright page cut off by the turned
/// window, beside its room not yet drawn, black (verify run 47346237893), which the box read 1.56 times as wide.
/// Runs from the turn's start (`viewWillTransition`) until its animation completes, or until the picture lifts.
/// Judged off main (`judging`), so the watch itself never holds main through the turn it watches.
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
    /// Frames are judged here, off main: judged on main, one frame held main for over a second mid-turn (main run
    /// 47383108833, `InkBlock.lineShape` in main's stack), and the system showed its stretched snapshot of the upright
    /// page until main came back, which failed the test's own screenshot.
    private let judging = DispatchQueue(label: "bot.ouro.gatefold.reopen-turn-frames", qos: .userInitiated)
    private let judged = DispatchGroup()
    private var judgingNow = false
    /// The last frame copied while another was being judged, judged next.
    private var waiting: (copy: UIImage, number: Int, at: Int)?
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

    /// The turn's animation completed: one last frame as it ends, then the report once every frame is judged.
    func finish() {
        guard link != nil else { return }
        copyFrame(last: true)
        stop()
    }

    @objc private func frame() {
        copyFrame(last: false)
    }

    /// Copies the screen as it last drew it. While a frame is being judged, only the turn's last frame is copied, so
    /// main isn't copying frames that would wait behind the judging anyway.
    private func copyFrame(last: Bool) {
        guard pictureShows() else { stop(); return }
        guard last || !judgingNow else { return }
        let size = window.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        // One pixel a point, as the lines are measured (`InkBlock.lineShape(points:)`).
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let copy = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        report.frames += 1
        let at = Int((CACurrentMediaTime() - began) * 1000)
        if judgingNow {
            waiting = (copy, report.frames, at)
        } else {
            judge(copy, number: report.frames, at: at)
        }
    }

    private func judge(_ copy: UIImage, number: Int, at ms: Int) {
        judgingNow = true
        judged.enter()
        judging.async { [weak self] in
            Self.keep(copy, number: number, at: ms)
            let verdict = Self.verdict(of: copy)
            Task { @MainActor in
                self?.tally(verdict, number: number, at: ms)
                self?.judged.leave()
            }
        }
    }

    private func tally(_ verdict: (shape: Double?, undrawn: Int), number: Int, at ms: Int) {
        judgingNow = false
        if let next = waiting {
            waiting = nil
            judge(next.copy, number: next.number, at: next.at)
        }
        guard let ratio = verdict.shape else {
            report.blank += 1
            readerLog.notice("reopen: the turn's frame \(number, privacy: .public) at \(ms, privacy: .public) ms: blank")
            return
        }
        readerLog.notice("reopen: the turn's frame \(number, privacy: .public) at \(ms, privacy: .public) ms: \(String(format: "%.3f", ratio), privacy: .public) wide to its lines' pitch, \(verdict.undrawn, privacy: .public) columns undrawn")
        if !InkBlock.keepsShape(ratio, of: report.picture) { report.stretched += 1 }
        let off = ratio / report.picture
        if abs(off - 1) > abs(report.worst - 1) { report.worst = off }
    }

    /// The words' shape in `copy` from their lines, and how many of its columns are solid, undrawn.
    nonisolated private static func verdict(of copy: UIImage) -> (shape: Double?, undrawn: Int) {
        guard let ratio = shape(of: copy) else { return (nil, 0) }
        let undrawn = InkBlock.solidColumns(points: copy.size) { ctx, rect in
            UIGraphicsPushContext(ctx)
            copy.draw(in: rect)
            UIGraphicsPopContext()
        } ?? 0
        return (ratio, undrawn)
    }

    /// Each frame kept where the test asks (`GATEFOLD_REOPEN_TURN_SHOTS`), to be looked at.
    nonisolated private static func keep(_ copy: UIImage, number: Int, at ms: Int) {
        guard let dir = ProcessInfo.processInfo.environment["GATEFOLD_REOPEN_TURN_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let name = "reopen-turn-\(ProcessInfo.processInfo.processIdentifier)-frame\(number)-\(ms)ms.jpg"
        try? copy.jpegData(compressionQuality: 0.8)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        judged.notify(queue: .main) { [self] in
            MainActor.assumeIsolated { done(report) }
        }
    }

    /// The words' shape in `image` from their lines, as the screen shows it (`InkBlock.lineShape(points:)`).
    nonisolated static func shape(of image: UIImage) -> Double? {
        InkBlock.lineShape(points: image.size) { ctx, rect in
            UIGraphicsPushContext(ctx)
            image.draw(in: rect)
            UIGraphicsPopContext()
        }
    }
}

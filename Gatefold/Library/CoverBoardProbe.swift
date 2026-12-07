#if DEBUG
import Metal
import SwiftUI
import UIKit

/// Probe: the cover board's first draw in a launch, split. A Core Graphics board first (no Metal), then the process's
/// system default Metal device on its own, then the board as the app draws it, with SwiftUI's ImageRenderer. Each is
/// logged with its wall time, main's CPU time in it, when it came after the process started, and the machine's load.
@MainActor
enum CoverBoardProbe {
    private static var ran = false

    static func run(scale: CGFloat) {
        guard LaunchOptions.isUITest, !ran else { return }
        ran = true
        let reach = CoverBoard.reach, side = CoverBoard.corner * 2 + 2
        time("Core Graphics board") {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            let size = CGSize(width: side + reach * 2, height: side + reach * 2)
            _ = UIGraphicsImageRenderer(size: size, format: format).image { context in
                let cg = context.cgContext
                let path = CoverShape().path(in: CGRect(x: reach, y: reach, width: side, height: side)).cgPath
                for (y, blur, alpha) in [(CGFloat(1), CGFloat(2), 0.10), (8, 24, 0.12)] {
                    cg.saveGState()
                    cg.setShadow(offset: CGSize(width: 0, height: y), blur: blur, color: UIColor.black.withAlphaComponent(alpha).cgColor)
                    cg.addPath(path)
                    cg.setFillColor(UIColor.white.cgColor)
                    cg.fillPath()
                    cg.restoreGState()
                }
            }
        }
        time("first Metal device") { _ = MTLCreateSystemDefaultDevice() }
    }

    static func time<T>(_ what: String, _ body: () -> T) -> T {
        let since = LaunchClock.sinceLaunch
        let start = CACurrentMediaTime(), cpu = CPUClock.threadMs(), process = CPUClock.processMs()
        let result = body()
        let wall = (CACurrentMediaTime() - start) * 1_000, used = CPUClock.threadMs() - cpu
        readerLog.notice("probe cover board: \(what, privacy: .public) \(Int(wall.rounded()), privacy: .public) ms, main CPU \(Int(used.rounded()), privacy: .public) ms, process CPU \(CPUClock.processMs() - process, privacy: .public) ms, at \(since, privacy: .public) s after the process started, \(CPUClock.machine, privacy: .public)")
        return result
    }
}
#endif

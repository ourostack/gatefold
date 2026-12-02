import GatefoldCore
import QuartzCore
import UIKit

/// The app's main thread held, by the frame-gap measure (`MainHolds`): while anything follows it, a display link asks
/// for a few frames a second, and a gap of more than `MainHolds.overMs` between two is main held. The one source for
/// each clock that counts only the time main was answering: the UI tests' idle guard (`ViewAnimationLedger`,
/// gatefold#885) and a stalled load's wait (gatefold#858). Times are media times (`CACurrentMediaTime`).
@MainActor
final class HeldMain: NSObject {
    static let shared = HeldMain()

    private var holds = MainHolds()
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var followers = 0

    /// Frames are followed from now until as many `unfollow`s: a hold needs only a few frames a second to show.
    func follow() {
        followers += 1
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 4, maximum: 15, preferred: 10)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = CACurrentMediaTime()
    }

    func unfollow() {
        followers = max(0, followers - 1)
        guard followers == 0 else { return }
        link?.invalidate()
        link = nil
        lastFrame = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        if let last = lastFrame { held(from: last, to: link.timestamp) }
        lastFrame = link.timestamp
    }

    /// Main drew no frame from `from` to `until`: held, if longer than `MainHolds.overMs`. Called by the link, and by
    /// a unit test for a hold of its own.
    func held(from: CFTimeInterval, to until: CFTimeInterval) {
        holds.held(fromMs: Self.ms(from), toMs: Self.ms(until))
    }

    /// How long main was held between `from` and `to`, a hold still running on now (no frame has ended it yet)
    /// counted too.
    func heldSeconds(from: CFTimeInterval, to: CFTimeInterval) -> CFTimeInterval {
        if let last = lastFrame { held(from: last, to: CACurrentMediaTime()) }
        return Double(holds.heldMs(fromMs: Self.ms(from), toMs: Self.ms(to))) / 1_000
    }

    private static func ms(_ time: CFTimeInterval) -> Int { Int((time * 1_000).rounded()) }
}

import Foundation
import GatefoldCore
import QuartzCore
import UIKit

/// Watches the frames of the 5 s after the first (`LaunchHold`) and sends the longest gap between them, bucketed, with
/// whether the launch was cold or warm. A launch that leaves the screen inside the 5 s is not sent: its gap would be the
/// time away.
@MainActor
final class LaunchHoldWatch: NSObject {
    private static var started = false
    private static var current: LaunchHoldWatch?
    static let lastLaunchKey = "GatefoldLastLaunch"

    private var hold: LaunchHold
    private let kind: LaunchHold.Kind
    private var link: CADisplayLink?
    private var resign: NSObjectProtocol?

    private init(firstFrame: Double, kind: LaunchHold.Kind) {
        hold = LaunchHold(firstFrame: firstFrame)
        self.kind = kind
    }

    /// The first frame is up. Once per process.
    static func firstFrame(defaults: UserDefaults = .standard) {
        guard !started else { return }
        started = true
        let watch = LaunchHoldWatch(firstFrame: CACurrentMediaTime(), kind: launchKind(defaults: defaults))
        current = watch
        watch.start()
    }

    /// Cold or warm, from this launch's boot time and build against the last launch's, which this one replaces.
    static func launchKind(defaults: UserDefaults) -> LaunchHold.Kind {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let now = LaunchHold.Launch(bootedAt: bootedAt() ?? 0, build: build)
        let last = defaults.data(forKey: lastLaunchKey).flatMap { try? JSONDecoder().decode(LaunchHold.Launch.self, from: $0) }
        if let data = try? JSONEncoder().encode(now) { defaults.set(data, forKey: lastLaunchKey) }
        return LaunchHold.kind(now, last: last)
    }

    /// When the device last started, to the second, from the kernel.
    private static func bootedAt() -> Int? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0 else { return nil }
        return Int(boot.tv_sec)
    }

    private func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        resign = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil,
                                                        queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop(send: false) }
        }
    }

    @objc private func frame(_ link: CADisplayLink) {
        hold.frame(at: link.timestamp)
        if hold.isOver { stop(send: true) }
    }

    private func stop(send: Bool) {
        link?.invalidate()
        link = nil
        if let resign { NotificationCenter.default.removeObserver(resign) }
        resign = nil
        Self.current = nil
        guard send else {
            readerLog.notice("launch: left the screen inside the 5 s after the first frame; its hold isn't sent")
            return
        }
        let ms = hold.longestMs
        readerLog.notice("launch: the longest the screen went without a frame in the 5 s after the first, \(ms, privacy: .public) ms (\(LaunchHold.bucket(ms: ms), privacy: .public)), \(self.kind.rawValue, privacy: .public) launch")
        GatefoldTelemetry.shared.capture("gatefold_launch_hold", properties: GatefoldTelemetry.launchHoldProperties(ms: ms, kind: kind))
    }
}

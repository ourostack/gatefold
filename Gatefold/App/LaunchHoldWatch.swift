import Foundation
import GatefoldCore
import QuartzCore
import UIKit

/// Watches the frames of the 5 s after the first (`LaunchHold`) and sends the longest gap between them, bucketed, with
/// whether the launch was cold or warm, whether it opened to the shelf or into a book, and on a shelf launch the first
/// frame on which every cover in view was drawn (gatefold#1131). The window opens when the shelf's first `.task` runs (`LaunchClock.firstFrame`),
/// a moment after the first frame is up. A launch that leaves the screen inside the 5 s (to the background, or under
/// Control Center, a call or a system alert) is not sent.
@MainActor
final class LaunchHoldWatch: NSObject {
    private static var started = false
    private static var current: LaunchHoldWatch?
    private static var ranObserver: NSObjectProtocol?
    static let lastRunKey = "GatefoldLastRun"

    private var hold: LaunchHold
    private let kind: LaunchHold.Kind
    private let opensTo: LaunchHold.Opens
    /// Whether the shelf's covers are drawn; asked each frame of a shelf launch until they are.
    private let coversDrawn: @MainActor () -> Bool
    private let toFirstFrameMs: Int?
    private let prewarmed: Bool
    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []

    private init(firstFrame: Double, kind: LaunchHold.Kind, opensTo: LaunchHold.Opens,
                 coversDrawn: @escaping @MainActor () -> Bool, toFirstFrameMs: Int?, prewarmed: Bool) {
        hold = LaunchHold(firstFrame: firstFrame)
        self.kind = kind
        self.opensTo = opensTo
        self.coversDrawn = coversDrawn
        self.toFirstFrameMs = toFirstFrameMs
        self.prewarmed = prewarmed
    }

    /// iOS started this process ahead of him (a prewarm, which it marks in the environment), so its time from the
    /// process starting to the first frame includes the wait for his tap.
    static let prewarmed = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"

    /// The first frame is up, `toFirstFrameMs` after the process started (nil if the kernel didn't say when), opening
    /// to the shelf or into a book. Once per process.
    static func firstFrame(toFirstFrameMs: Int?, opensTo: LaunchHold.Opens, coversDrawn: @escaping @MainActor () -> Bool) {
        guard !started else { return }
        started = true
        let kind = launchKind(build: build, now: Date().timeIntervalSince1970, defaults: .standard)
        // Each time the app leaves, it last ran then: a launch within the hour after is warm.
        ranObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                             queue: .main) { _ in
            MainActor.assumeIsolated { ran(now: Date().timeIntervalSince1970, defaults: .standard) }
        }
        // Launched into the background (a prewarm, a background fetch): no one sees its frames.
        guard UIApplication.shared.applicationState != .background else { return }
        let watch = LaunchHoldWatch(firstFrame: CACurrentMediaTime(), kind: kind, opensTo: opensTo,
                                    coversDrawn: coversDrawn, toFirstFrameMs: toFirstFrameMs, prewarmed: prewarmed)
        current = watch
        watch.start()
    }

    private static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }

    /// Cold or warm, from this launch's build and time against the last run's, which this launch replaces.
    static func launchKind(build: String, now: Double, defaults: UserDefaults) -> LaunchHold.Kind {
        let last = defaults.data(forKey: lastRunKey).flatMap { try? JSONDecoder().decode(LaunchHold.Launch.self, from: $0) }
        let kind = LaunchHold.kind(build: build, now: now, last: last)
        save(.init(ranAt: now, build: build), to: defaults)
        return kind
    }

    /// The app ran until `now`, its build unchanged.
    static func ran(now: Double, defaults: UserDefaults) {
        let last = defaults.data(forKey: lastRunKey).flatMap { try? JSONDecoder().decode(LaunchHold.Launch.self, from: $0) }
        save(.init(ranAt: now, build: last?.build ?? build), to: defaults)
    }

    private static func save(_ launch: LaunchHold.Launch, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(launch) { defaults.set(data, forKey: lastRunKey) }
    }

    private func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let leave: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hold.left()
                self.stop()
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: leave),
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: leave),
        ]
    }

    @objc private func frame(_ link: CADisplayLink) {
        hold.frame(at: link.timestamp)
        if opensTo == .shelf, hold.coversDrawnMs == nil, coversDrawn() { hold.coversDrawn(at: link.timestamp) }
        if hold.isOver { stop() }
    }

    private func stop() {
        guard link != nil else { return }
        link?.invalidate()
        link = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        Self.current = nil
        guard let ms = hold.report else {
            readerLog.notice("launch: left the screen inside the 5 s after the first frame; its hold isn't sent")
            return
        }
        let covers = hold.coversDrawnMs.map { "\($0) ms after the first frame" } ?? "not inside the 5 s"
        readerLog.notice("launch: the longest gap between frames in the 5 s after the first, \(ms, privacy: .public) ms (\(LaunchHold.bucket(ms: ms), privacy: .public)), \(self.kind.rawValue, privacy: .public) launch to the \(self.opensTo.rawValue, privacy: .public); covers drawn \(self.opensTo == .shelf ? covers : "unmeasured (a book)", privacy: .public)")
        let toCoversDrawnMs = toFirstFrameMs.flatMap { first in hold.coversDrawnMs.map { first + $0 } }
        let properties = GatefoldTelemetry.launchHoldProperties(ms: ms, kind: kind, opensTo: opensTo, toFirstFrameMs: toFirstFrameMs,
                                                                toCoversDrawnMs: toCoversDrawnMs, prewarmed: prewarmed,
                                                                ownBeforeFirstFrameMs: OwnLaunchWork.shared.ownMsBeforeFirstFrame)
        GatefoldTelemetry.shared.capture("gatefold_launch_hold", properties: properties)
    }
}

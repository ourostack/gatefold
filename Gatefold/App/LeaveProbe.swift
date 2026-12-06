import SwiftUI
import UIKit

/// Probe only: what leaving the app lays out, and when. Each line is stamped with the app's state and its ms since launch.
enum LeaveProbe {
    static let clock = ContinuousClock.now
    static var ms: Int {
        let d = ContinuousClock.now - clock
        return Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000)
    }
    @MainActor static var state: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "?"
        }
    }
    @MainActor static var away: Bool { UIApplication.shared.applicationState != .active }
    @MainActor static func note(_ what: String) {
        readerLog.notice("leave probe: \(what, privacy: .public) [\(state, privacy: .public) \(ms, privacy: .public) ms]")
    }
    @MainActor static func traits(_ t: UITraitCollection) -> String {
        "style \(t.userInterfaceStyle.rawValue) h \(t.horizontalSizeClass.rawValue) v \(t.verticalSizeClass.rawValue) scale \(t.displayScale) appearance \(t.activeAppearance.rawValue) orientation \(UIDevice.current.orientation.rawValue)"
    }
    @MainActor private static var observers: [NSObjectProtocol] = []
    @MainActor static func start() {
        let center = NotificationCenter.default
        for (name, said) in [(UIApplication.willResignActiveNotification, "will resign active"),
                             (UIApplication.didEnterBackgroundNotification, "did enter background"),
                             (UIApplication.willEnterForegroundNotification, "will enter foreground"),
                             (UIApplication.didBecomeActiveNotification, "did become active")] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { note(said) }
            })
        }
    }
}

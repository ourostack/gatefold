#if DEBUG
import ObjectiveC
import Observation
import UIKit

/// UI tests only: how many touches have begun in the app's windows. A test reads it to tell a gesture the runner never
/// delivered (no touch began) from one the app received and did nothing with. On a starved CI runner a synthesized
/// swipe on Contents' header once never reached the app: the screen recording shows nothing move for 20 s after it
/// (gatefold#772, App run 46375442556).
@MainActor @Observable
final class TouchCount {
    static let shared = TouchCount()
    private(set) var began = 0
    /// Times the app stopped being active: a swipe iOS takes for its own (a pull from the screen's top edge brings down
    /// Notification Center) leaves the app inactive, its touch begun and then taken (App run 46762668411, duo-contents).
    private(set) var resignedActive = 0

    /// Counts from here on in a UI-test launch; does nothing otherwise.
    static func startIfUITest() {
        guard LaunchOptions.isUITest, !started,
              let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let counting = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.gatefoldCountingSendEvent(_:)))
        else { return }
        started = true
        method_exchangeImplementations(original, counting)
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TouchCount.shared.resignedActive += 1 }
        }
    }

    private static var started = false

    fileprivate func note(_ event: UIEvent) {
        guard event.type == .touches, let touches = event.allTouches else { return }
        let new = touches.count(where: { $0.phase == .began })
        guard new > 0 else { return }
        let first = began == 0
        began += new
        // By the test's first touch XCTest counts the app's animations, so a count stranded now is one it waits on.
        if first, LaunchOptions.strandAnIdleCount {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                ViewAnimationLedger.strandOne()
            }
        }
    }
}

extension UIWindow {
    /// Swapped in for `sendEvent(_:)` by `TouchCount.startIfUITest()`, so this call runs the original.
    @objc fileprivate func gatefoldCountingSendEvent(_ event: UIEvent) {
        TouchCount.shared.note(event)
        gatefoldCountingSendEvent(event)
    }
}
#endif

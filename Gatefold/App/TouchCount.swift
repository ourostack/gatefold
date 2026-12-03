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
    /// The last drag of one finger the app saw, in a line: the view it began on, how far and how fast it went, how far
    /// the presented sheet came down under it, and which gesture recognizers took it. A header swipe on the iPad reached
    /// the app and Contents stayed up, with nothing to say whether the sheet moved (App run 46964257648,
    /// ipad-reviewer-contents); a test prints this beside its verdict, and reader.log has every one.
    private(set) var lastDrag = ""
    private var drag: Drag?

    private struct Drag {
        let view: String
        let start: CGPoint
        let began: TimeInterval
        let sheetTop: CGFloat?
        var last: CGPoint
        var lastTime: TimeInterval
        var delivered = 0
        var coalesced = 0
        var peak = 0.0
        var sheetLowest: CGFloat?
        var recognizers: [String] = []
    }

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
        follow(touches, in: event)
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

    /// Follows one finger from its touch down to its lift, from the events the app is sent, nothing sampled on a clock.
    private func follow(_ touches: Set<UITouch>, in event: UIEvent) {
        guard touches.count == 1, let touch = touches.first else { drag = nil; return }
        let at = touch.location(in: nil)
        switch touch.phase {
        case .began:
            drag = Drag(view: touch.view.map { String(describing: type(of: $0)) } ?? "none", start: at, began: touch.timestamp,
                        sheetTop: Self.sheetTop(touch.window), last: at, lastTime: touch.timestamp)
        case .moved:
            guard var d = drag else { return }
            let dt = touch.timestamp - d.lastTime
            if dt > 0 { d.peak = max(d.peak, Double(hypot(at.x - d.last.x, at.y - d.last.y)) / dt) }
            d.delivered += 1
            d.coalesced += event.coalescedTouches(for: touch)?.count ?? 1
            d.last = at
            d.lastTime = touch.timestamp
            if let top = Self.sheetTop(touch.window) { d.sheetLowest = max(d.sheetLowest ?? top, top) }
            for r in touch.gestureRecognizers ?? [] where r.state == .began || r.state == .changed {
                let name = String(describing: type(of: r))
                if !d.recognizers.contains(name) { d.recognizers.append(name) }
            }
            drag = d
        case .ended, .cancelled:
            guard let d = drag else { return }
            drag = nil
            let down = at.y - d.start.y
            guard hypot(at.x - d.start.x, down) >= 20 else { return }
            let ms = Int(((touch.timestamp - d.began) * 1000).rounded())
            let sheet = d.sheetTop.map { top in "\(Int(top)) -> lowest \(Int(d.sheetLowest ?? top)) (\(Int((d.sheetLowest ?? top) - top)) pt)" } ?? "none up"
            lastDrag = "on \(d.view) from \(Int(d.start.x)),\(Int(d.start.y)) down \(Int(down)) pt in \(ms) ms, "
                + "\(d.delivered) moves (\(d.coalesced) coalesced), peak \(Int(d.peak)) pt/s, "
                + "\(touch.phase == .cancelled ? "cancelled" : "lifted"); sheet top \(sheet); "
                + "recognizers \(d.recognizers.isEmpty ? "none" : d.recognizers.joined(separator: ", "))"
            readerLog.notice("touch path: \(self.lastDrag, privacy: .public)")
        default:
            break
        }
    }

    /// The top of the sheet presented highest in this window, in the window's points, or nil when none is up.
    private static func sheetTop(_ window: UIWindow?) -> CGFloat? {
        var shown = window?.rootViewController?.presentedViewController
        while let next = shown?.presentedViewController { shown = next }
        guard let shown, let view = shown.presentationController?.presentedView ?? shown.view else { return nil }
        return view.convert(view.bounds, to: nil).minY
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

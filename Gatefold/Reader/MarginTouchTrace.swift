import UIKit

/// Tests only: logs every touch in the margins beside a single page (`ReaderScreen`'s side strips), as it goes down and
/// as it lifts or is cancelled, so an edge tap that never turned says where it was lost. A touch logged here with no
/// `tap:` line after it reached the app and was swallowed by the strip's tap; one not logged here never reached the
/// app. Two edge taps that left no trace at all (main runs 47424842351 and 47585383103) could be told apart by neither.
///
/// It watches from the window, which sees every touch before the strip's own tap does, and never claims one: it
/// cancels nothing, delays nothing, and fails as the touch ends.
final class MarginTouchTrace: UIGestureRecognizer, UIGestureRecognizerDelegate {
    /// The page's view: a touch beside it, level with it, is in a margin.
    private weak var page: UIView?
    /// Each margin touch still down, and where and when (`UITouch.timestamp`) it went down.
    private var down: [ObjectIdentifier: (at: CGPoint, time: TimeInterval)] = [:]

    init(page: UIView) {
        self.page = page
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    /// The margin a point in the page's view falls in, or nil: on the page, or above or below it.
    static func margin(_ point: CGPoint, pageSize: CGSize) -> String? {
        guard point.y >= 0, point.y <= pageSize.height else { return nil }
        if point.x < 0 { return "left" }
        if point.x > pageSize.width { return "right" }
        return nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let page, page.window != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for touch in touches {
            let at = touch.location(in: page)
            guard let side = Self.margin(at, pageSize: page.bounds.size) else { continue }
            down[ObjectIdentifier(touch)] = (at, touch.timestamp)
            readerLog.notice("margin touch: down in the \(side, privacy: .public) margin at x \(Int(at.x), privacy: .public) y \(Int(at.y), privacy: .public) of \(Int(page.bounds.width), privacy: .public), at uptime \(touch.timestamp, format: .fixed(precision: 3), privacy: .public), reached the app \(Int((now - touch.timestamp) * 1000), privacy: .public) ms later")
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches, "lifted")
        if down.isEmpty { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches, "cancelled")
        if down.isEmpty { state = .failed }
    }

    private func lift(_ touches: Set<UITouch>, _ how: String) {
        guard let page else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for touch in touches {
            guard let was = down.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            let at = touch.location(in: page)
            let held = Int((touch.timestamp - was.time) * 1000)
            let moved = Int(hypot(at.x - was.at.x, at.y - was.at.y).rounded())
            readerLog.notice("margin touch: \(how, privacy: .public) after \(held, privacy: .public) ms down, moved \(moved, privacy: .public) pt, at uptime \(touch.timestamp, format: .fixed(precision: 3), privacy: .public), reached the app \(Int((now - touch.timestamp) * 1000), privacy: .public) ms later")
        }
    }

    override func reset() { down = [:] }

    // Never in anything's way.
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

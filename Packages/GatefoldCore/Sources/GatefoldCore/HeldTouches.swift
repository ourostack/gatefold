#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif

/// Which touches on the page were long presses, timed by the glass, so a long press is never a tap.
///
/// The page's tap is read from its own reports of a finger down and up, and a long press that selects words is told
/// from a tap only by the page having seen the selection before the finger's lift. On a loaded runner the selection
/// came after it: the press that selected a word was also a tap, the controls came up over it and its menu never
/// showed (gatefold run 46503733158, job 142148737682: "tap: middle at x 405 y 682" under "Saintsbury" selected). The
/// glass times each touch whatever the page is doing, so the decision rests on that: a touch held a long press's time
/// (`TurnZoneCatch.longPress`) is a press, never a tap.
///
/// The glass hears a touch before the page reports it (`began`, `lifted`, `dragged`). The page's report of a finger
/// down claims the unclaimed touch the glass saw nearest there (`claim`), the oldest of two as near; the page reports
/// where the glass saw it, so a few points is room enough, and a touch the page never reports (a link's, a
/// highlight's) is not taken for a later one beside it. Every unclaimed touch older than the one claimed is dropped,
/// as one the page will never report. Its lift is no tap if that touch was held a long press's time
/// (`TurnZoneCatch.longPress`) or dragged (`isNoTap`). A report that claims nothing, or a touch not yet lifted, is
/// left a tap.
public struct HeldTouches {
    /// How far from where the glass saw a touch the page's report of it may be.
    public static var matchPoints: CGFloat { 4 }
    /// Two touches this close to a report are as near as each other: the older is claimed.
    public static var tiePoints: CGFloat { 1 }
    /// Touches this old are no longer claimed.
    public static var keepSeconds: Double { 30 }

    private struct Touch {
        let id: Int
        let at: CGPoint
        let began: Double
        var held: Double?
        var dragged = false
        var claimed = false
    }

    private var touches: [Touch] = []
    private var next = 0

    public init() {}

    /// The glass saw a finger go down at `point` at `time` (seconds, on the touches' own clock).
    public mutating func began(at point: CGPoint, time: Double) -> Int {
        // Touches gone from use: a claimed one's lift is read within moments of its report.
        touches.removeAll { time - $0.began > Self.keepSeconds * 2 }
        next += 1
        touches.append(Touch(id: next, at: point, began: time))
        return next
    }

    /// The glass saw that finger lift (or its touch cancelled) at `time`.
    public mutating func lifted(_ id: Int, time: Double) {
        guard let i = touches.firstIndex(where: { $0.id == id }), touches[i].held == nil else { return }
        touches[i].held = time - touches[i].began
    }

    /// The glass saw that finger travel a drag's distance.
    public mutating func dragged(_ id: Int) {
        guard let i = touches.firstIndex(where: { $0.id == id }) else { return }
        touches[i].dragged = true
    }

    /// The page reported a finger down at `point`: the unclaimed touch nearest there, within `matchPoints`, if the
    /// glass saw one in the last `keepSeconds`; of two within `tiePoints` of as near, the older. Unclaimed touches older
    /// than it are dropped.
    public mutating func claim(at point: CGPoint, time: Double) -> Int? {
        var near: (index: Int, distance: CGFloat)?
        for (i, touch) in touches.enumerated() where !touch.claimed && time - touch.began <= Self.keepSeconds {
            let distance = hypot(touch.at.x - point.x, touch.at.y - point.y)
            guard distance <= Self.matchPoints else { continue }
            if let best = near, distance >= best.distance - Self.tiePoints { continue }
            near = (i, distance)
        }
        guard let near = near?.index else { return nil }
        let id = touches[near].id
        touches[near].claimed = true
        touches = touches.enumerated().filter { $0.offset >= near || $0.element.claimed }.map(\.element)
        return id
    }

    /// How long the touch `id` was held, once it has lifted.
    public func held(_ id: Int?) -> Double? {
        guard let id else { return nil }
        return touches.first(where: { $0.id == id })?.held
    }

    /// Whether the claimed touch `id` was no tap: held a long press's time, or dragged. A touch not yet lifted and
    /// not dragged, or none, is left a tap.
    public func isNoTap(_ id: Int?) -> Bool {
        guard let id, let touch = touches.first(where: { $0.id == id }) else { return false }
        return touch.dragged || !TurnZoneCatch.isTap(heldFor: touch.held ?? 0)
    }
}

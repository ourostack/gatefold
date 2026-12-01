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
/// glass times each touch whatever the page is doing, so the decision rests on that: a touch held `pressSeconds` or
/// more is a press, never a tap.
///
/// The glass hears a touch before the page reports it (`began`, `lifted`). The page's report of a finger down claims
/// the oldest unclaimed touch the glass saw near there (`claim`), and every unclaimed touch older than it is dropped,
/// as one the page will never report (its web view went away). Its lift is a press if that touch was held long enough
/// (`wasPress`). A report that claims nothing, or a touch not yet lifted, is no press: a tap stays a tap.
public struct HeldTouches {
    /// Held this long, a touch is a long press: UIKit's long-press time, which WebKit's word selection also waits.
    public static var pressSeconds: Double { 0.5 }
    /// How far from where the glass saw a touch the page's report of it may be.
    public static var matchPoints: CGFloat { 24 }
    /// Touches this old are no longer claimed.
    public static var keepSeconds: Double { 30 }

    private struct Touch {
        let id: Int
        let at: CGPoint
        let began: Double
        var held: Double?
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

    /// The page reported a finger down at `point`: the oldest unclaimed touch near there, if the glass saw one in the
    /// last `keepSeconds`. Unclaimed touches older than it are dropped.
    public mutating func claim(at point: CGPoint, time: Double) -> Int? {
        let near = touches.firstIndex {
            !$0.claimed && time - $0.began <= Self.keepSeconds
                && abs($0.at.x - point.x) <= Self.matchPoints && abs($0.at.y - point.y) <= Self.matchPoints
        }
        guard let near else { return nil }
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

    /// Whether the claimed touch `id` was held as a long press. A touch not yet lifted, or none, is no press.
    public func wasPress(_ id: Int?) -> Bool { (held(id) ?? 0) >= Self.pressSeconds }
}

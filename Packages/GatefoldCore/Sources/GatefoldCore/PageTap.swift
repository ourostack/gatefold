/// What answers a tap on the page, and which taps the reader's own view catches for it. Every tap gets an answer: a
/// turn at the page's edge, the controls in its middle (gatefold#321, #304).
public enum PageTap {
    public enum Answer: Equatable, Sendable {
        /// Under a jump's veil: no turn and no controls; a veil he taps lets go.
        case veil
        /// The controls come up, or go.
        case controls(up: Bool)
        /// The page turns.
        case turn(forward: Bool)
    }

    /// A tap in `zone`. Controls that are up go first, whatever the zone; in Scroll every tap is for the controls.
    public static func answer(zone: TapZones.Zone, controlsUp: Bool, scroll: Bool, veiled: Bool) -> Answer {
        if veiled { return .veil }
        if controlsUp { return .controls(up: false) }
        if scroll { return .controls(up: true) }
        switch zone {
        case .back: return .turn(forward: false)
        case .forward: return .turn(forward: true)
        case .middle: return .controls(up: true)
        }
    }

    /// Whether the reader's own view takes a touch as a tap on the page: one that landed on no page because a reflow
    /// hides it. The page waits out a reflow at alpha 0, which UIKit's hit-testing passes over, under a cover that takes
    /// no touch, so the tap reached nothing (main's App run 46568767335, ipad-taps-rest). Any other touch is the page's
    /// own, or the controls'.
    public static func hostCatches(landedOnPage: Bool, pageHidden: Bool) -> Bool {
        pageHidden && !landedOnPage
    }
}

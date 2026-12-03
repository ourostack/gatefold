import Foundation

/// Whether the reader recovers a long press WebKit dropped: selects the word under it itself and offers its menu.
///
/// On a loaded runner the app's first long press selected nothing and was taken for a tap (main run 47035371719):
/// WebKit's take of first responder, made in the middle of the press, held main for 150 to 350 ms and more, past the
/// lift (probe runs 47065485518 and 47082982285). The reader hears the lift, asks the page whether it holds a selection
/// (`LongPresses.Ending`), and if the press was on words and it holds none, recovers it.
///
/// It leaves the press alone under VoiceOver, whose own selection is another path, and with the controls up, a panel
/// over the page or a turn under way, where a press on the page is not a press on its words.
///
/// WebKit's selection can still come after the lift: its press began, and main was held before its selection went to
/// the page. A press WebKit's selection began on is given `webKitWait` for that selection first, and recovered only if
/// none came, so the reader never offers a second selection or menu beside WebKit's.
public enum PressRecovery {
    public enum Decision: Sendable, Equatable { case recover, waitForWebKit, leave }

    /// What is on screen as the press lifts.
    public struct Scene: Sendable, Equatable {
        public var voiceOver: Bool
        public var controlsUp: Bool
        public var panelOver: Bool
        public var turning: Bool

        public init(voiceOver: Bool, controlsUp: Bool, panelOver: Bool, turning: Bool) {
            self.voiceOver = voiceOver
            self.controlsUp = controlsUp
            self.panelOver = panelOver
            self.turning = turning
        }

        var isStill: Bool { !voiceOver && !controlsUp && !panelOver && !turning }
    }

    /// How long a press WebKit's selection began on is given for that selection after the lift: longer than the main
    /// holds WebKit's take of first responder made in the probes (200 to 350 ms, median 246 ms in probe run 47082982285's
    /// first presses), short enough that the menu still answers the lift.
    public static let webKitWait: TimeInterval = 0.6

    /// What to do with a press that ended so: `webKitBegan` if WebKit's own selection press began during it, nil if
    /// the reader found none of WebKit's selection recognizers to hear it by; `waited` once it has had `webKitWait`.
    ///
    /// The recognizers are found in WebKit's own view tree, which a new iOS can rename or rebuild. Not knowing whether
    /// WebKit's press began, the reader waits for its selection as if it had, then recovers: a menu `webKitWait` late
    /// rather than none, and never one beside WebKit's.
    public static func decide(_ ending: LongPresses.Ending, webKitBegan: Bool?, waited: Bool, scene: Scene) -> Decision {
        guard ending == .dropped, scene.isStill else { return .leave }
        return webKitBegan != false && !waited ? .waitForWebKit : .recover
    }
}

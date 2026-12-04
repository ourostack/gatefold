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
    /// `recover`: select the word and offer the reader's menu. `waitForWebKit`: give WebKit's selection `webKitWait`
    /// first. `offerMenu`: WebKit selected, but its press was cut by main's hold and it may offer no menu, so the
    /// reader offers its own once `webKitMenuWait` has passed with no menu up. `leave`: nothing to do.
    public enum Decision: Sendable, Equatable { case recover, waitForWebKit, offerMenu, leave }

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

        public var isStill: Bool { !voiceOver && !controlsUp && !panelOver && !turning }
    }

    /// How long a press WebKit's selection began on is given for that selection after the lift: longer than the main
    /// holds WebKit's take of first responder made in the probes (200 to 350 ms, median 246 ms in probe run 47082982285's
    /// first presses), short enough that the menu still answers the lift.
    public static let webKitWait: TimeInterval = 0.6

    /// How late a lift reaches the app before WebKit's selection is taken to be cut short: main was held across it.
    /// In probe runs 47116189297 and 47131634798, WebKit offered no menu after each first press whose lift the app
    /// heard 141 to 999 ms late (7 of 7), and offered it after those heard 2 to 21 ms late; presses with main left
    /// alone were heard 2 to 34 ms late. The line sits above all of those, below the first menu lost. A press it
    /// takes for late whose menu came anyway is given nothing more (`webKitMenuWait`).
    public static let lateLift: TimeInterval = 0.1

    /// How long after a late lift WebKit's own menu is given to come before the reader offers its own: past the latest
    /// it came after a first press (1081 ms after the reader heard the lift, probe run 47131634798).
    public static let webKitMenuWait: TimeInterval = 1.5

    /// How long the last look keeps past the decision's waits chained (`postcheckWait`): each wait ends by asking the
    /// page (a JS round trip), and on a loaded runner a round trip has taken hundreds of milliseconds.
    public static let postcheckMargin: TimeInterval = 0.5

    /// How long after the lift the reader looks once more at a press on words (`postcheck`). The decision's waits chain:
    /// a dropped press is given `webKitWait` for WebKit's selection, and if the selection came with a late lift,
    /// `webKitMenuWait` more for WebKit's menu. The last look comes after both, by `postcheckMargin`, so a menu either
    /// brings is up by then (gatefold#1005's review: at 2.0 s it came before the chain's 2.1 s). `MenuOffers` keeps the
    /// paths apart even so.
    public static let postcheckWait: TimeInterval = webKitWait + webKitMenuWait + postcheckMargin

    /// Who offers the reader's menu for a press: one path at a time, and none once a menu came for it. The dropped
    /// press's (`recover`), the late lift's (`offerMenu`) and the last look (`postcheck`) each `claim` the offer
    /// before they select the word, and `finish` it after. Without this, the late lift's wait ending just after the
    /// last look offered the menu again: a re-shown menu, and one press counted as both `late_menu_offered` and
    /// `menu_offered_by_postcheck`.
    public struct MenuOffers: Sendable {
        /// When an edit menu last said it was about to show, in touches' time: WebKit's, and the reader's.
        private var webKitCameAt: TimeInterval = 0
        private var readerCameAt: TimeInterval = 0
        private var cameAt: TimeInterval { max(webKitCameAt, readerCameAt) }
        /// The press a path is offering the reader's menu for now.
        private var offering: Int?

        public init() {}

        /// An edit menu is about to show: WebKit's, or the reader's own.
        public mutating func came(at time: TimeInterval, webKit: Bool) {
            if webKit { webKitCameAt = max(webKitCameAt, time) } else { readerCameAt = max(readerCameAt, time) }
        }

        /// Whether only WebKit's menu was announced for the press that began at `pressedAt`: not the reader's, and no
        /// path is offering the reader's now (`announcedMenuMissing`).
        public func onlyWebKitAnnounced(press: Int, pressedAt: TimeInterval) -> Bool {
            webKitCameAt >= pressedAt && readerCameAt < pressedAt && offering != press
        }

        /// Whether a menu came for the press that began at `pressedAt`, or a path is offering it one now.
        public func menuCame(press: Int, pressedAt: TimeInterval) -> Bool {
            cameAt >= pressedAt || offering == press
        }

        /// Takes the offer of `press`'s menu: false if a menu came for it or another path is offering one.
        public mutating func claim(press: Int, pressedAt: TimeInterval) -> Bool {
            guard !menuCame(press: press, pressedAt: pressedAt) else { return false }
            offering = press
            return true
        }

        /// The offer of `press`'s menu ended: `offeredAt` if the reader's menu was offered, nil if no word was found.
        /// A menu offered counts as come from then, so no gap opens before its own `came` arrives.
        public mutating func finish(press: Int, offeredAt: TimeInterval?) {
            if let offeredAt { came(at: offeredAt, webKit: false) }
            if offering == press { offering = nil }
        }
    }

    /// The last look at a press on words, `postcheckWait` after its lift, whatever `decide` said: a page that holds a
    /// selection for which no menu came (`menuCame`: WebKit's or the reader's said it was about to show since the press
    /// began), with nothing else on screen, is given the reader's menu. On main run 47317088908
    /// WebKit selected, the lift was heard 121 ms late, and no menu came and none was offered: the press left `decide`'s
    /// paths by one that logged nothing. This catches that and any like it.
    public static func postcheck(pageHoldsSelection: Bool, menuCame: Bool, scene: Scene) -> Bool {
        pageHoldsSelection && !menuCame && scene.isStill
    }

    /// Whether the last look found a menu WebKit announced missing: only WebKit's said it was about to show for the
    /// press, the page still holds the selection, no edit menu is on screen, and nothing else is. Counted, never acted
    /// on: he may have chosen Copy from WebKit's menu, whose touch the reader doesn't see, and a menu brought back then
    /// would be wrong. So the count is at most how often an announced menu was dropped (gatefold#1005).
    public static func announcedMenuMissing(pageHoldsSelection: Bool, webKitAnnounced: Bool, menuOnScreen: Bool,
                                            scene: Scene) -> Bool {
        pageHoldsSelection && webKitAnnounced && !menuOnScreen && scene.isStill
    }

    /// What to do with a press that ended so: `webKitBegan` if WebKit's own selection press began during it, nil if
    /// the reader found none of WebKit's selection recognizers to hear it by; `waited` once it has had `webKitWait`;
    /// `liftLate`, how long after the finger lifted the app heard it.
    ///
    /// The recognizers are found in WebKit's own view tree, which a new iOS can rename or rebuild. Not knowing whether
    /// WebKit's press began, the reader waits for its selection as if it had, then recovers: a menu `webKitWait` late
    /// rather than none, and never one beside WebKit's.
    ///
    /// A selected press whose lift came `lateLift` or later may get the reader's menu: with main held across the lift,
    /// WebKit can select and offer no menu, and presenting WebKit's own then brings none (probe run 47131634798). The
    /// reader offers its menu only after `webKitMenuWait`, and only if no menu is up by then.
    public static func decide(_ ending: LongPresses.Ending, webKitBegan: Bool?, waited: Bool, liftLate: TimeInterval,
                              scene: Scene) -> Decision {
        guard scene.isStill else { return .leave }
        switch ending {
        case .selected: return webKitBegan != false && liftLate >= lateLift ? .offerMenu : .leave
        case .offWords: return .leave
        case .dropped: return webKitBegan != false && !waited ? .waitForWebKit : .recover
        }
    }
}

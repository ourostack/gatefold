import Foundation

/// Long presses on the page, for counts-only telemetry: how many presses on words there were, and how many ended with
/// no selection on the page. On CI a first long press sometimes selected nothing and was taken for a tap (main run
/// 47035371719): WebKit's take of first responder, made in the middle of the press, held main past the lift (probe runs
/// 47065485518 and 47082982285). These counts say how often a reader's press is dropped on a real device.
///
/// A press is a touch the glass held a long press's time (`TurnZoneCatch.longPress`) without dragging. The app adds
/// each as the page answers whether it holds a selection, and on closing the book or leaving the app `take` hands back
/// what is counted. The first press since launch is counted apart too, as the cold one. Nothing about the book, the
/// page, the words or the time.
public struct LongPresses: Sendable, Equatable {
    /// How a press ended: the page held a selection, it held none, or the press was not on words (a margin, a picture),
    /// where no selection is due.
    public enum Ending: String, Sendable { case selected, dropped, offWords }

    /// One summary's counts. `total` and `dropped` are presses on words; `offWords` the others.
    public struct Counts: Sendable, Equatable {
        public private(set) var total = 0
        public private(set) var dropped = 0
        public private(set) var firstTotal = 0
        public private(set) var firstDropped = 0
        public private(set) var offWords = 0
        /// Dropped presses the reader recovered, selecting the word under them itself (`PressRecovery`).
        public private(set) var recovered = 0
        /// Presses on a page where the reader found none of WebKit's selection recognizers, so it couldn't hear WebKit's
        /// press begin: a new iOS that renamed or rebuilt them shows here first.
        public private(set) var recognizersNotFound = 0
        /// Selected presses whose lift reached the app late and that had no menu after `PressRecovery.webKitMenuWait`,
        /// so the reader offered its own (`PressRecovery.Decision.offerMenu`).
        public private(set) var lateMenuOffered = 0
        /// Presses whose page held a selection with no menu up at the last look (`PressRecovery.postcheck`), so the
        /// reader offered its own, whatever the decision had been: the net under every other path.
        public private(set) var menuOfferedByPostcheck = 0
        /// Presses whose menu only WebKit announced, found at the last look with the selection still there and no edit
        /// menu on screen (`PressRecovery.announcedMenuMissing`). Counted, not acted on: at most how often an announced
        /// menu was dropped, since a selection left after Copy from WebKit's menu counts too.
        public private(set) var announcedMenuMissingAtLastLook = 0
        public init() {}
        public var isEmpty: Bool {
            total == 0 && offWords == 0 && recognizersNotFound == 0 && lateMenuOffered == 0 && menuOfferedByPostcheck == 0
                && announcedMenuMissingAtLastLook == 0
        }

        mutating func addRecovered() { recovered += 1 }
        mutating func addRecognizersNotFound() { recognizersNotFound += 1 }
        mutating func addLateMenuOffered() { lateMenuOffered += 1 }
        mutating func addMenuOfferedByPostcheck() { menuOfferedByPostcheck += 1 }
        mutating func addAnnouncedMenuMissingAtLastLook() { announcedMenuMissingAtLastLook += 1 }

        mutating func add(_ ending: Ending, firstSinceLaunch: Bool) {
            guard ending != .offWords else { offWords += 1; return }
            total += 1
            if ending == .dropped { dropped += 1 }
            guard firstSinceLaunch else { return }
            firstTotal += 1
            if ending == .dropped { firstDropped += 1 }
        }
    }

    /// Whether a touch the glass held `heldFor` seconds, dragged or not, was a long press.
    public static func isPress(heldFor seconds: TimeInterval, dragged: Bool) -> Bool {
        !dragged && !TurnZoneCatch.isTap(heldFor: seconds)
    }

    private var counts = Counts()

    public init() {}

    /// A press ended so; `firstSinceLaunch` if it was the app's first long press since it launched.
    public mutating func add(_ ending: Ending, firstSinceLaunch: Bool) {
        counts.add(ending, firstSinceLaunch: firstSinceLaunch)
    }

    /// A dropped press the reader recovered (`PressRecovery`). Counted with its drop, which `add` has counted.
    public mutating func recovered() {
        counts.addRecovered()
    }

    /// A press on a page where none of WebKit's selection recognizers was found (`PressRecovery`).
    public mutating func recognizersNotFound() {
        counts.addRecognizersNotFound()
    }

    /// A selected press whose lift came late, given the reader's menu (`PressRecovery`).
    public mutating func lateMenuOffered() {
        counts.addLateMenuOffered()
    }

    /// A press given the reader's menu at the last look (`PressRecovery.postcheck`).
    public mutating func menuOfferedByPostcheck() {
        counts.addMenuOfferedByPostcheck()
    }

    /// A press whose announced menu the last look found missing (`PressRecovery.announcedMenuMissing`).
    public mutating func announcedMenuMissingAtLastLook() {
        counts.addAnnouncedMenuMissingAtLastLook()
    }

    /// What is counted and not yet sent, and a fresh start. Empty when there is nothing to send.
    public mutating func take() -> Counts {
        defer { counts = Counts() }
        return counts
    }
}

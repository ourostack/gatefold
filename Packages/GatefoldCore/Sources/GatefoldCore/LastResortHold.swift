import Foundation

/// The last resort's hold on a jump's chapter that never placed its page (`NeverPlaced`), from the verdict until a
/// newer jump or the reload's swap ends it: the chapter, the navigator it was judged in, the page it shows, his place
/// in the chapter, and whether its reload is still on its way. Every send to the page while it holds goes through
/// `send(to:file:inFront:)`, which says what the send means; the reader does nothing else to tell.
///
/// The third review of gatefold#821 found these kept as four flags that drifted apart: his newer place in the chapter
/// was dropped and the reload swapped in at the old one; the trip's resend after the reload timed out handed his turns
/// to the navigator that never placed the page; a turn back past the chapter's edge went unwatched; and a Cloud page
/// in front was still taken for the last resort's.
public struct LastResortHold<Navigator: AnyObject, Web: AnyObject, Place: Equatable> {
    public enum Phase: Equatable {
        /// The reload is on its way, prepared at `jump`.
        case reloading
        /// No reload: it never loaded, or none was made. The chapter stays shown and his turns stay its own.
        case shownOnly
        /// His turn went past the chapter's edge: on to the next, which is watched as it comes.
        case leaving
    }

    /// What a send to the page means while the hold stands.
    public enum Send: Equatable {
        /// His place again (the Contents trip's resend, its landing): nothing new, and the reload goes on.
        case resend
        /// His newer place in the chapter (a search hit, a bookmark, the scrubber, another Contents entry): the page
        /// shown moves there, and the reload is placed there.
        case moves
        /// The hold is over and the send goes as usual. `watched`: watched whatever file the navigator names, since its
        /// place is the chapter before the last resort's (its reports were lost); false when another page is in front,
        /// whose own reports stand.
        case leaves(watched: Bool)
    }

    /// The chapter's file.
    public let file: String
    /// The navigator the chapter was judged in.
    public private(set) weak var navigator: Navigator?
    /// The page it shows, once shown.
    public private(set) weak var web: Web?
    /// The jump's place: the reload is prepared there.
    public let jump: Place
    /// His newest place in the chapter: the jump's, or his newer jump's into it.
    public private(set) var place: Place
    public private(set) var phase: Phase

    public init(file: String, navigator: Navigator, jump: Place, reloading: Bool) {
        self.file = file
        self.navigator = navigator
        self.jump = jump
        place = jump
        phase = reloading ? .reloading : .shownOnly
    }

    /// The reload is still on its way.
    public var reloads: Bool { phase == .reloading }

    /// The page is shown at his place.
    public mutating func shown(_ web: Web) {
        self.web = web
    }

    /// The reload never loaded: the chapter stays shown, his turns its own.
    public mutating func reloadEnded() {
        if phase == .reloading { phase = .shownOnly }
    }

    /// His turn went past the chapter's edge.
    public mutating func turnedPast() {
        phase = .leaving
        web = nil
    }

    /// A send to `place` in `file`, with `inFront` the navigator in front and `onScreen` the page in view. `resend`: the
    /// caller's own send again for the jump under way (the Contents trip's resend and landing, Back's), which only the
    /// caller can tell from his choosing the same place again. The hold takes his sends only while its page is shown
    /// and in view: with none to move, his jump ends it. Notes his newer place in the chapter.
    public mutating func send(to place: Place, file: String, resend: Bool, inFront: Navigator?, onScreen: Web?) -> Send {
        guard let navigator, inFront === navigator else { return .leaves(watched: false) }
        guard phase != .leaving, file == self.file else { return .leaves(watched: true) }
        if resend { return .resend }
        guard let web, onScreen === web else { return .leaves(watched: true) }
        self.place = place
        return .moves
    }

    /// His turns are the last resort's: its own page in view (`onScreen`), in its navigator, in a left-to-right book (a
    /// right-to-left book's pages run the other way, and its turns go as usual). A look that finds the page out of view
    /// ends nothing.
    public func canTurn(onScreen: Web?, inFront: Navigator?, leftToRight: Bool) -> Bool {
        guard phase != .leaving, let web, onScreen === web, let navigator, inFront === navigator else { return false }
        return leftToRight
    }

    /// Where the reload is placed as it is swapped in: the page he turned to since the page last landed (`turned`),
    /// else his newer place, else nil (it was prepared at the jump's place).
    public func reloadPlace(turned: Place?) -> Place? {
        if let turned { return turned }
        return place == jump ? nil : place
    }
}

extension LastResort {
    /// Goes to the place `current` names, and on to a newer one that came while it went, until the place holds (at most
    /// `tries` goes). Returns the last place gone to; nil when there was none, or it was no longer wanted.
    ///
    /// The fourth review of gatefold#821: the reload was placed at his place as it was swapped in, but a search hit in
    /// the same chapter that came during that go moved the shown page, and the swap then put it back.
    /// It runs on the caller's actor (`isolation`), as do its closures.
    public static func place<P: Equatable>(_ current: () -> P?, go: (P) async -> Bool, stillWanted: () -> Bool,
                                           tries: Int = 3, isolation: isolated (any Actor)? = #isolation) async -> P? {
        var placed: P?
        for _ in 0..<tries {
            guard stillWanted(), let p = current(), p != placed else { break }
            _ = await go(p)
            placed = p
        }
        return stillWanted() ? placed : nil
    }
}

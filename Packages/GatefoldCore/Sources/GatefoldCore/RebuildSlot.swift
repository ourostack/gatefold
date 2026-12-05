/// Why the reader builds its page again (gatefold#1037).
public enum PageRebuildCause: String, Sendable {
    /// A reflow's script had no reply in time.
    case noReply = "no reply"
    /// WebKit ended the page's web content process.
    case processEnded = "process ended"
}

/// A rebuild of the page and the reader's one standby slot (gatefold#1043, #829). The rebuild loads its page in that
/// slot, as a jump's reload, a reload of a chapter that never placed, Try again and a stalled load's fresh page do: each
/// is a recovery of the page already, so a rebuild due while one holds the slot waits for it, and is held here. Once the
/// slot is free the rebuild is still owed if the page that needed it is still in front; if a recovery put a new page in
/// front, that page's own replies are what say whether it needs one.
public struct RebuildSlot<Page: Equatable & Sendable>: Sendable {
    /// What the reader does next.
    public enum Next: Equatable, Sendable {
        /// Build the page again now, for this cause.
        case rebuild(PageRebuildCause)
        /// Ask the page in front a script under the reply deadline: its silence then builds it again.
        case probe
        /// Nothing.
        case none
    }

    private var held: (cause: PageRebuildCause, page: Page)?

    public init() {}

    /// A rebuild held for the slot.
    public var isHolding: Bool { false }

    /// A rebuild is due for `page`. True: build it now. False: a recovery holds the slot, and it is held.
    public mutating func due(_ cause: PageRebuildCause, page: Page, slotHeld: Bool) -> Bool {
        true
    }

    /// The recoveries have let go of the slot, and `front` is the page in front.
    public mutating func freed(front: Page) -> Next {
        .none
    }

    /// A rebuild's page lost the slot before it was swapped in. `giveBack`: the place gets its rebuild back
    /// (`SilentPageRebuilds`), since none happened.
    public mutating func lost(_ cause: PageRebuildCause, page: Page, slotHeld: Bool, front: Page) -> (giveBack: Bool, next: Next) {
        (false, .none)
    }
}

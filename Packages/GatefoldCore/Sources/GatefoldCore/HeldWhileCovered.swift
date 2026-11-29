/// A measurement of a view that nobody sees while something covers it (the shelf under an open book): while it
/// shows, each one applies at once; while it is covered, only the latest is kept, and it applies once the view shows
/// again. The shelf's header otherwise re-laid out the whole shelf under the reader each time the controls brought
/// the status bar in or out ("shelf header: drop 40", then 0): LibraryView.body ran 146 ms over six turns and six
/// controls taps in the iPad profile of probe run 46297736755.
///
/// A resize (a rotation or an unfold under the reader) applies at once even while covered, so the shelf is already
/// laid out at the screen's size when the close zooms back to a cover in it.
public struct HeldWhileCovered<Value> {
    private var waiting: Value?

    public init() {}

    /// The value to apply now, or nil when the view is covered and it waits.
    public mutating func offer(_ value: Value, shown: Bool, resized: Bool = false) -> Value? {
        guard shown || resized else { waiting = value; return nil }
        waiting = nil
        return value
    }

    /// The value that waited while the view was covered, once; nil if none did.
    public mutating func revealed() -> Value? {
        defer { waiting = nil }
        return waiting
    }
}

extension HeldWhileCovered: Sendable where Value: Sendable {}

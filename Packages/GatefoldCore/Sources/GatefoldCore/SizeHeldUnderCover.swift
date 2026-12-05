import Foundation

/// The size a view lays itself out at while another covers it: the size it last had in view, so a window that changes
/// under the cover (the iPad turned under a book) lays out none of it again; the window's own size once it shows. The
/// shelf under a book that won't zoom back onto it (gatefold#1018).
public struct SizeHeldUnderCover: Sendable, Equatable {
    /// The size to lay out at; nil for the window's own.
    public private(set) var held: CGSize?
    private var last: CGSize?

    public init() {}

    /// The window's room for the view is now `size`.
    public mutating func room(_ size: CGSize, covered: Bool) {
        if covered {
            if held == nil { held = last ?? size }
        } else {
            held = nil
        }
        last = size
    }

    /// The view was covered, or shows again.
    public mutating func covered(_ covered: Bool) {
        held = covered ? (held ?? last) : nil
    }
}

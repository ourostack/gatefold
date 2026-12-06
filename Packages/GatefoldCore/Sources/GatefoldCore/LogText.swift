#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif

/// Geometry as the reader's log writes it, built from its numbers. `"\(rect)"` gives the same text through
/// `String(describing:)`, which asks the Swift runtime at run time which protocols `CGRect` conforms to; the first ask
/// of a process searches every loaded image's conformances, and on the first open from the shelf that search held
/// main for about 530 ms of the open (the reader's occlusions log; profile in probe run 46294642950). A `Double`
/// interpolates directly, with no search.
public enum LogText {
    /// `(x, y, width, height)`.
    public static func rect(_ r: CGRect) -> String {
        "(\(Double(r.origin.x)), \(Double(r.origin.y)), \(Double(r.size.width)), \(Double(r.size.height)))"
    }

    /// Each rect, space-separated.
    public static func rects(_ rs: [CGRect]) -> String {
        rs.map(rect).joined(separator: " ")
    }

    /// The hinge, as `String(describing:)` wrote it, one literal per case. Described, an enum is a cast to each
    /// describing protocol first, and on a process's first rotation the layout input's line and the reflow's below
    /// held main 11.6 ms of the turn between them, searching conformances (Instruments, probe run 47570050789).
    public static func hinge(_ h: HingeState) -> String {
        switch h {
        case .none: "none"
        case .closed: "closed"
        case let .partiallyOpen(angle): "partiallyOpen(angleDegrees: \(angle))"
        case .fullyOpen: "fullyOpen"
        }
    }

    /// A reflow's reason, as `String(describing:)` wrote it, one literal per case.
    public static func reason(_ r: ReflowReason) -> String {
        switch r {
        case .posture: "posture"
        case .rotation: "rotation"
        case .resize: "resize"
        case .typography: "typography"
        }
    }
}

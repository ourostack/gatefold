#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif

/// The camera's band at the screen's top, and the room beside it on the page where the running head stands (and the
/// sign-in tab in its place), as on the Duo's cover screen or beside a Dynamic Island.
public enum CameraBand {
    /// The least room beside the camera that a running head is drawn in. Narrower, it would show no word.
    public static let leastRoom: CGFloat = 60

    /// The camera's band among the regions the system reports covered: the topmost one at the screen's top that is
    /// no taller than a camera housing.
    public static func camera(in occlusions: [CGRect]) -> CGRect? {
        occlusions.filter { $0.height <= 120 && $0.minY < 80 }.min { $0.minY < $1.minY }
    }

    /// The span beside `camera` on the page, inside its side margins, on whichever side has more room, with `leadingClear`
    /// kept free at the page's leading edge (the folded "read on" tab). Nil when neither side has `leastRoom`.
    public static func room(pageFrame: CGRect, camera: CGRect, leadingClear: CGFloat = 0) -> ClosedRange<CGFloat>? {
        let side: CGFloat = 24
        let left = (pageFrame.minX + max(side, leadingClear), min(pageFrame.maxX - side, camera.minX - 14))
        let right = (max(pageFrame.minX + side, camera.maxX + 14), pageFrame.maxX - side)
        let (start, end) = left.1 - left.0 >= right.1 - right.0 ? left : right
        guard end - start >= leastRoom else { return nil }
        return start...end
    }
}

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif

/// Whether a tap is caught before WebKit's own tap sees it. WebKit's tap made the page's web view first responder on
/// every tap's turn (590 ms of main's time over six turns on CI's iPad, gatefold probe run 46350457539), and the turn
/// itself comes from the page's touches, which still reach it. Only a turn zone's tap is caught, and never one that is
/// the page's own: a link or a highlight under the finger, a selection the tap lets go, or any tap while VoiceOver
/// runs. Without a map of the page's links read on this very page, the page keeps the tap.
public enum TurnZoneCatch {
    /// Where the page's links and highlights are, in the page's own coordinates, and the page it was read on.
    public struct HitMap: Equatable, Sendable {
        public let key: String
        public let rects: [CGRect]
        public init(key: String, rects: [CGRect]) {
            self.key = key
            self.rects = rects
        }
    }

    public enum Reason: String, Sendable { case middle, link, noMap = "no map of this page", selection, voiceOver = "VoiceOver", scrolling }

    public enum Verdict: Equatable, Sendable {
        case caught
        case page(Reason)
    }

    /// How far round a link a finger still lands on it: about half a fingertip.
    public static let slop: CGFloat = 12

    /// A touch held this long is a long press, UIKit's and WebKit's (a selection, a link's menu), never a tap to catch.
    public static let longPress: TimeInterval = 0.5

    /// Whether a touch held down this long, then lifted, is a tap the catch may take.
    public static func isTap(heldFor seconds: TimeInterval) -> Bool { seconds < longPress }

    public static func verdict(at point: CGPoint, viewWidth: CGFloat, spread: Bool, map: HitMap?, key: String?,
                               selecting: Bool, voiceOver: Bool, scrolling: Bool) -> Verdict {
        if voiceOver { return .page(.voiceOver) }
        if scrolling { return .page(.scrolling) }
        if selecting { return .page(.selection) }
        if TapZones.zone(x: point.x, viewWidth: viewWidth, spread: spread) == .middle { return .page(.middle) }
        guard let map, let key, map.key == key else { return .page(.noMap) }
        if map.rects.contains(where: { $0.insetBy(dx: -slop, dy: -slop).contains(point) }) { return .page(.link) }
        return .caught
    }
}

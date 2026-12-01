import Observation
import SwiftUI

/// The state of one page turn drawn over the navigator: the page that lifts, the page beneath and
/// where the corner is. The host drives `finger`; SwiftUI animates it to complete or cancel.
@MainActor @Observable
final class CurlModel {
    enum Style { case curl, fade }

    var isActive = false
    var style: Style = .curl
    /// The page as it was when the turn began.
    var top: UIImage?
    /// The destination page; nil while it's still rendering underneath.
    var beneath: UIImage?
    /// True when turning backward: everything is mirrored so the leaf lifts from the left edge.
    var mirrored = false
    var size: CGSize = .zero
    /// A two-page spread turns only its outer leaf.
    var isSpread = false
    var corner: CGPoint = .zero
    var finger: CGPoint = .zero
    var fade: Double = 0
    var paper: Color = .white
    var ink: Color = .black
    var isDark = false
    /// A leaf lifted on the reopen picture, waiting for the live page: it breathes until it lands.
    var holding = false

    /// The finger position that leaves the leaf fully turned. A single page's leaf leaves the screen,
    /// past the roll. A spread's leaf lands on the other page: its corner on that page's outer
    /// corner, exactly, where the leaf's back lies over the page beneath with no offset. (Build 14
    /// overshot by the roll's length, so the landed leaf sat about 55 pt toward the outer edge with
    /// the old page showing beside it, and jumped back when the overlay lifted.)
    var turnedFinger: CGPoint {
        isSpread ? CGPoint(x: spreadLanding, y: corner.y) : CGPoint(x: -size.width - .pi * baseRadius - 8, y: corner.y)
    }

    /// Where a spread's corner lands, in the leaf's own (unmirrored) space: the spine reflected.
    var spreadLanding: CGFloat { 2 * (size.width / 2) - size.width }

    private var baseRadius: CGFloat {
        let leafWidth = isSpread ? size.width / 2 : size.width
        return max(18, leafWidth * 0.075)
    }

    /// The roll's radius. A spread's leaf flattens over the last stretch of its travel, so it lies
    /// flat on the page as it lands, the way a sheet settles, and nothing changes when the overlay lifts.
    var radius: CGFloat { radius(at: finger) }

    /// The roll's radius with the finger at `finger` (the curl asks it each frame of a turn's animation).
    func radius(at finger: CGPoint) -> CGFloat {
        guard isSpread else { return baseRadius }
        let leafFinger = mirrored ? size.width - finger.x : finger.x
        let travel = (leafFinger - spreadLanding) / max(1, size.width / 2 * 0.3)
        return max(0.5, baseRadius * min(1, max(0, travel)))
    }

    init() {
        // The curl's own Metal pipeline, built off main before any turn needs it (`CurlRenderer`).
        CurlRenderer.shared.prepare()
    }

    func reset() {
        isActive = false
        holding = false
        top = nil
        beneath = nil
        fade = 0
    }
}

struct CurlOverlay: View {
    let model: CurlModel

    var body: some View {
        if model.isActive, let top = model.top {
            let size = model.size
            ZStack(alignment: .topLeading) {
                model.paper
                if let beneath = model.beneath {
                    page(beneath)
                }
                switch model.style {
                case .fade:
                    page(top).opacity(1 - model.fade)
                case .curl:
                    curl(top: top, beneath: model.beneath, size: size)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func page(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .frame(width: model.size.width, height: model.size.height)
    }

    /// The leaf drawn by the app's own Metal pipeline (`CurlRenderer`, PageCurl.metal) over the paper and the page
    /// beneath, which it draws itself.
    private func curl(top: UIImage, beneath: UIImage?, size: CGSize) -> some View {
        let corner = model.mirrored ? CGPoint(x: size.width - model.corner.x, y: model.corner.y) : model.corner
        let raw = model.mirrored ? CGPoint(x: size.width - model.finger.x, y: model.finger.y) : model.finger
        // A spread's leaf never goes past its landing: dragged further, it lies where it lands.
        let finger = model.isSpread ? CGPoint(x: max(raw.x, model.spreadLanding), y: raw.y) : raw
        let leafMinX = model.isSpread ? size.width / 2 : 0
        let frame = CurlFrame(size: size, leaf: CGRect(x: leafMinX, y: 0, width: size.width - leafMinX, height: size.height),
                              corner: corner, finger: finger, radius: 0, paper: model.paper, ink: model.ink,
                              isDark: model.isDark, mirrored: model.mirrored, backMode: model.isSpread && beneath != nil,
                              top: top, back: beneath ?? top, beneath: beneath)
        // The radius is asked of the model in its own (unmirrored, unclamped) space, as the finger was.
        let model = model
        let mirrored = model.mirrored
        return MetalCurl(frame: frame) { f in
            model.radius(at: mirrored ? CGPoint(x: size.width - f.x, y: f.y) : f)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// How a completed turn's leaf travels to rest. A spread's leaf falls onto the other page like a sheet
/// settling and stops at the outer corner: the last 42 pt take about 50 ms. Build 15's curve spent
/// 144 ms on them, which read as the page drifting in from the spine. A single page's leaf leaves the
/// screen, so it keeps the turn it had.
enum CurlTiming {
    struct Curve: Equatable {
        var c1x, c1y, c2x, c2y, duration: Double
        var animation: Animation { .timingCurve(c1x, c1y, c2x, c2y, duration: duration) }
    }

    static func landing(isSpread: Bool) -> Curve {
        isSpread ? Curve(c1x: 0.45, c1y: 0, c2x: 0.7, c2y: 1, duration: 0.4)
                 : Curve(c1x: 0.3, c1y: 0.1, c2x: 0.25, c2y: 1, duration: 0.48)
    }
}

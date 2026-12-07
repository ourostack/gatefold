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
    /// Where `beneath` sits on the paper, when it is only the web view's own picture (gatefold#991); nil when it is the
    /// whole page. The strips around the web view are the paper either way: the running head and page number are drawn
    /// live above the overlay (`ReaderScreen`), never in a picture.
    var beneathFrame: CGRect?
    /// Where `top` sits on the paper, when it is only the web view's own picture (a leaf made before the turn,
    /// gatefold#1044); nil when it is the whole page. Drawn on the paper at its frame, the leaf the shader curls is the
    /// same whole page.
    var topFrame: CGRect?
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
    /// This turn is drawn on the Metal layer (`MetalCurlView`, gatefold#1048), and `CurlOverlay` draws nothing. Not
    /// observed: it is set before `isActive` and cleared with it, which `CurlOverlay` does observe.
    @ObservationIgnored var drawnByMetal = false
    /// The Metal layer drawing this curl, ended with it (`reset`).
    @ObservationIgnored weak var metal: MetalCurlView?
    /// UI tests (`CurlDrawn.probing`): where this curl's leaf edge was drawn last, as a fraction of the page's width on
    /// screen, by SwiftUI (`LeafEdgeProbe`) or the Metal layer, for judged turns and a deferred swipe's frames
    /// (`DeferredSwipeFrames`); and how many times `CurlOverlay` built it in SwiftUI, as a curl or a fade. Kept on the model, so a
    /// check that draws a copy of it off screen (`MetalCurlCheck`) never says where the curl on screen is.
    @ObservationIgnored var drawnEdge: Double?
    @ObservationIgnored var builtBySwiftUI = 0

    /// A move of the finger the Metal layer draws over time, as SwiftUI animates it for `CurlOverlay`.
    struct Flight {
        var from: CGPoint
        var to: CGPoint
        var start: CFTimeInterval
        var curve: CurlTiming.Curve
        var landed: (() -> Void)?
    }
    @ObservationIgnored var flight: Flight?

    /// Moves the finger along `curve`: the Metal layer draws it on its way, and `landed` runs once it is there.
    func fly(to target: CGPoint, along curve: CurlTiming.Curve, landed: (() -> Void)? = nil) {
        let now = CACurrentMediaTime()
        flight?.landed?()
        flight = Flight(from: drawnFinger(at: now), to: target, start: now, curve: curve, landed: landed)
        finger = target
    }

    /// Where the Metal layer draws the finger at `time`: on its flight, else where it is. A flight that has arrived
    /// says so (`landed`) once.
    func drawnFinger(at time: CFTimeInterval) -> CGPoint {
        guard let f = flight else { return finger }
        let t = f.curve.duration > 0 ? min(1, max(0, (time - f.start) / f.curve.duration)) : 1
        if t >= 1 {
            flight = nil
            f.landed?()
            return f.to
        }
        let unit = UnitCurve.bezier(startControlPoint: UnitPoint(x: f.curve.c1x, y: f.curve.c1y),
                                    endControlPoint: UnitPoint(x: f.curve.c2x, y: f.curve.c2y))
        let k = unit.value(at: t)
        return CGPoint(x: f.from.x + (f.to.x - f.from.x) * k, y: f.from.y + (f.to.y - f.from.y) * k)
    }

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

    /// The roll's radius with the finger at `finger`.
    func radius(at finger: CGPoint) -> CGFloat {
        guard isSpread else { return baseRadius }
        let leafFinger = mirrored ? size.width - finger.x : finger.x
        let travel = (leafFinger - spreadLanding) / max(1, size.width / 2 * 0.3)
        return max(0.5, baseRadius * min(1, max(0, travel)))
    }

    func reset() {
        // A SwiftUI curl (one before the Metal pipeline is made, or with `-GatefoldMetalCurl NO`) never sets these.
        if drawnByMetal {
            let landed = flight?.landed
            flight = nil
            landed?()
            metal?.end()
            metal = nil
            drawnByMetal = false
        }
        isActive = false
        holding = false
        top = nil
        beneath = nil
        beneathFrame = nil
        topFrame = nil
        fade = 0
    }
}

/// UI tests: whether the curl says where it was drawn (`CurlModel.drawnEdge`). Never on outside tests; unit tests turn
/// it on for an overlay they host (`MetalCurlTests`).
@MainActor enum CurlDrawn {
    static var probing = LaunchOptions.isUITest
}

/// Takes the leaf's edge as SwiftUI draws it, each frame of its animation, not the value it animates to. Its body
/// changes the content, by nothing that shows: SwiftUI never asks a modifier that returns its content unchanged for its
/// body, so the edge was never taken (probe run 47796891691: a SwiftUI turn built 6 times, its edge taken none). Off,
/// its edge stays 0, so nothing animates here and SwiftUI asks for its body only as the curl is built.
nonisolated private struct LeafEdgeProbe: ViewModifier, Animatable {
    var edge: Double
    let model: CurlModel?
    var animatableData: Double {
        get { edge }
        set { edge = newValue }
    }

    @MainActor func body(content: Content) -> some View {
        model?.drawnEdge = edge
        return content.allowsHitTesting(false)
    }
}

struct CurlOverlay: View {
    let model: CurlModel

    /// Whether a curl here may be drawn on the Metal layer instead (`LaunchOptions.metalCurl`, read once). False, as
    /// with `-GatefoldMetalCurl NO`, the body reads nothing of the Metal curl's. Tests set it.
    static var metalMayDraw = LaunchOptions.metalCurl

    var body: some View {
        let _ = LaunchOptions.rbTurnProbe ? RBTurnProbe.body() : ()
        // Read first: a curl the Metal layer draws reads nothing else here but whether it's still showing, so its finger
        // never draws this again. Its end must: an overlay that read nothing observed was never drawn again, and every
        // turn SwiftUI drew after a Metal one (a fade, or a curl whose texture couldn't be made) showed nothing.
        if Self.metalMayDraw && model.drawnByMetal {
            let _ = model.isActive
            EmptyView()
        } else if model.isActive, let top = model.top {
            let size = model.size
            ZStack(alignment: .topLeading) {
                model.paper
                if let beneath = model.beneath {
                    if let frame = model.beneathFrame {
                        Image(uiImage: beneath)
                            .resizable()
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    } else {
                        page(beneath)
                    }
                }
                let probing = CurlDrawn.probing
                let _ = probing ? model.builtBySwiftUI += 1 : ()
                switch model.style {
                case .fade:
                    page(top).opacity(1 - model.fade)
                case .curl:
                    curl(top: top, beneath: model.beneath, size: size)
                        .modifier(LeafEdgeProbe(edge: probing ? Double(model.finger.x / max(1, size.width)) : 0, model: probing ? model : nil))
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// A picture over the whole page. The top kept as its web view's own picture is drawn on the paper where it sits
    /// (`topFrame`), which is the whole page it was taken from: the strips around the web view are the paper. Flattened
    /// into one layer (`drawingGroup`), so the shader samples it as it samples a whole page's picture: left as a stack,
    /// the curl's rolled part sampled it differently, 108,870 pixels up to 57 levels apart mid-curl on CI's iPad
    /// (`TopFrameCheck`, run 47540027931); flattened, none apart in the same comparison drawn on a Mac.
    @ViewBuilder
    private func page(_ image: UIImage) -> some View {
        if image === model.top, let frame = model.topFrame {
            ZStack(alignment: .topLeading) {
                model.paper
                Image(uiImage: image)
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
            .frame(width: model.size.width, height: model.size.height)
            .drawingGroup()
        } else {
            Image(uiImage: image)
                .resizable()
                .frame(width: model.size.width, height: model.size.height)
        }
    }

    @ViewBuilder
    private func curl(top: UIImage, beneath: UIImage?, size: CGSize) -> some View {
        let mirror: CGFloat = model.mirrored ? -1 : 1
        let leafMinX = model.isSpread ? size.width / 2 : 0
        // In mirrored (backward) space the leaf is the left page, drawn as if it were the right one.
        let corner = model.mirrored ? CGPoint(x: size.width - model.corner.x, y: model.corner.y) : model.corner
        let raw = model.mirrored ? CGPoint(x: size.width - model.finger.x, y: model.finger.y) : model.finger
        // A spread's leaf never goes past its landing: dragged further, it lies where it lands.
        let finger = model.isSpread ? CGPoint(x: max(raw.x, model.spreadLanding), y: raw.y) : raw
        // The leaf's back in a spread shows the destination page, passed to the shader as an image
        // (laying it beside the page in a double-width layer drew everything shifted).
        let back = Image(uiImage: beneath ?? top)
        page(top)
            .scaleEffect(x: mirror, y: 1)
            .layerEffect(
                ShaderLibrary.pageCurl(
                    .float(size.width),
                    .float4(leafMinX, 0, size.width, size.height),
                    .float2(corner),
                    .float2(finger),
                    .float(model.radius),
                    .color(model.paper),
                    .color(model.ink),
                    // Only a whole page's picture can be the leaf's back: a spread's never keeps a frame.
                    .float(model.isSpread && beneath != nil && model.beneathFrame == nil ? 1 : 0),
                    .float(model.isDark ? 1 : 0),
                    .image(back),
                    .float(model.mirrored ? 1 : 0)
                ),
                maxSampleOffset: CGSize(width: size.width, height: size.height)
            )
            .frame(width: size.width, height: size.height)
            .clipped()
            .scaleEffect(x: mirror, y: 1)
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

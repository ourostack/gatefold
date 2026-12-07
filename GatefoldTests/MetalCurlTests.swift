import Metal
import SwiftUI
import Testing
import UIKit
@testable import Gatefold

/// The Metal curl (gatefold#1048) draws what SwiftUI's curl draws, and moves its finger as SwiftUI animates it. Each
/// curl is drawn both ways from synthetic pages: `CurlOverlay` through `ImageRenderer`, SwiftUI's shader and all, and
/// `MetalCurlRenderer` off screen. No byte may be more than 1 level apart (`TopFrameCheck.difference`), and two controls
/// show the comparison sees the curl and where the leaf is.
@MainActor @Suite struct MetalCurlTests {
    static let size = CGSize(width: 300, height: 420)
    static let scale: CGFloat = 2

    /// A page of synthetic "text": rows of short dark bars on the paper, with a coloured block, so a shifted or
    /// mirrored sample shows. `wide` draws the block in Display P3's reddest red, outside sRGB, as a wide-colour cover.
    static func page(_ size: CGSize, paper: UIColor, ink: UIColor, seed: Int, wide: Bool = false) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = wide ? .extended : .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            paper.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ink.setFill()
            var y: CGFloat = 20
            var n = seed
            while y < size.height - 20 {
                var x: CGFloat = 16
                while x < size.width - 30 {
                    n = (n &* 1103515245 &+ 12345) & 0x7fffffff
                    let w = CGFloat(8 + n % 28)
                    ctx.fill(CGRect(x: x, y: y, width: min(w, size.width - 16 - x), height: 7))
                    x += w + 5
                }
                y += 14
            }
            (wide ? UIColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1) : UIColor(red: 0.2, green: 0.45, blue: 0.8, alpha: 1)).setFill()
            ctx.fill(CGRect(x: size.width * 0.55, y: size.height * 0.6, width: size.width * 0.3, height: size.height * 0.25))
        }
    }

    /// A curl as `prepareTurn` sets one up.
    static func curl(spread: Bool = false, backward: Bool = false, dark: Bool = false, framedTop: Bool = false,
                     framedBeneath: Bool = false, beneath: Bool = true, wide: Bool = false) -> CurlModel {
        let m = CurlModel()
        let size = spread ? CGSize(width: 600, height: 420) : Self.size
        let paper: UIColor = dark ? UIColor(white: 0.1, alpha: 1) : UIColor(red: 0.98, green: 0.96, blue: 0.91, alpha: 1)
        let ink: UIColor = dark ? UIColor(white: 0.85, alpha: 1) : UIColor(white: 0.12, alpha: 1)
        // A framed picture is the web view's own: the page less a margin, drawn on the paper where it sits.
        let frame = CGRect(x: 12, y: 30, width: size.width - 24, height: size.height - 60)
        m.size = size
        m.style = .curl
        m.isSpread = spread
        m.mirrored = backward
        m.paper = Color(paper)
        m.ink = Color(ink)
        m.isDark = dark
        m.top = page(framedTop ? frame.size : size, paper: paper, ink: ink, seed: 1, wide: wide)
        m.topFrame = framedTop ? frame : nil
        if beneath {
            m.beneath = page(framedBeneath ? frame.size : size, paper: paper, ink: ink, seed: 2)
            m.beneathFrame = framedBeneath ? frame : nil
        }
        m.corner = CGPoint(x: backward ? 0 : size.width, y: size.height)
        m.finger = m.corner
        m.isActive = true
        return m
    }

    static func swiftUI(_ m: CurlModel, finger: CGPoint) -> CGImage? {
        let copy = m.copied()
        copy.finger = finger
        let renderer = ImageRenderer(content: CurlOverlay(model: copy))
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(m.size)
        renderer.isOpaque = true
        return renderer.cgImage
    }

    static func metal(_ m: CurlModel, finger: CGPoint, renderer: MetalCurlRenderer) -> CGImage? {
        guard let topImage = m.top?.cgImage, let top = renderer.texture(topImage) else { return nil }
        let beneath = m.beneath?.cgImage.flatMap { renderer.texture($0) }
        return renderer.image(m.uniforms(finger: finger, scale: scale, beneathReady: beneath != nil), top: top, beneath: beneath,
                              width: Int(m.size.width * scale), height: Int(m.size.height * scale))
    }

    enum Case: String, CaseIterable, CustomTestStringConvertible {
        case page, backward, dark, framedLeaf, framedBeneath, noBeneathYet, spread, spreadBackward, wideColourCover
        var testDescription: String { rawValue }
        @MainActor var model: CurlModel {
            switch self {
            case .page: MetalCurlTests.curl()
            case .backward: MetalCurlTests.curl(backward: true)
            case .dark: MetalCurlTests.curl(dark: true)
            case .framedLeaf: MetalCurlTests.curl(framedTop: true)
            case .framedBeneath: MetalCurlTests.curl(framedBeneath: true)
            case .noBeneathYet: MetalCurlTests.curl(beneath: false)
            case .spread: MetalCurlTests.curl(spread: true)
            case .spreadBackward: MetalCurlTests.curl(spread: true, backward: true)
            case .wideColourCover: MetalCurlTests.curl(wide: true)
            }
        }
    }

    /// The first frame, a frame mid-curl and one near the landing match SwiftUI's; the curl and a 2-point move of the
    /// finger both show in the Metal drawing.
    @Test(arguments: Case.allCases)
    func metalDrawsWhatSwiftUIDraws(_ c: Case) async throws {
        let made = await MetalCurlRenderer.make()
        let renderer = try #require(made, "the Metal curl's pipeline is made")
        let m = c.model
        let w = m.size.width, h = m.size.height
        let along = { (x: CGFloat) in CGPoint(x: m.mirrored ? w - x : x, y: h * 0.85) }
        for (name, finger) in [("first frame", m.corner), ("mid-curl", along(w * 0.7)), ("near landing", along(w * 0.15))] {
            let d = TopFrameCheck.difference(Self.metal(m, finger: finger, renderer: renderer), Self.swiftUI(m, finger: finger))
            #expect(d.over1 == 0, "\(c.rawValue), \(name): Metal against SwiftUI, \(d.line)")
        }
        let mid = along(w * 0.7)
        let metalMid = Self.metal(m, finger: mid, renderer: renderer)
        let curled = TopFrameCheck.difference(Self.metal(m, finger: m.corner, renderer: renderer), metalMid)
        let moved = TopFrameCheck.difference(metalMid, Self.metal(m, finger: CGPoint(x: mid.x + 2, y: mid.y), renderer: renderer))
        #expect(curled.over1 > 0, "\(c.rawValue): the Metal curl drew a curl")
        #expect(moved.over1 > 0, "\(c.rawValue): the comparison sees a 2-point move of the finger")
    }

    /// On a P3 screen the curl draws into extended-range sRGB (`bgr10_xr`), so a wide-colour picture keeps its colours
    /// past sRGB through the turn, as SwiftUI's layer does. Display P3's reddest red, drawn through the on-screen
    /// pipeline and read back, is red above 1 and green and blue below 0 in extended sRGB. The control, an sRGB blue
    /// drawn the same way, reads back as itself, so the reading is right and the excess is the picture's.
    /// Only on a device that renders extended range: CI's simulator (family Apple2) doesn't, so a device is its first run.
    @Test(.enabled(if: MetalCurlRenderer.rendersWide)) func onAP3ScreenAWideRedGetsPastSRGB() async throws {
        #expect(MetalCurlRenderer.screenFormat(wideGamut: true) == .bgr10_xr)
        #expect(MetalCurlRenderer.screenFormat(wideGamut: false) == .bgra8Unorm)
        #expect(MetalCurlRenderer.colorspace(for: .bgr10_xr)?.name == CGColorSpace.extendedSRGB)
        #expect(MetalCurlRenderer.colorspace(for: .bgra8Unorm)?.name == CGColorSpace.sRGB)
        let made = await MetalCurlRenderer.make(format: .bgr10_xr)
        let renderer = try #require(made, "the simulator's Metal made the curl's pipeline into bgr10_xr")
        // The middle of `page`'s coloured block, in pixels, on the first frame: the leaf lies flat.
        let at = (x: Int(Self.size.width * 0.7 * Self.scale), y: Int(Self.size.height * 0.725 * Self.scale))
        let red = try #require(Self.screenPixel(Self.curl(wide: true), renderer: renderer, at: at), "the P3 red was drawn")
        let blue = try #require(Self.screenPixel(Self.curl(), renderer: renderer, at: at), "the sRGB blue was drawn")
        print("METALCURL extended sRGB read back from bgr10_xr: P3 red \(red), sRGB blue \(blue)")
        #expect(red.x > 1 && red.y < 0 && red.z < 0, "a P3 red shows past sRGB on a P3 screen: \(red)")
        let want = SIMD3<Float>(0.2, 0.45, 0.8)
        #expect(abs(blue.x - want.x) < 0.01 && abs(blue.y - want.y) < 0.01 && abs(blue.z - want.z) < 0.01,
                "an sRGB blue reads back as itself: \(blue)")
    }

    /// The layer takes the format of the pipeline that draws into it, never the screen's: a pipeline made for a P3
    /// screen, then a curl in a window on an sRGB screen (an external display, say), draws into the pipeline's
    /// extended-range format, with no mismatch, and keeps that pipeline. Only a P3 screen under an 8-bit pipeline has
    /// it made again, with SwiftUI drawing until it is.
    @Test(.enabled(if: MetalCurlRenderer.rendersWide)) func aP3PipelineDrawsInItsOwnFormatOnAnSRGBScreen() async throws {
        #expect(!MetalCurl.remakes(.bgr10_xr, forWideScreen: false), "an sRGB screen keeps a P3 pipeline")
        #expect(!MetalCurl.remakes(.bgr10_xr, forWideScreen: true))
        #expect(!MetalCurl.remakes(.bgra8Unorm, forWideScreen: false))
        #expect(MetalCurl.remakes(.bgra8Unorm, forWideScreen: true), "a P3 screen has an 8-bit pipeline made again")
        let made = await MetalCurlRenderer.make(format: .bgr10_xr)
        let renderer = try #require(made, "the simulator's Metal made the curl's pipeline into bgr10_xr")
        let m = Self.curl()
        let view = MetalCurlView(model: m)
        view.traitOverrides.displayGamut = .SRGB
        #expect(view.traitCollection.displayGamut == .SRGB)
        view.adopt(renderer)
        #expect(view.drawableFormat == renderer.format, "the layer took the pipeline's format, \(view.drawableFormat.rawValue)")
        // Drawn into that format, the page's blue block reads back as itself: the frame was drawn.
        let at = (x: Int(Self.size.width * 0.7 * Self.scale), y: Int(Self.size.height * 0.725 * Self.scale))
        let blue = try #require(Self.screenPixel(m, renderer: renderer, at: at), "the curl was drawn")
        #expect(abs(blue.x - 0.2) < 0.01 && abs(blue.y - 0.45) < 0.01 && abs(blue.z - 0.8) < 0.01, "drawn: \(blue)")
    }

    /// A device that renders no extended-range format is never asked for one: the pipeline into `bgr10_xr` isn't made,
    /// and the app goes on. Asked anyway, Metal's check of the descriptor aborted every launch on CI's simulator (probe
    /// runs 47751100451 and 47754290884), the throwing form too.
    @Test(.enabled(if: !MetalCurlRenderer.rendersWide)) func aDeviceWithoutExtendedRangeIsNeverAskedForIt() async {
        let wide = await MetalCurlRenderer.make(format: .bgr10_xr)
        let narrow = await MetalCurlRenderer.make()
        #expect(wide == nil, "no extended-range pipeline on this device")
        #expect(narrow != nil, "the 8-bit one is made")
    }

    /// The first frame of `m`'s curl drawn into the renderer's screen format, as a drawable is, and its colour at `at`
    /// (pixels from the top left) in extended sRGB. `bgr10_xr` packs red, green and blue in 10 bits each, from the high
    /// bits down, with 384 for 0 and 894 for 1.
    static func screenPixel(_ m: CurlModel, renderer: MetalCurlRenderer, at: (x: Int, y: Int)) -> SIMD3<Float>? {
        guard renderer.format == .bgr10_xr, let topImage = m.top?.cgImage, let top = renderer.texture(topImage) else { return nil }
        let beneath = m.beneath?.cgImage.flatMap { renderer.texture($0) }
        let w = Int(m.size.width * scale), h = Int(m.size.height * scale)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: renderer.format, width: w, height: h, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard let target = renderer.device.makeTexture(descriptor: descriptor), let commands = renderer.queue.makeCommandBuffer()
        else { return nil }
        renderer.encode(m.uniforms(finger: m.corner, scale: scale, beneathReady: beneath != nil), top: top, beneath: beneath,
                        into: target, commands: commands)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed, commands.error == nil else { return nil }
        var packed: UInt32 = 0
        target.getBytes(&packed, bytesPerRow: 4, from: MTLRegionMake2D(at.x, at.y, 1, 1), mipmapLevel: 0)
        func component(_ shift: UInt32) -> Float { (Float((packed >> shift) & 0x3ff) - 384) / 510 }
        return SIMD3(component(20), component(10), component(0))
    }

    /// The finger flies along the curve SwiftUI animates it on, lands where it was sent, and says so once.
    @Test func aFlightFollowsItsCurveAndLandsOnce() {
        let m = CurlModel()
        m.size = Self.size
        m.finger = CGPoint(x: 300, y: 420)
        var landings = 0
        m.fly(to: CGPoint(x: 0, y: 420), along: CurlTiming.Curve(c1x: 0.3, c1y: 0.1, c2x: 0.25, c2y: 1, duration: 0.5)) { landings += 1 }
        let start = m.flight?.start ?? 0
        #expect(m.finger == CGPoint(x: 0, y: 420), "the model holds where the finger goes, as SwiftUI's animation does")
        let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.3, y: 0.1), endControlPoint: UnitPoint(x: 0.25, y: 1))
        let half = m.drawnFinger(at: start + 0.25)
        #expect(abs(half.x - (300 - 300 * curve.value(at: 0.5))) < 0.01, "half-way in time, the finger is where the curve has it: \(half)")
        #expect(landings == 0, "not landed half-way")
        #expect(m.drawnFinger(at: start + 0.6) == CGPoint(x: 0, y: 420), "it lands where it was sent")
        _ = m.drawnFinger(at: start + 0.7)
        #expect(landings == 1, "it says it landed once")
    }

    /// A curl ended mid-flight (the book closed) still says its flight landed, so the turn waiting on it goes on.
    @Test func aResetLandsTheFlight() {
        let m = CurlModel()
        m.drawnByMetal = true  // only a Metal turn flies its finger
        var landings = 0
        m.fly(to: .zero, along: CurlTiming.landing(isSpread: false)) { landings += 1 }
        m.reset()
        #expect(landings == 1)
        #expect(m.flight == nil)
    }

    static func blank() -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in }.cgImage
    }
}

extension MetalCurlTests {
    /// `CurlOverlay` as the reader hosts it, and the switches it reads (`metalMayDraw`, `CurlDrawn.probing`), one test at
    /// a time: a test that sets one back while another waits on SwiftUI would change what that one tests.
    @MainActor @Suite(.serialized) struct OnScreen {
        /// A curl the Metal layer draws: `CurlOverlay` draws nothing, whatever the finger.
        @Test func swiftUIDrawsNothingForAMetalCurl() {
            let m = MetalCurlTests.curl()
            m.drawnByMetal = true
            CurlOverlay.metalMayDraw = true
            defer { CurlOverlay.metalMayDraw = LaunchOptions.metalCurl }
            let renderer = ImageRenderer(content: CurlOverlay(model: m).frame(width: MetalCurlTests.size.width, height: MetalCurlTests.size.height))
            renderer.scale = 1
            let image = renderer.cgImage
            #expect(image == nil || TopFrameCheck.difference(image, MetalCurlTests.blank()).over1 == 0, "nothing drawn over the page")
        }

        /// `CurlOverlay` on screen in a window, as the reader hosts it.
        @MainActor final class Hosted {
            let window: UIWindow
            init(_ m: CurlModel) throws {
                let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
                window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: CGPoint(x: 0, y: 200), size: MetalCurlTests.size)
                let host = UIHostingController(rootView: CurlOverlay(model: m))
                host.view.backgroundColor = .clear
                host.safeAreaRegions = []
                window.rootViewController = host
                window.isHidden = false
            }
            func close() { window.isHidden = true }
            /// Waits up to a second for `done`, letting SwiftUI draw.
            @discardableResult func waits(for done: () -> Bool) async -> Bool {
                for _ in 0..<50 {
                    window.rootViewController?.view.layoutIfNeeded()
                    if done() { return true }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return done()
            }
        }

        /// A curl SwiftUI draws gives its leaf's edge as drawn (`LeafEdgeProbe`), which the judged turns read: a probe
        /// SwiftUI never asks for its body says every frame of a SwiftUI turn was blank (probe run 47796891691: the curl
        /// built 6 times, its edge taken none).
        @Test func aSwiftUICurlGivesItsLeafsEdge() async throws {
            CurlDrawn.probing = true
            defer { CurlDrawn.probing = LaunchOptions.isUITest }
            let m = MetalCurlTests.curl()
            let hosted = try Hosted(m)
            defer { hosted.close() }
            let built = await hosted.waits { m.builtBySwiftUI > 0 }
            #expect(built, "SwiftUI built the curl")
            let first = await hosted.waits { m.drawnEdge != nil }
            #expect(first, "the leaf's edge was taken")
            #expect(m.drawnEdge == 1, "at the corner, the edge is the page's right side: \(String(describing: m.drawnEdge))")
            m.finger = CGPoint(x: MetalCurlTests.size.width / 2, y: MetalCurlTests.size.height * 0.85)
            let moved = await hosted.waits { m.drawnEdge == 0.5 }
            #expect(moved, "the edge follows the finger: \(String(describing: m.drawnEdge))")
        }

        /// A turn SwiftUI draws after one the Metal layer drew still shows: a fade, or a curl whose leaf's texture couldn't
        /// be made or that came while the pipeline is made again for another screen's colour. The overlay that drew nothing for the
        /// Metal turn read nothing observed, so nothing told SwiftUI to draw it again.
        @Test(arguments: [CurlModel.Style.curl, .fade])
        func aSwiftUITurnAfterAMetalTurnIsDrawn(_ style: CurlModel.Style) async throws {
            CurlOverlay.metalMayDraw = true
            CurlDrawn.probing = true
            defer { CurlOverlay.metalMayDraw = LaunchOptions.metalCurl; CurlDrawn.probing = LaunchOptions.isUITest }
            let m = MetalCurlTests.curl()
            m.isActive = false
            let hosted = try Hosted(m)
            defer { hosted.close() }
            await hosted.waits { false }

            // A Metal turn: the overlay draws nothing.
            let top = m.top
            m.drawnByMetal = true
            m.isActive = true
            await hosted.waits { false }
            m.reset()
            await hosted.waits { false }

            // A SwiftUI turn: a fade, the likeliest after a Metal one in real reading, or a curl.
            m.builtBySwiftUI = 0
            m.style = style
            m.top = top
            m.isActive = true
            let built = await hosted.waits { m.builtBySwiftUI > 0 }
            #expect(built, "SwiftUI built the \(style) after the Metal turn")
        }
    }
}

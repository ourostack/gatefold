import Metal
import QuartzCore
import SwiftUI
import UIKit

/// The page curl on a Metal layer (gatefold#1048). The SwiftUI curl
/// (`CurlOverlay`'s `layerEffect`) is drawn again on main about once a frame for the whole of every turn, 124 to 198 ms
/// a turn on CI's iPad, though only the shader's arguments change. Here the turn's pictures go up as textures once, and
/// a display link that runs only while a curl shows has the GPU draw each frame from them: main only sets the finger.
///
/// The pipeline is made off main from the app's first frame (`prepare`), at utility priority, never at the first turn:
/// #1047 measured 490 to 1040 ms of RenderBox pipeline compiles on main in the first SwiftUI curl. A turn that comes
/// before it is made is drawn by SwiftUI, and the turn counts say so (`TurnFrames.Drawn`): once none is, SwiftUI's curl
/// goes. On CI's fresh simulator the pipeline took 25 to 40 s (#1059's verify, PR 2's probe runs 47644157215 and
/// 47653573906). Started once launch had gone quiet, 20 to 23 s after launch there, it was made 15 to 25 s after his
/// first page was ready, so his first turns would have been SwiftUI's; it starts at the first frame instead.
/// What the curl's pipeline was made into, for the turn counts (`GatefoldTelemetry.turnFramesProperties`): its format,
/// and whether it is 8-bit because the device can't render extended range or because Metal turned the extended-range
/// one down. Counts only.
struct CurlPipeline: Equatable, Sendable {
    enum Fallback: String, Sendable {
        /// Made in the format asked for.
        case none
        /// 8-bit, as the device renders no extended-range format (`MetalCurlRenderer.rendersWide`).
        case unsupported
        /// 8-bit, after the extended-range pipeline came back as an error.
        case error
    }
    /// "bgr10_xr", "bgra8Unorm", or "none" before one is made.
    var format: String
    var fallback: Fallback
    static let notMade = CurlPipeline(format: "none", fallback: .none)
}

@MainActor
enum MetalCurl {
    /// The made pipeline, once it is; nil until then, or without the option.
    private(set) static var renderer: MetalCurlRenderer? {
        didSet {
            guard let renderer else { return }
            pipeline.format = renderer.format == MetalCurlRenderer.wideFormat ? "bgr10_xr" : "bgra8Unorm"
        }
    }
    /// What the pipeline was made into, for the turn counts.
    private(set) static var pipeline = CurlPipeline.notMade
    private static var preparing = false
    /// UI tests: how long the pipeline took, "<ms> ms at <s> s after launch" (`reader.metalPipeline`); nil until made.
    private(set) static var madeForTest: String?
    /// UI tests: told `madeForTest` once it is, on main.
    static var onMadeForTest: ((String) -> Void)?

    /// UI tests: turns landed so far, and the wait that keeps a made pipeline back (`metalCurlHeldTurns`).
    private static var turnsLanded = 0
    private static var heldUntilLanded: CheckedContinuation<Void, Never>?
    /// UI tests: a turn has landed; the held pipeline is let go once enough have.
    static func turnLanded() {
        turnsLanded += 1
        guard turnsLanded >= LaunchOptions.metalCurlHeldTurns, let held = heldUntilLanded else { return }
        heldUntilLanded = nil
        held.resume()
    }

    /// Whether a turn in this style is drawn here: the option is on, the pipeline is made and the turn curls (the fade
    /// stays SwiftUI's, which only changes an opacity), and the pipeline suits the screen the turn is on (`wideScreen`:
    /// its window's gamut is P3). One that doesn't is made again, and the turns until it is are SwiftUI's, as before
    /// the first one is made, and counted the same way.
    static func draws(_ style: CurlModel.Style, wideScreen: Bool) -> Bool {
        guard LaunchOptions.metalCurl, style == .curl, let renderer else { return false }
        guard !wideFailed, remakes(renderer.format, forWideScreen: wideScreen) else { return true }
        remakeWide()
        return false
    }

    /// Whether a pipeline into `format` is made again for a screen: only for a P3 screen under an 8-bit sRGB one, which
    /// would clamp a wide-colour page on it. An extended-range drawable on an sRGB screen shows sRGB, and the layer
    /// always takes the pipeline's format (`MetalCurlView.adopt`), so the two never disagree.
    nonisolated static func remakes(_ format: MTLPixelFormat, forWideScreen wide: Bool) -> Bool {
        wide && format != MetalCurlRenderer.wideFormat
    }

    /// The pipeline is being made again for a P3 screen (`remakeWide`).
    private(set) static var remaking = false
    /// An extended-range pipeline wasn't made on this device: the 8-bit one draws on a P3 screen too, clamping a
    /// wide-colour page during the curl, rather than every turn going to SwiftUI.
    private static var wideFailed = false

    /// Makes the pipeline again into extended range, off main at utility priority, as the first one is made; the
    /// renderer is swapped once it is. A launch with no window yet made an 8-bit one (`prepare`).
    private static func remakeWide() {
        guard !remaking else { return }
        remaking = true
        let checks = LaunchOptions.checksMetalCurl, began = ContinuousClock.now
        readerLog.notice("metal curl: the turn is on a P3 screen and the pipeline is 8-bit sRGB; it is made again in extended sRGB, and turns are SwiftUI's until it is")
        Task {
            guard await Task.detached(priority: .utility, operation: { MetalCurlRenderer.rendersWide }).value else {
                (wideFailed, remaking) = (true, false)
                pipeline.fallback = .unsupported
                readerLog.notice("metal curl: this device renders no extended-range format; the 8-bit pipeline stays")
                return
            }
            let made = await Task.detached(priority: .utility) {
                await MetalCurlRenderer.make(format: MetalCurlRenderer.wideFormat, checks: checks)
            }.value
            if let made { renderer = made } else { wideFailed = true; pipeline.fallback = .error }
            remaking = false
            readerLog.notice("metal curl: the extended sRGB pipeline \(made == nil ? "was not made; the 8-bit one stays" : "made", privacy: .public) in \(ReaderModel.ms(since: began), privacy: .public) ms")
        }
    }

    /// Makes the device, its library and the curl's pipeline off main, from the first frame: at utility priority, so the
    /// compile yields to the open, and not waiting for launch to go quiet, which put it past his first page.
    static func prepare() async {
        guard LaunchOptions.metalCurl, !preparing else { return }
        preparing = true
        let began = ContinuousClock.now
        // The screen's gamut, from a window scene's screen, so the first compile is already in the screen's format: one
        // made before it would be 8-bit, and a P3 screen would have it made again at its first turn, two cold compiles
        // and twice the turns drawn by SwiftUI. It is called from the window's first frame, so a scene is there; if one
        // ever isn't, the compile waits for a scene to come to the front.
        var screens = windowScreens()
        if screens.isEmpty {
            readerLog.notice("metal curl: no window scene yet at the pipeline's start; it waits for one to come to the front")
            await sceneActivates()
            screens = windowScreens()
        }
        let wide = screens.contains { $0.traitCollection.displayGamut == .P3 }
        var format = MetalCurlRenderer.screenFormat(wideGamut: wide)
        let checks = LaunchOptions.checksMetalCurl
        // Only a device that renders into the extended-range formats is asked for one: Metal's check of the descriptor
        // aborted the app on CI's simulator (family Apple2) in every launch of probe runs 47751100451 and 47754290884,
        // the throwing form too, with API validation on.
        if format != MetalCurlRenderer.pixelFormat,
           !(await Task.detached(priority: .utility, operation: { MetalCurlRenderer.rendersWide }).value) {
            format = MetalCurlRenderer.pixelFormat
            wideFailed = true
            pipeline.fallback = .unsupported
            readerLog.notice("metal curl: a P3 screen, but this device renders no extended-range format; the pipeline is 8-bit sRGB")
        }
        var made = await Task.detached(priority: .utility) { await MetalCurlRenderer.make(format: format, checks: checks) }.value
        if made == nil, format != MetalCurlRenderer.pixelFormat {
            wideFailed = true
            pipeline.fallback = .error
            readerLog.notice("metal curl: the extended sRGB pipeline was not made; making the 8-bit one")
            made = await Task.detached(priority: .utility) { await MetalCurlRenderer.make(checks: checks) }.value
        }
        let ms = ReaderModel.ms(since: began), at = LaunchClock.sinceLaunch
        if turnsLanded < LaunchOptions.metalCurlHeldTurns { await withCheckedContinuation { heldUntilLanded = $0 } }
        renderer = made
        let screen = screens.isEmpty ? "no screen (no window scene)" : wide ? "a P3 screen" : "an sRGB screen"
        let into = made.map { $0.format == MetalCurlRenderer.wideFormat ? "extended sRGB (bgr10_xr)" : "8-bit sRGB (bgra8Unorm)" } ?? "nothing"
        readerLog.notice("metal curl: pipeline \(made == nil ? "not made" : "made", privacy: .public) off main in \(ms, privacy: .public) ms, at \(at, privacy: .public) s after launch, into \(into, privacy: .public) for \(screen, privacy: .public)")
        guard LaunchOptions.isUITest else { return }
        let said = "\(made == nil ? "not made" : "\(ms) ms") at \(at) s after launch"
        madeForTest = said
        onMadeForTest?(said)
    }
}

extension MetalCurl {
    /// The screens of the app's window scenes.
    fileprivate static func windowScreens() -> [UIScreen] {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }
    }

    /// Returns once a scene has come to the front (`UIScene.didActivateNotification`), or at once if one has a screen.
    fileprivate static func sceneActivates() async {
        guard windowScreens().isEmpty else { return }
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            sceneWaiters.append(waiter)
            guard sceneObserver == nil else { return }
            sceneObserver = NotificationCenter.default.addObserver(
                forName: UIScene.didActivateNotification, object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { sceneActivated() }
            }
        }
    }

    private static var sceneObserver: NSObjectProtocol?
    private static var sceneWaiters: [CheckedContinuation<Void, Never>] = []

    private static func sceneActivated() {
        if let observer = sceneObserver { NotificationCenter.default.removeObserver(observer) }
        sceneObserver = nil
        let waiting = sceneWaiters
        sceneWaiters = []
        waiting.forEach { $0.resume() }
    }
}

/// A texture handed from the thread that made it to main: made and filled there, then only read by the GPU.
struct MadeTexture: @unchecked Sendable {
    let texture: MTLTexture?
}

/// The device, queue and pipeline: made once, off main.
final class MetalCurlRenderer: Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    /// What the curl draws into on screen (`screenFormat`), and the pipeline for it.
    let format: MTLPixelFormat
    let pipeline: MTLRenderPipelineState
    /// The pixel check's pipeline, into 8-bit sRGB (`image`), when the screen's format is another; nil when it is the
    /// same, or no check was asked for.
    private let checkPipeline: MTLRenderPipelineState?
    /// 8-bit sRGB: an sRGB picture's texture, an sRGB screen's drawable and the pixel check's frames.
    static let pixelFormat = MTLPixelFormat.bgra8Unorm
    /// A P3 screen's drawable: extended-range sRGB in 10 bits a component, still 4 bytes a pixel. A wide-colour
    /// picture's texture holds its colours past sRGB (`texture`), and drawn into 8-bit sRGB they were clamped on
    /// screen for the length of the curl, then came back at the landing, where SwiftUI's layer keeps them.
    static let wideFormat = MTLPixelFormat.bgr10_xr

    private init(device: MTLDevice, queue: MTLCommandQueue, format: MTLPixelFormat, pipeline: MTLRenderPipelineState,
                 checkPipeline: MTLRenderPipelineState?) {
        self.device = device
        self.queue = queue
        self.format = format
        self.pipeline = pipeline
        self.checkPipeline = checkPipeline
    }

    /// The drawable's format for a screen: extended-range on a P3 screen (every iPhone and iPad Gatefold runs on).
    nonisolated static func screenFormat(wideGamut: Bool) -> MTLPixelFormat { wideGamut ? wideFormat : pixelFormat }

    /// The colour space a drawable in `format` holds: extended sRGB for the extended-range format, else sRGB.
    nonisolated static func colorspace(for format: MTLPixelFormat) -> CGColorSpace? {
        CGColorSpace(name: format == wideFormat ? CGColorSpace.extendedSRGB : CGColorSpace.sRGB)
    }

    /// The curl's pipeline as it is made into `format`, on `device`'s default library.
    nonisolated private static func descriptor(on device: MTLDevice, format: MTLPixelFormat) -> MTLRenderPipelineDescriptor? {
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "metalCurlVertex"),
              let fragment = library.makeFunction(name: "metalCurlFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Page curl"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = format
        return descriptor
    }

    /// Where the pipeline is asked for: a utility queue, so the compiler service it asks inherits a low priority and
    /// can't compete with the first page. On CI's fresh simulator the compile took 27 to 40 s (#1059's verify, PR 2's
    /// probe run 47644157215), and that launch's first page showed no words for 200 reads meanwhile.
    nonisolated private static let asking = DispatchQueue(label: "Page curl pipeline", qos: .utility)

    /// Made on `asking`, so the compile never waits on the caller's thread and runs at utility priority, with the
    /// throwing `makeRenderPipelineState`: a descriptor the device rejects comes back as an error, and the caller makes
    /// the 8-bit pipeline instead. The completion-handler form aborted the app on one: CI's simulator, asked for the
    /// extended-range pipeline, crashed every launch of probe run 47751100451 in Metal's descriptor check. Into `format`
    /// on screen; with `checks` (the pixel check, UI tests only) also into 8-bit sRGB when `format` is another.
    nonisolated static func make(format: MTLPixelFormat = pixelFormat, checks: Bool = false) async -> MetalCurlRenderer? {
        let formats = checks && format != pixelFormat ? [format, pixelFormat] : [format]
        let made: (MTLDevice, MTLCommandQueue, [MTLRenderPipelineState])? = await withCheckedContinuation { c in
            asking.async {
                guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
                    return c.resume(returning: nil)
                }
                readerLog.notice("metal curl: making the pipeline on \(device.name, privacy: .public), \(family(of: device), privacy: .public)")
                // Never asked of a device that can't render into it: Metal's check aborts rather than throw (`prepare`).
                if formats.contains(wideFormat), !rendersWide(on: device) { return c.resume(returning: nil) }
                c.resume(returning: compile(formats, on: device).map { (device, queue, $0) })
            }
        }
        guard let (device, queue, states) = made, let pipeline = states.first else { return nil }
        return MetalCurlRenderer(device: device, queue: queue, format: format, pipeline: pipeline,
                                 checkPipeline: states.count > 1 ? states[1] : nil)
    }

    /// Whether this device renders into the extended-range formats (`bgr10_xr`): Apple3 and later do, Apple2 doesn't
    /// (Apple's Metal Feature Set Tables, 2026-10-23, page 15). CI's simulator reports Apple2.
    nonisolated static var rendersWide: Bool { MTLCreateSystemDefaultDevice().map(rendersWide(on:)) ?? false }

    nonisolated static func rendersWide(on device: MTLDevice) -> Bool { device.supportsFamily(.apple3) }

    /// The newest Apple GPU family `device` reports, for the log: Apple3 and later render into the extended-range
    /// formats, Apple2 doesn't (Apple's Metal Feature Set Tables, 2026-10-23, page 15).
    nonisolated static func family(of device: MTLDevice) -> String {
        let families: [(MTLGPUFamily, String)] = [(.apple9, "Apple9"), (.apple8, "Apple8"), (.apple7, "Apple7"), (.apple6, "Apple6"),
                                                  (.apple5, "Apple5"), (.apple4, "Apple4"), (.apple3, "Apple3"), (.apple2, "Apple2")]
        return families.first { device.supportsFamily($0.0) }.map { "family \($0.1)" } ?? "no Apple family"
    }

    /// Each format's pipeline in turn, or nil if one wasn't made.
    nonisolated private static func compile(_ formats: [MTLPixelFormat], on device: MTLDevice) -> [MTLRenderPipelineState]? {
        var made: [MTLRenderPipelineState] = []
        for format in formats {
            guard let descriptor = descriptor(on: device, format: format) else { return nil }
            do {
                made.append(try device.makeRenderPipelineState(descriptor: descriptor))
            } catch {
                readerLog.notice("metal curl: the pipeline into \(format.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        return made
    }

    /// A picture as a texture, off main, holding what the SwiftUI curl's layer holds: 8-bit sRGB for an sRGB picture, and
    /// for a wide-colour one (16 bits a component, or a wide gamut) half floats in extended sRGB, whose colours past sRGB
    /// the curl shades before they are clamped, as SwiftUI's layer does. Drawn into 8 bits first, a Display P3 red was
    /// up to 44 levels apart from SwiftUI's mid-curl, over 20,000 pixels near the landing (MetalCurlTests).
    nonisolated func texture(_ image: CGImage) -> MTLTexture? {
        let w = image.width, h = image.height
        let wide = image.bitsPerComponent > 8 || (image.colorSpace?.isWideGamutRGB ?? false)
        let bytesPerPixel = wide ? 8 : 4
        guard w > 0, h > 0, let space = CGColorSpace(name: wide ? CGColorSpace.extendedSRGB : CGColorSpace.sRGB) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: wide ? .rgba16Float : Self.pixelFormat,
                                                                  width: w, height: h, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let info = wide
            ? CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
            : CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        var bytes = [UInt8](repeating: 0, count: w * h * bytesPerPixel)
        let drew: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: wide ? 16 : 8,
                                      bytesPerRow: w * bytesPerPixel, space: space, bitmapInfo: info)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: buffer.baseAddress!, bytesPerRow: w * bytesPerPixel)
            return true
        }
        return drew ? texture : nil
    }

    /// A texture's bytes, for the log and the counts.
    nonisolated static func bytes(of texture: MTLTexture) -> Int {
        texture.width * texture.height * (texture.pixelFormat == .rgba16Float ? 8 : 4)
    }

    /// The curl's arguments, laid out as `CurlUniforms` in MetalCurl.metal.
    struct Uniforms {
        var size: SIMD2<Float>
        var scale: Float
        var mirror: Float
        var leaf: SIMD4<Float>
        var corner: SIMD2<Float>
        var finger: SIMD2<Float>
        var radius: Float
        var backMode: Float
        var dark: Float
        var topFramed: Float
        var topFrame: SIMD4<Float>
        var beneathKind: Float
        var beneathFrame: SIMD4<Float>
        var paper: SIMD4<Float>
        var ink: SIMD4<Float>
    }

    /// One frame into `target`: the drawable on screen, or a texture for the pixel check, with the pipeline for its format.
    nonisolated func encode(_ uniforms: Uniforms, top: MTLTexture, beneath: MTLTexture?, into target: MTLTexture,
                            commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let state = target.pixelFormat == format ? pipeline : checkPipeline
        guard let state, let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(state)
        var u = uniforms
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(top, index: 0)
        encoder.setFragmentTexture(beneath ?? top, index: 1)
        // The leaf's back in a spread is the page beneath; `backMode` says when it is sampled.
        encoder.setFragmentTexture(beneath ?? top, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

extension CurlModel {
    /// The shader's arguments for the curl with its finger at `finger`, as `CurlOverlay.curl` passes them.
    @MainActor func uniforms(finger drawn: CGPoint, scale: CGFloat, beneathReady: Bool) -> MetalCurlRenderer.Uniforms {
        let w = size.width, h = size.height
        let leafMinX = isSpread ? w / 2 : 0
        let corner = mirrored ? CGPoint(x: w - self.corner.x, y: self.corner.y) : self.corner
        let raw = mirrored ? CGPoint(x: w - drawn.x, y: drawn.y) : drawn
        let finger = isSpread ? CGPoint(x: max(raw.x, spreadLanding), y: raw.y) : raw
        func rect(_ r: CGRect?) -> SIMD4<Float> {
            guard let r else { return .zero }
            return SIMD4(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY))
        }
        let beneathKind: Float = !beneathReady || beneath == nil ? 0 : beneathFrame == nil ? 1 : 2
        return .init(
            size: SIMD2(Float(w), Float(h)),
            scale: Float(scale),
            mirror: mirrored ? 1 : 0,
            leaf: SIMD4(Float(leafMinX), 0, Float(w), Float(h)),
            corner: SIMD2(Float(corner.x), Float(corner.y)),
            finger: SIMD2(Float(finger.x), Float(finger.y)),
            radius: Float(radius(at: drawn)),
            backMode: isSpread && beneathReady && beneath != nil && beneathFrame == nil ? 1 : 0,
            dark: isDark ? 1 : 0,
            topFramed: topFrame == nil ? 0 : 1,
            topFrame: rect(topFrame),
            beneathKind: beneathKind,
            beneathFrame: rect(beneathFrame),
            paper: Self.premultiplied(paper),
            ink: Self.premultiplied(ink))
    }

    /// A colour's sRGB components, premultiplied, as SwiftUI passes `.color` to a shader.
    @MainActor static func premultiplied(_ color: Color) -> SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4(Float(r * a), Float(g * a), Float(b * a), Float(a))
    }
}

/// The curl's Metal layer, over the SwiftUI overlay's place. Its display link runs only while a curl shows (`begin` to
/// `end`), and each frame draws the finger where its flight has it (`CurlModel.drawnFinger`).
@MainActor
final class MetalCurlView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    let model: CurlModel
    private var link: CADisplayLink?
    private var top: MTLTexture?
    private var beneath: MTLTexture?
    /// The picture `beneath` was made from, so a new one is uploaded once.
    private weak var beneathImage: UIImage?
    private var uploading: UIImage?
    /// Frames drawn in this curl, for the log.
    private(set) var framesDrawn = 0

    init(model: CurlModel) {
        self.model = model
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = true
        isHidden = true
        accessibilityElementsHidden = true
        metalLayer.pixelFormat = MetalCurlRenderer.pixelFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.maximumDrawableCount = 3
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The turn's leaf as a texture, made off main; the turn waits for it before the curl shows. Returns its bytes.
    func prepare(top image: UIImage, renderer: MetalCurlRenderer) async -> Int? {
        guard let cg = image.cgImage else { return nil }
        let made = await Task.detached(priority: .userInitiated) { MadeTexture(texture: renderer.texture(cg)) }.value.texture
        top = made
        return made.map(MetalCurlRenderer.bytes(of:))
    }

    /// Shows the curl and starts its display link, at the display's highest rate.
    func begin() {
        guard top != nil, let renderer = MetalCurl.renderer else { return }
        frame = superview?.bounds ?? frame
        adopt(renderer)
        metalLayer.contentsScale = window?.screen.scale ?? traitCollection.displayScale
        metalLayer.drawableSize = CGSize(width: bounds.width * metalLayer.contentsScale, height: bounds.height * metalLayer.contentsScale)
        framesDrawn = 0
        isHidden = false
        draw(at: CACurrentMediaTime())
        link?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        let most = Float(window?.screen.maximumFramesPerSecond ?? 60)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, most), maximum: most, preferred: most)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The layer takes the device and the drawable format of the pipeline that will draw into it, never the screen's
    /// format at the moment: a drawable in another format than the pipeline's is a Metal validation failure, or a curl
    /// that never draws (a window moved to an external sRGB display under a P3 pipeline, for one).
    func adopt(_ renderer: MetalCurlRenderer) {
        metalLayer.device = renderer.device
        guard metalLayer.pixelFormat != renderer.format else { return }
        metalLayer.pixelFormat = renderer.format
        metalLayer.colorspace = MetalCurlRenderer.colorspace(for: renderer.format)
    }

    /// The drawable format the layer has now, for the tests.
    var drawableFormat: MTLPixelFormat { metalLayer.pixelFormat }

    /// Stops the display link and lets the turn's textures go, at the landing.
    func end() {
        link?.invalidate()
        link = nil
        isHidden = true
        top = nil
        beneath = nil
        beneathImage = nil
        uploading = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        draw(at: link.targetTimestamp)
    }

    private func draw(at time: CFTimeInterval) {
        guard model.isActive, let renderer = MetalCurl.renderer, let top else { return }
        uploadBeneathIfNew(renderer)
        let finger = model.drawnFinger(at: time)
        if CurlDrawn.probing { model.drawnEdge = Double(finger.x / max(1, model.size.width)) }
        // A renderer made again mid-curl (`MetalCurl.remakeWide`) draws into its own format.
        if metalLayer.pixelFormat != renderer.format { adopt(renderer) }
        guard let drawable = metalLayer.nextDrawable(), let commands = renderer.queue.makeCommandBuffer() else { return }
        let ready = beneath != nil && beneathImage === model.beneath
        let u = model.uniforms(finger: finger, scale: metalLayer.contentsScale, beneathReady: ready)
        renderer.encode(u, top: top, beneath: ready ? beneath : nil, into: drawable.texture, commands: commands)
        commands.present(drawable)
        commands.commit()
        framesDrawn += 1
    }

    /// The page beneath goes up once, off main, when the turn has it; the paper shows until then, as in `CurlOverlay`.
    private func uploadBeneathIfNew(_ renderer: MetalCurlRenderer) {
        guard let image = model.beneath, image !== beneathImage, image !== uploading, let cg = image.cgImage else { return }
        uploading = image
        Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { MadeTexture(texture: renderer.texture(cg)) }.value.texture
            guard let self, self.uploading === image else { return }
            self.uploading = nil
            self.beneath = made
            self.beneathImage = image
            readerLog.notice("metal curl: the page beneath's texture holds \(String(format: "%.1f MB", Double(made.map(MetalCurlRenderer.bytes(of:)) ?? 0) / 1_000_000), privacy: .public)")
        }
    }
}

extension MetalCurlRenderer {
    /// One frame drawn off screen and read back, for the pixel check (`MetalCurlCheck`), in 8-bit sRGB as SwiftUI's
    /// drawing is read. Waits for the GPU. Nil when the renderer was made without the check's pipeline.
    nonisolated func image(_ uniforms: Uniforms, top: MTLTexture, beneath: MTLTexture?, width: Int, height: Int) -> CGImage? {
        guard format == Self.pixelFormat || checkPipeline != nil else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        guard width > 0, height > 0, let target = device.makeTexture(descriptor: descriptor),
              let commands = queue.makeCommandBuffer(), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        encode(uniforms, top: top, beneath: beneath, into: target, commands: commands)
        commands.commit()
        commands.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            target.getBytes(buffer.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// UI tests (`-GatefoldCheckMetalCurl`, gatefold#1048): a Metal curl against `CurlOverlay`'s drawing of the same curl,
/// SwiftUI's shader and all, at the turn's first frame and at a frame mid-curl. They match when no byte of the two is
/// more than 1 level apart (`TopFrameCheck.difference`).
///
/// Two controls keep a match from being a check that can't see: the Metal mid-curl frame must differ from its first
/// frame (it drew a curl), and from the same frame with the finger 2 points on (the comparison sees where the leaf is).
@MainActor
struct MetalCurlCheck {
    let first: TopFrameCheck.Difference
    let midCurl: TopFrameCheck.Difference
    let curled: TopFrameCheck.Difference
    let moved: TopFrameCheck.Difference

    var matched: Bool { first.over1 == 0 && midCurl.over1 == 0 }
    var sees: Bool { curled.over1 > 0 && moved.over1 > 0 }
    var line: String {
        "first frame \(first.line); mid-curl \(midCurl.line); controls: curled \(curled.line), finger moved 2 pt \(moved.line)"
    }

    /// `model` is the turn's curl as it is now: its leaf, and the page beneath once the turn has it.
    init?(_ model: CurlModel, renderer: MetalCurlRenderer, scale: CGFloat) {
        guard let topImage = model.top?.cgImage, let top = renderer.texture(topImage) else { return nil }
        let beneath = model.beneath?.cgImage.flatMap { renderer.texture($0) }
        let size = model.size
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        let mid = CGPoint(x: size.width * (model.mirrored ? 0.3 : 0.7), y: size.height * 0.85)
        func metal(_ finger: CGPoint) -> CGImage? {
            renderer.image(model.uniforms(finger: finger, scale: scale, beneathReady: beneath != nil), top: top, beneath: beneath,
                           width: width, height: height)
        }
        func swiftUI(_ finger: CGPoint) -> CGImage? {
            let m = model.copied()
            m.isActive = true
            m.finger = finger
            let renderer = ImageRenderer(content: CurlOverlay(model: m))
            renderer.scale = scale
            renderer.proposedSize = ProposedViewSize(size)
            renderer.isOpaque = true
            return renderer.cgImage
        }
        let metalFirst = metal(model.corner), metalMid = metal(mid)
        first = TopFrameCheck.difference(metalFirst, swiftUI(model.corner))
        midCurl = TopFrameCheck.difference(metalMid, swiftUI(mid))
        curled = TopFrameCheck.difference(metalFirst, metalMid)
        moved = TopFrameCheck.difference(metalMid, metal(CGPoint(x: mid.x + 2, y: mid.y)))
    }
}

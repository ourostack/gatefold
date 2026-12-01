import Metal
import MetalKit
import QuartzCore
import SwiftUI
import UIKit

/// The page curl's Metal pipeline, built once per process on a background thread, never on main.
///
/// The curl was a SwiftUI layer effect, whose Metal pipelines SwiftUI builds on the main thread inside the commit of
/// the first frame that draws it: the first turn of every launch held main for them (929 ms against 142 to 257 ms
/// for the turns after it on CI's Duo, probe run 46609675351). Drawing ahead of the turn only moved that hold onto
/// the open (#818). This pipeline is the app's own, so it is built where nothing waits: asked for when the first
/// `CurlModel` is made, on a utility queue.
final class CurlRenderer: @unchecked Sendable {
    static let shared = CurlRenderer()

    /// What the build makes: the device, a queue and the pipeline.
    struct Built {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
    }

    let pixelFormat: MTLPixelFormat = .bgra8Unorm
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var started = false
    private var finished = false
    private var made: Built?

    /// Starts the build, once; returns at once.
    func prepare() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        DispatchQueue.global(qos: .utility).async { [self] in
            let t0 = CACurrentMediaTime()
            let result = Self.build(pixelFormat: pixelFormat)
            lock.lock()
            made = result
            finished = true
            lock.unlock()
            done.signal()
            readerLog.notice("curl: pipeline \(result == nil ? "failed" : "built", privacy: .public) off main in \(Int((CACurrentMediaTime() - t0) * 1000), privacy: .public) ms")
        }
    }

    /// The build, waiting for it if a turn comes before it is done (only a turn in the launch's first moments can),
    /// at most `wait` seconds.
    func built(wait: TimeInterval = 3) -> Built? {
        prepare()
        lock.lock()
        if finished { defer { lock.unlock() }; return made }
        lock.unlock()
        let t0 = CACurrentMediaTime()
        if done.wait(timeout: .now() + wait) == .success { done.signal() }
        readerLog.notice("curl: a turn waited \(Int((CACurrentMediaTime() - t0) * 1000), privacy: .public) ms for the pipeline")
        lock.lock()
        defer { lock.unlock() }
        return made
    }

    private static func build(pixelFormat: MTLPixelFormat) -> Built? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "curlVertex"),
              let fragment = library.makeFunction(name: "curlFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "page curl"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        return Built(device: device, queue: queue, pipeline: pipeline)
    }
}

/// The textures of one curl's pictures (the leaf, its back and the page beneath), each kept while its picture is the
/// one drawn. Each overlay has its own, released with it, so no page's texture outlives its turn.
@MainActor
final class CurlTextures {
    private var kept: [(image: UIImage, texture: MTLTexture)] = []

    func texture(for image: UIImage, device: MTLDevice) -> MTLTexture? {
        if let found = kept.first(where: { $0.image === image }) { return found.texture }
        guard let cg = image.cgImage else { return nil }
        let loader = MTKTextureLoader(device: device)
        guard let texture = try? loader.newTexture(cgImage: cg, options: [
            .SRGB: false, .textureUsage: MTLTextureUsage.shaderRead.rawValue, .textureStorageMode: MTLStorageMode.private.rawValue,
        ]) else { return nil }
        kept.append((image, texture))
        // A turn draws at most three pictures; an older one is a page already turned.
        if kept.count > 3 { kept.removeFirst(kept.count - 3) }
        return texture
    }
}

/// What one frame of the curl draws (see PageCurl.metal's `CurlArgs`).
struct CurlFrame: Equatable {
    var size: CGSize
    var leaf: CGRect
    var corner: CGPoint
    var finger: CGPoint
    var radius: CGFloat
    var paper: Color
    var ink: Color
    var isDark: Bool
    var mirrored: Bool
    var backMode: Bool
    var top: UIImage
    var back: UIImage
    var beneath: UIImage?

    static func == (a: CurlFrame, b: CurlFrame) -> Bool {
        a.size == b.size && a.leaf == b.leaf && a.corner == b.corner && a.finger == b.finger && a.radius == b.radius
            && a.paper == b.paper && a.ink == b.ink && a.isDark == b.isDark && a.mirrored == b.mirrored
            && a.backMode == b.backMode && a.top === b.top && a.back === b.back && a.beneath === b.beneath
    }
}

/// Mirrors `CurlArgs` in PageCurl.metal, field for field, with Metal's alignment.
private struct CurlArgs {
    var size: SIMD2<Float>
    var scale: Float
    var pad0: Float = 0
    var leaf: SIMD4<Float>
    var corner: SIMD2<Float>
    var finger: SIMD2<Float>
    var radius: Float
    var pad1: Float = 0
    var paper: SIMD4<Float16>
    var ink: SIMD4<Float16>
    var backMode: Float
    var dark: Float
    var mirror: Float
    var hasBeneath: Float
}

/// A Metal layer that draws one `CurlFrame` each time it is given one.
final class CurlMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private let textures = CurlTextures()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        metal.pixelFormat = CurlRenderer.shared.pixelFormat
        metal.framebufferOnly = true
        metal.isOpaque = true
        metal.presentsWithTransaction = true
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @MainActor
    func draw(_ frame: CurlFrame) {
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let pixels = CGSize(width: (frame.size.width * scale).rounded(), height: (frame.size.height * scale).rounded())
        guard pixels.width >= 1, pixels.height >= 1 else { return }
        metal.contentsScale = scale
        if metal.drawableSize != pixels { metal.drawableSize = pixels }
        guard let built = CurlRenderer.shared.built() else { return }
        if metal.device == nil { metal.device = built.device }
        guard let drawable = metal.nextDrawable(), let buffer = built.queue.makeCommandBuffer(),
              CurlRenderer.shared.encode(frame, scale: scale, into: drawable.texture, buffer: buffer, built: built,
                                         textures: textures) else { return }
        buffer.commit()
        buffer.waitUntilScheduled()
        drawable.present()
    }
}

extension CurlRenderer {
    /// Encodes `frame` at `scale` into `target` (the drawable, or a test's texture). False if a picture couldn't be
    /// made a texture.
    @MainActor
    func encode(_ frame: CurlFrame, scale: CGFloat, into target: MTLTexture, buffer: MTLCommandBuffer, built: Built,
                textures: CurlTextures) -> Bool {
        guard let top = textures.texture(for: frame.top, device: built.device),
              let back = textures.texture(for: frame.back, device: built.device) else { return false }
        let beneath = frame.beneath.flatMap { textures.texture(for: $0, device: built.device) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var args = CurlArgs(
            size: SIMD2(Float(frame.size.width), Float(frame.size.height)), scale: Float(scale),
            leaf: SIMD4(Float(frame.leaf.minX), Float(frame.leaf.minY), Float(frame.leaf.maxX), Float(frame.leaf.maxY)),
            corner: SIMD2(Float(frame.corner.x), Float(frame.corner.y)),
            finger: SIMD2(Float(frame.finger.x), Float(frame.finger.y)), radius: Float(frame.radius),
            paper: Self.rgba(frame.paper), ink: Self.rgba(frame.ink), backMode: frame.backMode ? 1 : 0,
            dark: frame.isDark ? 1 : 0, mirror: frame.mirrored ? 1 : 0, hasBeneath: beneath == nil ? 0 : 1)
        encoder.setRenderPipelineState(built.pipeline)
        encoder.setFragmentBytes(&args, length: MemoryLayout<CurlArgs>.stride, index: 0)
        encoder.setFragmentTexture(top, index: 0)
        encoder.setFragmentTexture(back, index: 1)
        encoder.setFragmentTexture(beneath ?? top, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    /// A theme colour as premultiplied sRGB components, as SwiftUI handed it to the layer effect.
    static func rgba(_ color: Color) -> SIMD4<Float16> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4(Float16(r * a), Float16(g * a), Float16(b * a), Float16(a))
    }
}

/// The curl in SwiftUI: animated by SwiftUI (its finger is the animatable data, so a turn's `withAnimation` and its
/// completion work as they did for the layer effect), drawn by `CurlMetalView` each frame.
struct MetalCurl: View, Animatable {
    var frame: CurlFrame
    /// The finger, apart from `frame` so SwiftUI can animate it from any thread.
    var finger: CGPoint
    /// How the roll's radius follows the finger (`CurlModel.radius(at:)`).
    let radius: @MainActor (CGPoint) -> CGFloat

    init(frame: CurlFrame, radius: @escaping @MainActor (CGPoint) -> CGFloat) {
        self.frame = frame
        self.finger = frame.finger
        self.radius = radius
    }

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(finger.x, finger.y) }
        set { finger = CGPoint(x: newValue.first, y: newValue.second) }
    }

    var body: some View {
        var drawn = frame
        drawn.finger = finger
        drawn.radius = radius(finger)
        return CurlMetalLayer(frame: drawn)
    }
}

private struct CurlMetalLayer: UIViewRepresentable {
    let frame: CurlFrame

    func makeUIView(context: Context) -> CurlMetalView { CurlMetalView(frame: .zero) }

    func updateUIView(_ view: CurlMetalView, context: Context) {
        guard context.coordinator.drawn != frame || view.bounds.size != context.coordinator.bounds else { return }
        context.coordinator.drawn = frame
        context.coordinator.bounds = view.bounds.size
        view.draw(frame)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var drawn: CurlFrame?
        var bounds: CGSize = .zero
    }
}

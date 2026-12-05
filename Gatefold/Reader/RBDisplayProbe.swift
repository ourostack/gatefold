import Foundation
import Metal
import ObjectiveC
import QuartzCore
import UIKit
import os

/// Probe (reopen stretch; not for main). For 2 s from the window's turn under the reopen picture, times each
/// `-[RBLayer display]` on main and counts the Metal textures the simulator makes inside it
/// (`-[MTLSimDevice newTextureWithDescriptor:]`), then logs each display over 8 ms with the layer's size and the
/// views it belongs to: which SwiftUI drawing holds main as the window turns (run 47504902232: 219 ms of drawing,
/// most of it in `TextureCache::prepare_cgimage` making new textures).
enum RBDisplayProbe {
    nonisolated(unsafe) private static var until: CFTimeInterval = 0
    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var textures: [String] = []
    nonisolated(unsafe) private static var depth = 0
    /// Each RBLayer's bounds and display count at its last display, from the first layout on.
    nonisolated(unsafe) private static var seen: [ObjectIdentifier: (size: CGSize, displays: Int)] = [:]
    /// Each RBLayer's rect in its window at its last display, so a turn's display can say whether the layer moved.
    nonisolated(unsafe) private static var placed: [ObjectIdentifier: CGRect] = [:]
    /// Covers whose body SwiftUI evaluated inside the watch, and the stacks that marked an RBLayer for display.
    nonisolated(unsafe) private static var bodies = 0
    nonisolated(unsafe) private static var marks: [String: Int] = [:]

    /// From `CoverView.body`: counts the covers SwiftUI evaluates again inside the watch.
    static func coverBody() {
        guard Thread.isMainThread, CACurrentMediaTime() < until else { return }
        bodies += 1
        readerLog.notice("PROBE rb: cover body \(bodies, privacy: .public)")
    }

    private static func windowRect(_ layer: CALayer) -> CGRect {
        var top = layer
        while let s = top.superlayer { top = s }
        return layer.convert(layer.bounds, to: top)
    }

    /// From the first layout: install, so the turn's displays can say whether their layer is new or resized.
    @MainActor static func track() {
        install()
        readerLog.notice("PROBE rb: tracking")
    }

    @MainActor static func watch(for seconds: Double) {
        install()
        until = CACurrentMediaTime() + seconds
        bodies = 0
        marks = [:]
        readerLog.notice("PROBE rb: watching \(seconds, privacy: .public) s")
    }

    @MainActor private static func install() {
        guard !installed else { return }
        installed = true
        let display = NSSelectorFromString("display")
        if let cls = NSClassFromString("RBLayer"), let method = class_getInstanceMethod(cls, display) {
            typealias Display = @convention(c) (AnyObject, Selector) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Display.self)
            let timed: @convention(block) (AnyObject) -> Void = { layer in
                guard Thread.isMainThread else { original(layer, display); return }
                guard CACurrentMediaTime() < until else {
                    original(layer, display)
                    if let l = layer as? CALayer {
                        let id = ObjectIdentifier(l)
                        seen[id] = (l.bounds.size, (seen[id]?.displays ?? 0) + 1)
                        placed[id] = windowRect(l)
                    }
                    return
                }
                depth += 1
                if depth == 1 { textures = [] }
                let start = CACurrentMediaTime()
                original(layer, display)
                let ms = (CACurrentMediaTime() - start) * 1000
                depth -= 1
                guard depth == 0, let layer = layer as? CALayer else { return }
                let id = ObjectIdentifier(layer)
                let before = seen[id]
                seen[id] = (layer.bounds.size, (before?.displays ?? 0) + 1)
                let rect = windowRect(layer)
                let was = placed[id]
                placed[id] = rect
                let moved = was.map { w in w == rect ? "same place" : "moved from \(Int(w.minX)),\(Int(w.minY)) \(Int(w.width))x\(Int(w.height)) to \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))" } ?? "no place"
                let why = before.map { b in b.size == layer.bounds.size ? "same size, display \(b.displays + 1)" : "was \(Int(b.size.width))x\(Int(b.size.height)), display \(b.displays + 1)" } ?? "new layer"
                let hidden = MainActor.assumeIsolated { () -> String in
                    var l: CALayer? = layer
                    while let c = l { if c.isHidden || c.opacity == 0 { return "hidden" }; l = c.superlayer }
                    return "shown"
                }
                guard ms >= 8 || before != nil else { return }
                let chain: [String] = MainActor.assumeIsolated {
                    var chain: [String] = []
                    var owner: CALayer? = layer
                    var hops = 0
                    while let l = owner, !(l.delegate is UIView) { owner = l.superlayer; hops += 1 }
                    if hops > 0 { chain.append("\(hops) layers up") }
                    var view = owner?.delegate as? UIView
                    while let v = view, chain.count < 14 {
                        chain.append("\(type(of: v))\(v.accessibilityIdentifier.map { "#\($0)" } ?? "")")
                        view = v.superview
                    }
                    return chain
                }
                let made = textures.isEmpty ? "none" : textures.joined(separator: " ")
                readerLog.notice("PROBE rb: display \(Int(ms.rounded()), privacy: .public) ms (\(why, privacy: .public), \(moved, privacy: .public), \(hidden, privacy: .public), scale \(layer.contentsScale, privacy: .public)), layer \(Int(layer.bounds.width), privacy: .public)x\(Int(layer.bounds.height), privacy: .public), textures made \(textures.count, privacy: .public) [\(made, privacy: .public)], views \(chain.joined(separator: " < "), privacy: .public)")
            }
            method_setImplementation(method, imp_implementationWithBlock(timed))
        } else {
            readerLog.notice("PROBE rb: no RBLayer display")
        }
        // Who marks an RBLayer for display inside the watch: each distinct stack once, with its count so far.
        let mark = NSSelectorFromString("setNeedsDisplay")
        if let rb: AnyClass = NSClassFromString("RBLayer"), let base = class_getInstanceMethod(CALayer.self, mark) {
            typealias Mark = @convention(c) (AnyObject, Selector) -> Void
            let own = class_getInstanceMethod(rb, mark)
            let original = unsafeBitCast(method_getImplementation(own ?? base), to: Mark.self)
            let noted: @convention(block) (AnyObject) -> Void = { layer in
                if Thread.isMainThread, CACurrentMediaTime() < until {
                    let stack = Thread.callStackSymbols.dropFirst(1).prefix(28).map { line -> String in
                        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                        return parts.count > 3 ? "\(parts[1]) \(parts[3...].joined(separator: " "))" : line
                    }.joined(separator: " < ")
                    marks[stack, default: 0] += 1
                    if marks[stack] == 1 { readerLog.notice("PROBE rb: marked for display by \(stack, privacy: .public)") }
                }
                original(layer, mark)
            }
            let block = imp_implementationWithBlock(noted)
            if own != nil, method_getImplementation(own!) != method_getImplementation(base) {
                method_setImplementation(own!, block)
            } else {
                class_addMethod(rb, mark, block, method_getTypeEncoding(base))
            }
        }
        let make = NSSelectorFromString("newTextureWithDescriptor:")
        if let cls = NSClassFromString("MTLSimDevice"), let method = class_getInstanceMethod(cls, make) {
            typealias Make = @convention(c) (AnyObject, Selector, MTLTextureDescriptor) -> AnyObject?
            let original = unsafeBitCast(method_getImplementation(method), to: Make.self)
            let counted: @convention(block) (AnyObject, MTLTextureDescriptor) -> AnyObject? = { device, descriptor in
                let start = CACurrentMediaTime()
                let texture = original(device, make, descriptor)
                if Thread.isMainThread, depth > 0 {
                    let ms = (CACurrentMediaTime() - start) * 1000
                    textures.append("\(descriptor.width)x\(descriptor.height)/\(Int(ms.rounded()))ms")
                }
                return texture
            }
            method_setImplementation(method, imp_implementationWithBlock(counted))
        } else {
            readerLog.notice("PROBE rb: no MTLSimDevice newTexture")
        }
    }
}

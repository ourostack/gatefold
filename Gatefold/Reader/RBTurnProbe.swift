import ObjectiveC
import QuartzCore
import UIKit
import os

/// Probe (gatefold#1044; not for main), after the jumps lane's `RBDisplayProbe` (probe/shelf-hold): every
/// `-[RBLayer display]` on main during a turn, before its curl shows and while it does, with its time and its layer's
/// size and owner. A leaf flattened into a drawing group (`drawingGroup`) must display at most once a turn, before the
/// curl starts, and never again frame by frame.
enum RBTurnProbe {
    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var phase = 0  // 0 off, 1 before the curl shows, 2 while it does
    nonisolated(unsafe) private static var turn = 0
    nonisolated(unsafe) private static var displays: [(phase: Int, ms: Double, layer: String)] = []

    @MainActor static func begin() {
        install()
        turn += 1
        displays = []
        phase = 1
    }

    @MainActor static func curlShows() { if phase == 1 { phase = 2 } }

    /// At the landing: one line for the turn, and one for each layer that displayed.
    @MainActor static func end() {
        guard phase != 0 else { return }
        phase = 0
        let before = displays.filter { $0.phase == 1 }, during = displays.filter { $0.phase == 2 }
        let ms = displays.reduce(0) { $0 + $1.ms }
        readerLog.notice("PROBE rbturn \(turn, privacy: .public): \(displays.count, privacy: .public) displays (\(before.count, privacy: .public) before the curl, \(during.count, privacy: .public) during it), \(Int(ms.rounded()), privacy: .public) ms on main (its frames: the turn frames line beside it)")
        var by: [String: (before: Int, during: Int, ms: Double)] = [:]
        for d in displays {
            var e = by[d.layer] ?? (0, 0, 0)
            if d.phase == 1 { e.before += 1 } else { e.during += 1 }
            e.ms += d.ms
            by[d.layer] = e
        }
        for (layer, e) in by.sorted(by: { $0.value.ms > $1.value.ms }) {
            readerLog.notice("PROBE rbturn \(turn, privacy: .public) layer \(layer, privacy: .public): \(e.before, privacy: .public) before, \(e.during, privacy: .public) during, \(Int(e.ms.rounded()), privacy: .public) ms")
        }
    }

    @MainActor private static func install() {
        guard !installed else { return }
        installed = true
        let display = NSSelectorFromString("display")
        guard let cls = NSClassFromString("RBLayer"), let method = class_getInstanceMethod(cls, display) else {
            readerLog.notice("PROBE rbturn: no RBLayer display")
            return
        }
        typealias Display = @convention(c) (AnyObject, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Display.self)
        let timed: @convention(block) (AnyObject) -> Void = { layer in
            guard Thread.isMainThread, phase != 0, let l = layer as? CALayer else { original(layer, display); return }
            let start = CACurrentMediaTime()
            original(layer, display)
            let ms = (CACurrentMediaTime() - start) * 1000
            let owner: String = MainActor.assumeIsolated {
                var o: CALayer? = l
                var hops = 0
                while let c = o, !(c.delegate is UIView) { o = c.superlayer; hops += 1 }
                var names: [String] = []
                var v = o?.delegate as? UIView
                while let view = v, names.count < 3 { names.append("\(type(of: view))"); v = view.superview }
                return "\(Int(l.bounds.width))x\(Int(l.bounds.height))@\(l.contentsScale) \(hops) up \(names.joined(separator: "<"))"
            }
            displays.append((phase, ms, owner))
        }
        method_setImplementation(method, imp_implementationWithBlock(timed))
        readerLog.notice("PROBE rbturn: installed")
    }
}

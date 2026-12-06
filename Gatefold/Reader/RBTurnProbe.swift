import ObjectiveC
import QuartzCore
import UIKit
import os

/// UI tests (`-GatefoldRBTurnProbe`, gatefold#1044, #1048), after the jumps lane's `RBDisplayProbe` (probe/shelf-hold):
/// every `-[RBLayer display]` on main during a turn, before its curl shows and while it does, with its time and its
/// layer's size and owner. SwiftUI's curl displays about once a frame for the whole turn (#1048 step 0, run
/// 47566085465); the Metal curl (`MetalCurl`) must display none while it shows.
enum RBTurnProbe {
    /// Every turn so far: the turns, and the displays and main ms while each curl showed (dragged or lifted, and
    /// landing), for the UI tests (`reader.rbTurns`).
    nonisolated(unsafe) private(set) static var totals = (turns: 0, during: 0, ms: 0)

    nonisolated(unsafe) private static var installed = false
    nonisolated(unsafe) private static var phase = 0  // 0 off, 1 before the curl shows, 2 dragged or lifted, 3 landing
    /// CurlOverlay's body evaluations in each phase (index 1 to 3).
    nonisolated(unsafe) private static var bodies = [0, 0, 0, 0]
    nonisolated(unsafe) private static var turn = 0
    nonisolated(unsafe) private static var displays: [(phase: Int, ms: Double, layer: String)] = []

    @MainActor static func begin() {
        install()
        turn += 1
        displays = []
        bodies = [0, 0, 0, 0]
        phase = 1
    }

    @MainActor static func curlShows() { if phase == 1 { phase = 2 } }

    /// From the landing's animation (`finish`): what follows is the leaf landing, which SwiftUI animates.
    @MainActor static func landing() { if phase >= 1 { phase = 3 } }

    /// From `CurlOverlay.body`.
    @MainActor static func body() { if phase != 0 { bodies[phase] += 1 } }

    /// At the landing: one line for the turn, and one for each layer that displayed.
    /// `drawnBy`: what drew the turn's curl, `metal` or `swiftui`.
    @MainActor static func end(drawnBy: String) {
        guard phase != 0 else { return }
        phase = 0
        let count = { (p: Int) in displays.filter { $0.phase == p }.count }
        let ms = { (p: Int) in Int(displays.filter { $0.phase == p }.reduce(0) { $0 + $1.ms }.rounded()) }
        totals.turns += 1
        totals.during += count(2) + count(3)
        totals.ms += ms(2) + ms(3)
        readerLog.notice("PROBE rbturn2 \(turn, privacy: .public): displays before \(count(1), privacy: .public) dragged \(count(2), privacy: .public) landing \(count(3), privacy: .public); ms before \(ms(1), privacy: .public) dragged \(ms(2), privacy: .public) landing \(ms(3), privacy: .public); bodies before \(bodies[1], privacy: .public) dragged \(bodies[2], privacy: .public) landing \(bodies[3], privacy: .public); leaf edge probe \(CurlDrawn.probing ? "on" : "off", privacy: .public); drawn by \(drawnBy, privacy: .public)")
        var by: [String: (before: Int, during: Int, ms: Double)] = [:]
        for d in displays {
            var e = by[d.layer] ?? (0, 0, 0)
            if d.phase == 1 { e.before += 1 } else { e.during += 1 }  // during: dragged and landing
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

/// UI tests (gatefold#1048's A/B): the app's own physical footprint, as the system counts it against its memory limit.
enum AppFootprint {
    /// Whole megabytes, or nil if the kernel won't say.
    static func megabytes() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : nil
    }
}

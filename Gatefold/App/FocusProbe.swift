#if DEBUG
import Foundation
import ObjectiveC
import QuartzCore
import UIKit
import os

/// Probe: which focus request leads to a focus update that holds main. Every method of `UIFocusSystem` and `UIView`
/// whose name holds "FocusUpdate" or "FocusIfNeeded" and takes no argument or one object is wrapped: a request keeps
/// its return addresses, and an update of 15 ms or more logs its length and the last three requests' stacks.
@MainActor
enum FocusProbe {
    nonisolated private static let log = Logger(subsystem: "bot.ouro.gatefold", category: "reader")
    nonisolated(unsafe) private static var requests: [(name: String, at: Double, stack: [NSNumber])] = []
    nonisolated(unsafe) private static var reported = 0
    /// Focus requests so far (`ScrollIdle.piece` counts a piece's own).
    nonisolated(unsafe) private(set) static var requestCount = 0
    nonisolated(unsafe) private static var requestsLogged = 0
    /// Requests are logged one by one while a warm-up piece runs and 0.3 s after (`ScrollIdle.piece`).
    nonisolated(unsafe) static var logUntil = 0.0
    private static var installed = false

    static func installIfAsked() {
        guard !installed, ProcessInfo.processInfo.environment["GATEFOLD_FOCUS_PROBE"] == "1" else { return }
        installed = true
        var wrapped: [String] = []
        for cls in [UIFocusSystem.self, UIView.self] as [AnyClass] {
            var count: UInt32 = 0
            guard let methods = class_copyMethodList(cls, &count) else { continue }
            for i in 0..<Int(count) {
                let method = methods[i]
                let selector = method_getName(method)
                let name = NSStringFromSelector(selector)
                guard name.contains("FocusUpdate") || name.contains("FocusIfNeeded"),
                      let encoding = method_getTypeEncoding(method) else { continue }
                let shape = String(cString: encoding).filter { !$0.isNumber }
                let label = "\(NSStringFromClass(cls)) \(name)"
                if shape == "v@:" {
                    wrap0(method, selector, label)
                    wrapped.append(label)
                } else if shape == "v@:@" {
                    wrap1(method, selector, label)
                    wrapped.append(label)
                }
            }
            free(methods)
        }
        log.notice("FOCUSPROBE wrapped \(wrapped.joined(separator: ", "), privacy: .public)")
    }

    private static func wrap0(_ method: Method, _ selector: Selector, _ label: String) {
        typealias Original = @convention(c) (AnyObject, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject) -> Void = { object in
            let start = CACurrentMediaTime()
            original(object, selector)
            seen(label, start)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func wrap1(_ method: Method, _ selector: Selector, _ label: String) {
        typealias Original = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject, AnyObject?) -> Void = { object, argument in
            let start = CACurrentMediaTime()
            original(object, selector, argument)
            seen(label, start)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    nonisolated private static func seen(_ label: String, _ start: Double) {
        let ms = (CACurrentMediaTime() - start) * 1_000
        if label.contains("IfNeeded") {
            guard ms >= 15, reported < 30 else { return }
            reported += 1
            ScrollIdle.note(String(format: "focus %.3f %.0f", start, ms))
            log.notice("FOCUSPROBE \(label, privacy: .public) held \(Int(ms), privacy: .public) ms at \(String(format: "%.3f", start), privacy: .public); the last request at \(String(format: "%.3f", requests.last?.at ?? 0), privacy: .public)")
        } else {
            requestCount += 1
            let stack = Thread.callStackReturnAddresses
            requests.append((label, start, stack))
            if requests.count > 6 { requests.removeFirst(requests.count - 6) }
            // Each request its own line, its own frames only: os_log cuts a line at 1024 bytes.
            guard start <= logUntil, requestsLogged < 120 else { return }
            requestsLogged += 1
            log.notice("FOCUSPROBE request \(label, privacy: .public) at \(String(format: "%.3f", start), privacy: .public): \(names(stack), privacy: .public)")
        }
    }

    nonisolated private static func names(_ stack: [NSNumber]) -> String {
        let frames = stack.map { number -> String in
            let address = number.uintValue
            var info = Dl_info()
            guard address > 0, dladdr(UnsafeRawPointer(bitPattern: address - 1), &info) != 0, let name = info.dli_sname else {
                return "0x" + String(address, radix: 16)
            }
            return String(cString: name)
        }
        // From the first frame past the probe's own wrappers and their thunks.
        let own = frames.lastIndex { $0.contains("FocusProbe") || $0.hasSuffix("_TR") || $0.contains("Ieggg_") } ?? 1
        return frames.dropFirst(own + 1).prefix(13).map { String($0.prefix(64)) }.joined(separator: " < ")
    }
}
#endif

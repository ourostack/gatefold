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
            let before = requests.suffix(3).map { request in
                String(format: "%@ at %.3f: ", request.name, request.at) + names(request.stack)
            }
            log.notice("FOCUSPROBE \(label, privacy: .public) held \(Int(ms), privacy: .public) ms at \(String(format: "%.3f", start), privacy: .public); its stack: \(names(Thread.callStackReturnAddresses), privacy: .public); the requests before it: \(before.joined(separator: " || "), privacy: .public)")
        } else {
            requests.append((label, start, Thread.callStackReturnAddresses))
            if requests.count > 6 { requests.removeFirst(requests.count - 6) }
        }
    }

    nonisolated private static func names(_ stack: [NSNumber]) -> String {
        stack.dropFirst(2).prefix(24).map { number -> String in
            let address = number.uintValue
            var info = Dl_info()
            guard address > 0, dladdr(UnsafeRawPointer(bitPattern: address - 1), &info) != 0, let name = info.dli_sname else {
                return "0x" + String(address, radix: 16)
            }
            return String(String(cString: name).prefix(90))
        }.joined(separator: " < ")
    }
}
#endif

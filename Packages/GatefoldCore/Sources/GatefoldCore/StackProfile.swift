import Foundation

/// A sampling profile of the main thread: stacks taken every few milliseconds (the app's `MainThreadWatch`, between a
/// UI test's start and stop), innermost frame first, each frame named by its function. A sample whose innermost
/// frames wait in the run loop is idle; the rest are busy, and only those rank. Inclusive time counts a function once
/// a sample wherever it is in the stack; self time counts the innermost frame.
public struct StackProfile: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var name: String
        public var samples: Int
        public var ms: Double
    }

    public var samples: Int
    public var busy: Int
    public var every: Double
    public var inclusive: [Row]
    public var selfTime: [Row]

    /// Frames that mean main is waiting for work in its run loop, not doing any.
    static let idleMarks = ["__CFRunLoopServiceMachPort", "mach_msg2_trap"]

    public init(samples stacks: [[String]], every: Double) {
        var inclusive: [String: Int] = [:], innermost: [String: Int] = [:], busy = 0
        for stack in stacks {
            guard let top = stack.first else { continue }
            if stack.prefix(4).contains(where: { frame in Self.idleMarks.contains { frame.contains($0) } }) { continue }
            busy += 1
            innermost[top, default: 0] += 1
            for name in Set(stack) { inclusive[name, default: 0] += 1 }
        }
        func rows(_ counts: [String: Int]) -> [Row] {
            counts.map { Row(name: $0.key, samples: $0.value, ms: Double($0.value) * every * 1000) }
                .sorted { $0.samples != $1.samples ? $0.samples > $1.samples : $0.name < $1.name }
        }
        samples = stacks.count
        self.busy = busy
        self.every = every
        self.inclusive = rows(inclusive)
        selfTime = rows(innermost)
    }

    /// `samples N busy M every X ms`, then the top `top` rows of each list as `  <samples> <ms> ms <name>`.
    public func text(top: Int = 60) -> String {
        func lines(_ rows: [Row]) -> [String] {
            rows.prefix(top).map { "  \($0.samples) \(Int($0.ms.rounded())) ms \($0.name)" }
        }
        let header = String(format: "samples %d busy %d every %.1f ms", samples, busy, every * 1000)
        return ([header, "inclusive"] + lines(inclusive) + ["self"] + lines(selfTime)).joined(separator: "\n") + "\n"
    }
}

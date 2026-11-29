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
    /// Busy samples taken in XCTest's own look at the app (its accessibility snapshot, which a tap or a query takes):
    /// no work of his, so a hold or a log says how much of it is XCTest's.
    public var xcTest: Int
    /// The longest unbroken runs of busy samples, longest first (at most `holdCount`): what held main for a long
    /// frame, apart from the rest of the log.
    public var holds: [Hold]

    /// A run of busy samples from sample `start`, with the profile of those samples alone.
    public struct Hold: Equatable, Sendable {
        public var start: Int
        public var samples: Int
        public var profile: StackProfile
        /// Where it starts, from the log's first sample, and how long it held main, in ms.
        public var startMs: Double
        public var ms: Double
    }

    static let holdCount = 5

    /// A distinct stack through a chosen function, from it out to the root, and how many samples took it.
    public struct Path: Equatable, Sendable {
        public var frames: [String]
        public var samples: Int
    }

    /// The busy samples' stacks, innermost first, kept for `paths(through:)`.
    private var stacks: [[String]] = []

    /// The frame that means main is waiting for work in its run loop, not doing any. A wait anywhere else (a
    /// synchronous call to another process, such as a snapshot asking the render server) holds main and is busy.
    static let idleMark = "__CFRunLoopServiceMachPort"
    /// How deep the run loop's wait sits under the trap: the trap, mach_msg's own frames and `lr`'s repeat.
    static let idleDepth = 8

    public init(samples stacks: [[String]], every: Double, times: [Double]? = nil) {
        self.init(stacks, every: every, findsHolds: true)
    }

    private static func isIdle(_ stack: [String]) -> Bool {
        stack.isEmpty || stack.prefix(idleDepth).contains { $0.contains(idleMark) }
    }

    private init(_ stacks: [[String]], every: Double, findsHolds: Bool) {
        var inclusive: [String: Int] = [:], innermost: [String: Int] = [:], busy = 0
        for stack in stacks {
            guard let top = stack.first, !Self.isIdle(stack) else { continue }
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
        xcTest = 0
        self.stacks = findsHolds ? stacks.filter { !Self.isIdle($0) } : []
        var runs: [Range<Int>] = [], start: Int?
        for (i, stack) in stacks.enumerated() {
            if Self.isIdle(stack) {
                if let s = start { runs.append(s..<i) }
                start = nil
            } else if start == nil {
                start = i
            }
        }
        if let s = start { runs.append(s..<stacks.count) }
        holds = findsHolds
            ? runs.sorted { $0.count != $1.count ? $0.count > $1.count : $0.lowerBound < $1.lowerBound }
                .prefix(Self.holdCount)
                .map { Hold(start: $0.lowerBound, samples: $0.count,
                            profile: StackProfile(Array(stacks[$0]), every: every, findsHolds: false),
                            startMs: Double($0.lowerBound) * every * 1000, ms: Double($0.count) * every * 1000) }
            : []
    }

    /// The distinct stacks through the first function whose name contains `mark`, from it out to the root, most
    /// common first: who called it.
    public func paths(through mark: String) -> [Path] {
        var counts: [[String]: Int] = [:]
        for stack in stacks {
            guard let i = stack.firstIndex(where: { $0.contains(mark) }) else { continue }
            counts[Array(stack[i...]), default: 0] += 1
        }
        return counts.map { Path(frames: $0.key, samples: $0.value) }
            .sorted { $0.samples != $1.samples ? $0.samples > $1.samples : $0.frames.joined() < $1.frames.joined() }
    }

    /// `samples N busy M every X ms`, then the top `top` rows of each list as `  <samples> <ms> ms <name>`; with
    /// `ours` (a mark in the names of our own functions, such as their image), a list of those alone by inclusive
    /// time, so the app's work isn't lost under the system's frames.
    /// Then the `holds` longest holds, each as `hold <n>: <ms> ms from <ms> ms` (from the log's start) and its own
    /// rows, ours first, a third as many as the whole log's.
    /// Then, for each of `paths`, its 5 commonest paths as `  <samples> <ms> ms <frame> < <caller> < …`, 30 frames at most.
    public func text(top: Int = 60, ours: String? = nil, holds holdCount: Int = 0, paths marks: [String] = []) -> String {
        func lines(_ rows: [Row], _ top: Int) -> [String] {
            rows.prefix(top).map { "  \($0.samples) \(Int($0.ms.rounded())) ms \($0.name)" }
        }
        func mine(_ p: StackProfile, _ top: Int) -> [String] {
            ours.map { mark in ["ours"] + lines(p.inclusive.filter { $0.name.contains(mark) }, top) } ?? []
        }
        let header = String(format: "samples %d busy %d every %.1f ms", samples, busy, every * 1000)
        var out = [header] + mine(self, top) + ["inclusive"] + lines(inclusive, top) + ["self"] + lines(selfTime, top)
        let few = max(1, top / 3)
        for (n, hold) in holds.prefix(holdCount).enumerated() {
            let ms = { (count: Int) in Int((Double(count) * every * 1000).rounded()) }
            out.append("hold \(n + 1): \(ms(hold.samples)) ms from \(ms(hold.start)) ms")
            out += mine(hold.profile, few) + ["inclusive"] + lines(hold.profile.inclusive, few)
        }
        for mark in marks {
            out.append("paths through \(mark)")
            out += paths(through: mark).prefix(5).map {
                "  \($0.samples) \(Int((Double($0.samples) * every * 1000).rounded())) ms \($0.frames.prefix(30).joined(separator: " < "))"
            }
        }
        return out.joined(separator: "\n") + "\n"
    }
}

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
    /// The longest unbroken runs of busy samples, longest first by time (at most `holdCount`): what held main for a long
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
    /// Every sample's stack and time, kept for `parts(of:_:)`.
    private var allStacks: [[String]] = []
    private var times: [Double]?

    /// A named part of main's time: a sample is in it when one of its frames holds one of `marks`.
    public struct Phase: Equatable, Sendable {
        public var name: String
        public var marks: [String]
        /// Frames that match a mark but don't count for this phase, such as the app's entry point under every sample.
        public var except: [String]
        public init(_ name: String, _ marks: [String], except: [String] = []) {
            self.name = name; self.marks = marks; self.except = except
        }

        func labels(_ stack: [String]) -> Bool {
            stack.contains { frame in marks.contains { frame.contains($0) } && !except.contains { frame.contains($0) } }
        }
    }

    public struct Part: Equatable, Sendable {
        public var name: String
        public var ms: Double
        public init(name: String, ms: Double) { self.name = name; self.ms = ms }
    }

    /// Every hold of `longHoldMs` or more, in time order: the ones a person sees as a stall.
    private var longHolds: [Hold] = []
    static let longHoldMs = 50.0

    /// The parts of every hold of 50 ms or more together, as `parts(of:_:)`, and how many and how long they are.
    public func partsOfLongHolds(_ phases: [Phase]) -> (count: Int, ms: Double, parts: [Part]) {
        var sum: [String: Double] = [:]
        for hold in longHolds { for part in parts(of: hold, phases) { sum[part.name, default: 0] += part.ms } }
        return (longHolds.count, longHolds.reduce(0) { $0 + $1.ms }, Self.sorted(sum))
    }

    static let notRun = "not run"
    static let other = "other"

    /// Where `hold`'s time went, longest first: each sample named by the first of `phases` it is in ("other" if none)
    /// and given the time to the next sample, one interval at most; the rest of a longer gap is "not run", the process
    /// not run at all (a loaded machine). The parts add up to the hold's time.
    public func parts(of hold: Hold, _ phases: [Phase]) -> [Part] {
        Self.sorted(slices(of: hold, phases, bucket: nil).first?.parts ?? [:])
    }

    /// `hold` cut into `bucket`-second slices from its start, each with its parts, as `parts(of:_:)`.
    func slices(of hold: Hold, _ phases: [Phase], bucket: Double?) -> [(startMs: Double, parts: [String: Double])] {
        let range = hold.start..<(hold.start + hold.samples)
        guard !range.isEmpty, range.upperBound <= allStacks.count else { return [] }
        func time(_ i: Int) -> Double { times?[i] ?? Double(i) * every }
        func name(_ stack: [String]) -> String {
            phases.first { $0.labels(stack) }?.name ?? Self.other
        }
        var slices: [Int: [String: Double]] = [:]
        for i in range {
            let next = i + 1 < range.upperBound ? time(i + 1) - time(i) : every
            let slice = bucket.map { Int(((time(i) - time(range.lowerBound)) / $0).rounded(.down)) } ?? 0
            slices[slice, default: [:]][name(allStacks[i]), default: 0] += min(next, every) * 1000
            if next > every { slices[slice, default: [:]][Self.notRun, default: 0] += (next - every) * 1000 }
        }
        return slices.keys.sorted().map { (hold.startMs + Double($0) * (bucket ?? 0) * 1000, slices[$0]!) }
    }

    static func sorted(_ parts: [String: Double]) -> [Part] {
        parts.map { Part(name: $0.key, ms: ($0.value * 1000).rounded() / 1000) }
            .sorted { $0.ms != $1.ms ? $0.ms > $1.ms : $0.name < $1.name }
    }

    /// The frame that means main is waiting for work in its run loop, not doing any. A wait anywhere else (a
    /// synchronous call to another process, such as a snapshot asking the render server) holds main and is busy.
    static let idleMark = "__CFRunLoopServiceMachPort"
    /// How deep the run loop's wait sits under the trap: the trap, mach_msg's own frames and `lr`'s repeat.
    static let idleDepth = 8

    /// `times`, when given, is each sample's time in seconds (one a stack). A hold is then as long as the clock says
    /// from its first sample to its last plus one gap: when the whole process isn't run, the sampler isn't either, and
    /// that stall shows as a gap between two samples, not as samples.
    public init(samples stacks: [[String]], every: Double, times: [Double]? = nil) {
        self.init(stacks, every: every, times: times?.count == stacks.count ? times : nil, findsHolds: true)
    }

    /// Frames of XCTest's own look at the app.
    static let xcTestMarks = ["(XCTAutomationSupport)", "_accessibilityUserTestingSnapshot"]

    private static func isXCTest(_ stack: [String]) -> Bool {
        stack.contains { frame in xcTestMarks.contains { frame.contains($0) } }
    }

    private static func isIdle(_ stack: [String]) -> Bool {
        stack.isEmpty || stack.prefix(idleDepth).contains { $0.contains(idleMark) }
    }

    private init(_ stacks: [[String]], every: Double, times: [Double]? = nil, findsHolds: Bool) {
        var inclusive: [String: Int] = [:], innermost: [String: Int] = [:], busy = 0, xcTest = 0
        for stack in stacks {
            guard let top = stack.first, !Self.isIdle(stack) else { continue }
            busy += 1
            if Self.isXCTest(stack) { xcTest += 1 }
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
        self.xcTest = xcTest
        self.stacks = findsHolds ? stacks.filter { !Self.isIdle($0) } : []
        allStacks = findsHolds ? stacks : []
        self.times = findsHolds ? times : nil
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
        func hold(_ run: Range<Int>) -> Hold {
            let profile = StackProfile(Array(stacks[run]), every: every, findsHolds: false)
            guard let times, let first = times.first else {
                return Hold(start: run.lowerBound, samples: run.count, profile: profile,
                            startMs: Double(run.lowerBound) * every * 1000, ms: Double(run.count) * every * 1000)
            }
            return Hold(start: run.lowerBound, samples: run.count, profile: profile,
                        startMs: (times[run.lowerBound] - first) * 1000,
                        ms: (times[run.upperBound - 1] - times[run.lowerBound] + every) * 1000)
        }
        let all = findsHolds ? runs.map(hold) : []
        longHolds = all.filter { $0.ms >= Self.longHoldMs }
        holds = findsHolds
            ? all
                .sorted { $0.ms != $1.ms ? $0.ms > $1.ms : $0.start < $1.start }
                .prefix(Self.holdCount).map { $0 }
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

    /// The distinct runs of frames inside the innermost call of the first function whose name contains `mark`, from
    /// it in `depth` frames at most, most common first: what it ran. The innermost call, so a layout pass nested in
    /// another counts for the view whose own layout it was. Sixteen frames by default: SwiftUI's render takes nine of
    /// them before it reaches a view of ours (probe run 46311878517's census).
    public func beneath(_ mark: String, depth: Int = 16) -> [Path] {
        var counts: [[String]: Int] = [:]
        for stack in stacks {
            guard let i = stack.firstIndex(where: { $0.contains(mark) }) else { continue }
            counts[Array(stack[max(0, i - depth)...i].reversed()), default: 0] += 1
        }
        return counts.map { Path(frames: $0.key, samples: $0.value) }
            .sorted { $0.samples != $1.samples ? $0.samples > $1.samples : $0.frames.joined() < $1.frames.joined() }
    }

    /// A profile's text (`text`) read back: the ms of its listed paths through `mark` whose callers include `caller`.
    /// Only the 5 commonest paths are listed, so a rare path is missed and the figure can read short, never long.
    public static func ms(inText text: String, through mark: String, via caller: String) -> Int {
        var inside = false
        var ms = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !line.hasPrefix("  ") { inside = line == "paths through \(mark)"; continue }
            guard inside, let callers = line.range(of: " < "), line[callers.upperBound...].contains(caller) else { continue }
            let fields = line.split(separator: " ")
            if fields.count > 2, fields[2] == "ms", let n = Int(fields[1]) { ms += n }
        }
        return ms
    }

    /// `samples N busy M every X ms`, then the top `top` rows of each list as `  <samples> <ms> ms <name>`; with
    /// `ours` (a mark in the names of our own functions, such as their image), a list of those alone by inclusive
    /// time, so the app's work isn't lost under the system's frames.
    /// The second line says how many busy samples are XCTest's own snapshot of the app (`xctest`).
    /// Then the `holds` longest holds, each as `hold <n>: <ms> ms from <ms> ms, <k> samples XCTest's` (from the log's
    /// start) and its own
    /// rows, ours first, a third as many as the whole log's.
    /// Then, for each of `paths`, its 5 commonest paths as `  <samples> <ms> ms <frame> < <caller> < …`, 30 frames at most.
    /// Then, for each of `beneath`, its 8 commonest runs inside it as `  <samples> <ms> ms <frame> > <callee> > …`.
    /// With `phases`, each hold's `parts(of:_:)` as `  parts: <name> <ms>, … (<ms> ms)`, then the hold a line for each
    /// 100 ms as `  at <ms> ms: <name> <ms>, …`.
    public func text(top: Int = 60, ours: String? = nil, holds holdCount: Int = 0, paths marks: [String] = [],
                     beneath inner: [String] = [], phases: [Phase] = []) -> String {
        func list(_ parts: [Part]) -> String { parts.map { "\($0.name) \(Int($0.ms.rounded()))" }.joined(separator: ", ") }
        func lines(_ rows: [Row], _ top: Int) -> [String] {
            rows.prefix(top).map { "  \($0.samples) \(Int($0.ms.rounded())) ms \($0.name)" }
        }
        func mine(_ p: StackProfile, _ top: Int) -> [String] {
            ours.map { mark in ["ours"] + lines(p.inclusive.filter { $0.name.contains(mark) }, top) } ?? []
        }
        let header = String(format: "samples %d busy %d every %.1f ms", samples, busy, every * 1000)
        let tests = "xctest \(xcTest) of \(busy) busy samples are XCTest's snapshot"
        var out = [header, tests]
        if !phases.isEmpty {
            let long = partsOfLongHolds(phases)
            out.append("holds over \(Int(Self.longHoldMs)) ms: \(long.count), \(Int(long.ms.rounded())) ms: \(list(long.parts))")
        }
        out += mine(self, top) + ["inclusive"] + lines(inclusive, top) + ["self"] + lines(selfTime, top)
        let few = max(1, top / 3)
        for (n, hold) in holds.prefix(holdCount).enumerated() {
            out.append("hold \(n + 1): \(Int(hold.ms.rounded())) ms from \(Int(hold.startMs.rounded())) ms, \(hold.profile.xcTest) samples XCTest's")
            if !phases.isEmpty {
                out.append("  parts: \(list(parts(of: hold, phases))) (\(Int(hold.ms.rounded())) ms)")
                out += slices(of: hold, phases, bucket: 0.1).map { "  at \(Int($0.startMs.rounded())) ms: \(list(Self.sorted($0.parts)))" }
            }
            out += mine(hold.profile, few) + ["inclusive"] + lines(hold.profile.inclusive, few)
        }
        for mark in marks {
            out.append("paths through \(mark)")
            out += paths(through: mark).prefix(5).map {
                "  \($0.samples) \(Int((Double($0.samples) * every * 1000).rounded())) ms \($0.frames.prefix(30).joined(separator: " < "))"
            }
        }
        for mark in inner {
            out.append("beneath \(mark)")
            out += beneath(mark).prefix(8).map {
                "  \($0.samples) \(Int((Double($0.samples) * every * 1000).rounded())) ms \($0.frames.joined(separator: " > "))"
            }
        }
        return out.joined(separator: "\n") + "\n"
    }
}

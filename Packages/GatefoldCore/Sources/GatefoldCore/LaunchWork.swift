/// Gatefold's own main-thread work in the 5 s after the launch's first frame, when he may already be scrolling the
/// shelf. The bar: no piece of it spends over 100 ms of the main thread's CPU time (`barMs`). On CI the cover decodes, the web
/// warm-up and the curl primer's preferences read were the holds whose stacks were ours (gatefold probe run
/// 46546704347: 10 of the 64 samples taken in holds of 1 s or more; Metal's shader compiles and the system's own
/// work were the rest).
///
/// Times are seconds on one monotonic clock (the host's `CACurrentMediaTime`). Work before the first frame is the
/// launch's own time, measured as the time to the first frame, so only the part of a piece after it counts; and only
/// the part before the window's end.
public struct LaunchWork: Sendable {
    public struct Piece: Equatable, Sendable {
        public var name: String
        /// When it began, in ms after the first frame (0 for work running across it).
        public var atMs: Int
        /// How long it held the main thread inside the window.
        public var ms: Int
        /// The main thread's CPU time in it, when measured.
        public var cpuMs: Int?
        /// The machine's 1-minute load average and its CPUs as it ended, when measured.
        public var load: Double?
        public var cpus: Int?
        public init(name: String, atMs: Int, ms: Int, cpuMs: Int? = nil, load: Double? = nil, cpus: Int? = nil) {
            self.name = name
            self.atMs = atMs
            self.ms = ms
            self.cpuMs = cpuMs
            self.load = load
            self.cpus = cpus
        }

        /// The machine was short of CPUs as it ended: its 1-minute load at or above its CPUs.
        public var cpusShort: Bool {
            guard let load, let cpus, cpus > 0 else { return false }
            return load >= Double(cpus)
        }

        /// What counts against the bar: its CPU time when the machine was short of CPUs, else its wall time (main
        /// blocked with CPUs to spare is ours: a read, a lock, a call into another process).
        var barMs: Int { cpusShort ? (cpuMs ?? ms) : ms }
    }

    public static var windowMs: Int { 5_000 }
    public static var barMs: Int { 100 }

    private var firstFrame: Double?
    private var done: [(name: String, start: Double, end: Double, cpu: Double?, load: Double?, cpus: Int?, within: Bool)] = []

    public init() {}

    /// The first frame was shown at `seconds`; the first call only.
    public mutating func firstFrame(at seconds: Double) {
        if firstFrame == nil { firstFrame = seconds }
    }

    /// `name` ran on the main thread from `start` to `end`, spending `cpu` seconds of the main thread's CPU time;
    /// `within` another piece, it is listed before the first frame but counted in that one.
    public mutating func did(_ name: String, from start: Double, to end: Double, cpu: Double? = nil,
                             load: Double? = nil, cpus: Int? = nil, within: Bool = false) {
        done.append((name, start, end, cpu, load, cpus, within))
    }

    /// The bar on our own work before the first frame, all of it together (`ownMsBeforeFirstFrame`).
    public static var beforeBarMs: Int { 50 }

    /// Our own work before the first frame, in the order it began: each piece's part before it, `atMs` its start in ms
    /// before the first frame (negative), with its share of its CPU time.
    public var beforeFirstFrame: [Piece] {
        before.map(\.piece)
    }

    /// What our own work before the first frame comes to: each outermost piece by the shelf bar's rule (`Piece.barMs`),
    /// its CPU time where the machine was short of CPUs, as CI's runner is through a launch, else its wall time.
    public var ownMsBeforeFirstFrame: Int {
        before.filter { !$0.within }.reduce(0) { $0 + $1.piece.barMs }
    }

    public var isWithinBarBeforeFirstFrame: Bool { ownMsBeforeFirstFrame <= Self.beforeBarMs }

    /// `count|piece, piece, ...`: what counts against the bar, then each piece in the order it began, as
    /// `name:wall/cpu load L/N@-ms` (`text`'s form); `0|none` for none.
    public var beforeText: String {
        let pieces = beforeFirstFrame
        let list = pieces.isEmpty ? "none" : pieces.map { "\($0.name):\($0.ms)\(Self.measured($0))@\($0.atMs)" }.joined(separator: ", ")
        return "\(ownMsBeforeFirstFrame)|\(list)"
    }

    private var before: [(piece: Piece, within: Bool)] {
        guard let firstFrame else { return [] }
        return done.filter { $0.start < firstFrame }.sorted { $0.start < $1.start }.map { piece in
            let end = min(piece.end, firstFrame)
            let share = piece.end > piece.start ? (end - piece.start) / (piece.end - piece.start) : 1
            return (Piece(name: piece.name, atMs: Self.ms(piece.start - firstFrame), ms: Self.ms(end - piece.start),
                          cpuMs: piece.cpu.map { Self.ms($0 * share) }, load: piece.load, cpus: piece.cpus), piece.within)
        }
    }

    /// The window's pieces, in the order they ran.
    public var pieces: [Piece] {
        guard let firstFrame else { return [] }
        let windowEnd = firstFrame + Double(Self.windowMs) / 1_000
        return done.compactMap { piece in
            let start = max(piece.start, firstFrame), end = min(piece.end, windowEnd)
            guard end > start else { return nil }
            // Clipped, it keeps its share of its CPU time.
            let share = piece.end > piece.start ? (end - start) / (piece.end - piece.start) : 1
            return Piece(name: piece.name, atMs: Self.ms(start - firstFrame), ms: Self.ms(end - start),
                         cpuMs: piece.cpu.map { Self.ms($0 * share) }, load: piece.load, cpus: piece.cpus)
        }
    }

    public var longest: Piece? { pieces.max { $0.ms < $1.ms } }

    /// The longest hold is wall time: what he feels. The bar is on the CPU time only when the machine was short of
    /// CPUs: a CI runner at load 44 on 3 CPUs (main run 46580762257) stretched a 4 to 18 ms page load to 137 ms of wall
    /// time, main waiting for a CPU, not working. With CPUs to spare, the bar is on the wall time.
    public var isWithinBar: Bool { overBar.isEmpty }

    /// The pieces over the bar (`Piece.barMs`).
    public var overBar: [Piece] { pieces.filter { $0.barMs > Self.barMs } }

    /// The pieces over 100 ms of wall time but not of CPU time while the machine was short of CPUs: main waited for one.
    public var starved: [Piece] { pieces.filter { $0.ms > Self.barMs && $0.barMs <= Self.barMs } }

    /// Each starved piece with its evidence: `name W ms, C ms of CPU, load L on N CPUs`.
    public var starvedText: String {
        starved.map { "\($0.name) \($0.ms) ms, \($0.cpuMs ?? 0) ms of CPU, load \(Self.load($0.load)) on \($0.cpus ?? 0) CPUs" }
            .joined(separator: "; ")
    }

    private static func load(_ l: Double?) -> String { String(format: "%.1f", l ?? 0) }

    /// Whether the window is over at `seconds`: 5 s after the first frame.
    public func isClosed(at seconds: Double) -> Bool {
        guard let firstFrame else { return false }
        return seconds >= firstFrame + Double(Self.windowMs) / 1_000
    }

    /// Each piece as `name:ms@ms after the first frame` (`name:ms/cpu ms load L/N@...` with its CPU time and the
    /// machine's load and CPUs), longest first; "none" for none.
    public var text: String {
        let sorted = pieces.enumerated().sorted { ($0.element.ms, -$0.offset) > ($1.element.ms, -$1.offset) }.map(\.element)
        return sorted.isEmpty ? "none" : sorted.map { "\($0.name):\($0.ms)\(Self.measured($0))@\($0.atMs)" }.joined(separator: ", ")
    }

    private static func ms(_ seconds: Double) -> Int { Int((seconds * 1_000).rounded()) }

    private static func measured(_ p: Piece) -> String {
        guard let cpu = p.cpuMs else { return "" }
        return "/\(cpu)" + (p.cpus.map { " load \(load(p.load))/\($0)" } ?? "")
    }
}

/// When the shelf has gone quiet after the first frame, for work that can wait for it (the web warm-up): half a second
/// (`quietMs`) in which the main thread ran under 100 ms (`busyMs`), from half a second after the first frame. A shelf
/// never quiet gets its turn 2 s after the first frame (`latestMs`), before his first tap in most launches.
public struct ShelfQuiet: Sendable {
    public static var quietMs: Int { 500 }
    public static var busyMs: Int { 100 }
    public static var latestMs: Int { 2_000 }

    private let firstFrameMs: Int
    private var runs: [(start: Int, end: Int)] = []

    public init(firstFrameMs: Int) {
        self.firstFrameMs = firstFrameMs
    }

    /// The main thread ran from `start` to `end` (ms on the host's clock).
    public mutating func ran(from start: Int, to end: Int) {
        runs.append((start, end))
        // Only the last half second is asked about; older runs go.
        let keepFrom = end - Self.quietMs
        runs.removeAll { $0.end <= keepFrom }
    }

    public func isQuiet(at ms: Int) -> Bool {
        if ms >= firstFrameMs + Self.latestMs { return true }
        guard ms >= firstFrameMs + Self.quietMs else { return false }
        let from = ms - Self.quietMs
        let busy = runs.reduce(0) { $0 + max(0, min($1.end, ms) - max($1.start, from)) }
        return busy < Self.busyMs
    }
}

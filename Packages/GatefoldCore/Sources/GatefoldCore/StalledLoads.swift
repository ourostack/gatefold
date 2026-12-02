/// Chapter loads that stand still after their document was answered, and what the reader does about each (gatefold#858).
/// On main's iPad a turn went into a chapter whose document was answered 2 s in, and then its load stood still for the
/// rest of the run, 15 minutes, the page a spinner with no end (run 46657121020). Nothing loaded it again.
///
/// The host tells this each load's answer (`answered`), waits the time it gives back, and asks what is due then (`due`):
/// first the load is loaded again, once; then, if the reload stands still as long and a further `messageAfter`, the
/// page says it didn't load. Each wait is ended by the load's own events, never by looking again and again: the host
/// tells how each load ended (`ended`), and a reloaded one's report says how long it took after its reload, for the log
/// and for counts-only telemetry, so readers' devices can tune both waits (gatefold#861).
public struct StalledLoads<ID: Hashable & Sendable>: Sendable {
    /// How long a load may stand still after its document was answered before it is loaded again; and a reload's own
    /// wait. Why 3 s: in 124 of CI's App runs (984 reader logs), the 13 loads whose answer was logged finished 1001 to
    /// 1229 ms after it, so 3 s is about 2.4 times the slowest. Three answered loads never finished: runs 46643836298,
    /// 46657121020 (gatefold#858) and 46594240789.
    public static var reloadAfter: Duration { .seconds(3) }
    /// A reload that stands still past its own `reloadAfter` gets this much longer before the page says it didn't load:
    /// a spinner any longer than that is too long a wait to give him nothing.
    public static var messageAfter: Duration { .seconds(10) }
    /// A wait that runs out later than this ran out on a main thread that was held, with the load's own events held
    /// behind it: it waits again (`Step.wait`) rather than count the held time as standing still. Why 1 s: a 3 s wait
    /// that is a second late has already been held a third of its length.
    public static var lateMs: Int { 1_000 }

    /// What is due when a wait runs out.
    /// `wait`: the wait ran out late (`lateMs`), so it is waited again, `reloadAfter`, before the step it was waiting for.
    public enum Step: Equatable, Sendable { case wait, reload, message }
    public struct Due: Equatable, Sendable {
        public var step: Step
        /// The next wait, if another step may follow.
        public var next: Duration?
        public init(step: Step, next: Duration?) {
            self.step = step
            self.next = next
        }
    }

    /// How a load ended: it loaded, its navigation failed, or its spread was taken down still loading. `firstLoadWon`:
    /// its first load finished after all, before its reload committed, so the reload was stopped and the page that
    /// loaded stays (gatefold#880).
    public enum End: String, Sendable { case loaded, failed, gone, firstLoadWon = "first load won" }

    /// How a reloaded load ended.
    public struct Report: Equatable, Sendable {
        public var id: ID
        public var end: End
        /// From the reload until it loaded; nil when it didn't.
        public var msAfterReload: Int?
        /// The page had said it didn't load.
        public var messageShown: Bool
        public init(id: ID, end: End, msAfterReload: Int?, messageShown: Bool) {
            self.id = id
            self.end = end
            self.msAfterReload = msAfterReload
            self.messageShown = messageShown
        }
    }

    /// Where a load stands, and when its wait runs out.
    private enum Stage: Sendable {
        case answered(dueMs: Int)
        case reloaded(ms: Int, dueMs: Int)
        case told(reloadedMs: Int)
    }
    private var loads: [ID: Stage] = [:]

    public init() {}

    /// Load `id`'s document was answered at `ms`: the wait before it is loaded again, or nil when it is already waited on.
    public mutating func answered(_ id: ID, ms: Int) -> Duration? {
        guard loads[id] == nil else { return nil }
        loads[id] = .answered(dueMs: ms + Self.reloadAfter.ms)
        return Self.reloadAfter
    }

    /// The wait on load `id` ran out at `ms`, with the load still standing still: what is due. Nil for a load no
    /// longer waited on.
    public mutating func due(_ id: ID, ms: Int) -> Due? {
        let again = Due(step: .wait, next: Self.reloadAfter)
        switch loads[id] {
        case let .answered(dueMs):
            if ms - dueMs > Self.lateMs {
                loads[id] = .answered(dueMs: ms + Self.reloadAfter.ms)
                return again
            }
            let next = Self.reloadAfter + Self.messageAfter
            loads[id] = .reloaded(ms: ms, dueMs: ms + next.ms)
            return Due(step: .reload, next: next)
        case let .reloaded(reloadedMs, dueMs):
            if ms - dueMs > Self.lateMs {
                loads[id] = .reloaded(ms: reloadedMs, dueMs: ms + Self.reloadAfter.ms)
                return again
            }
            loads[id] = .told(reloadedMs: reloadedMs)
            return Due(step: .message, next: nil)
        case .told, nil:
            return nil
        }
    }

    /// Whether load `id`'s page says it didn't load: its reload stood still past both waits.
    public func saysItDidntLoad(_ id: ID) -> Bool {
        if case .told = loads[id] { return true }
        return false
    }

    /// Whether any load's page says it didn't load.
    public var anySaysItDidntLoad: Bool {
        loads.values.contains { if case .told = $0 { true } else { false } }
    }

    /// Load `id` ended at `ms`. A report for one that was loaded again; nil for any other.
    public mutating func ended(_ id: ID, _ end: End, ms: Int) -> Report? {
        switch loads.removeValue(forKey: id) {
        case let .reloaded(reloadedMs, _):
            return Report(id: id, end: end, msAfterReload: end == .loaded ? ms - reloadedMs : nil, messageShown: false)
        case let .told(reloadedMs):
            return Report(id: id, end: end, msAfterReload: end == .loaded ? ms - reloadedMs : nil, messageShown: true)
        case .answered, nil:
            return nil
        }
    }

    /// The book closed: each load reloaded and still under way is reported gone, and nothing is waited on.
    public mutating func end() -> [Report] {
        defer { loads = [:] }
        return loads.compactMap { id, stage in
            switch stage {
            case .answered: nil
            case .reloaded: Report(id: id, end: .gone, msAfterReload: nil, messageShown: false)
            case .told: Report(id: id, end: .gone, msAfterReload: nil, messageShown: true)
            }
        }
    }
}

private extension Duration {
    var ms: Int { Int(components.seconds) * 1_000 + Int(components.attoseconds / 1_000_000_000_000_000) }
}

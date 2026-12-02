/// Chapter loads that stand still after their document was answered, and what the reader does about each (gatefold#858).
/// On main's iPad a turn went into a chapter whose document was answered 2 s in, and then its load stood still for the
/// rest of the run, 15 minutes, the page a spinner with no end (run 46657121020). Nothing loaded it again.
///
/// The host tells this each load's answer (`answered`), waits the time it gives back, and asks what is due then (`due`):
/// first the load is replaced, once, by a fresh page for the same place, loaded in new web views behind it and swapped
/// in once it has loaded; then, if neither has loaded in as long and a further `messageAfter`, the page says it didn't
/// load. Not loaded again in its own web view: a reload issued before the first load's navigation committed was never
/// started by WebKit, and left the web view loading for good (gatefold#880). Each wait is ended by the load's own
/// events, never by looking again and again: the host tells how each load ended (`ended`), and a replaced one's report
/// says how long it took after its replacement began, for the log and for counts-only telemetry, so readers' devices can
/// tune both waits (gatefold#861).
public struct StalledLoads<ID: Hashable & Sendable>: Sendable {
    /// How long a load may stand still after its document was answered before it is replaced. Why 3 s: in 124 of CI's App runs (984 reader logs), the 13 loads whose answer was logged finished 1001 to
    /// 1229 ms after it, so 3 s is about 2.4 times the slowest. Three answered loads never finished: runs 46643836298,
    /// 46657121020 (gatefold#858) and 46594240789.
    public static var replaceAfter: Duration { .seconds(3) }
    /// A load being replaced gets `replaceAfter` and this much longer, for it or its fresh page to load, before the page
    /// says it didn't load: a spinner any longer than that is too long a wait to give him nothing.
    public static var messageAfter: Duration { .seconds(10) }
    /// A wait that runs out later than this ran out on a main thread that was held, with the load's own events held
    /// behind it: it waits again (`Step.wait`) rather than count the held time as standing still. Why 1 s: a 3 s wait
    /// that is a second late has already been held a third of its length.
    public static var lateMs: Int { 1_000 }

    /// What is due when a wait runs out.
    /// `wait`: the wait ran out late (`lateMs`), so it is waited again, `replaceAfter`, before the step it was waiting for.
    public enum Step: Equatable, Sendable { case wait, replace, message }
    public struct Due: Equatable, Sendable {
        public var step: Step
        /// The next wait, if another step may follow.
        public var next: Duration?
        public init(step: Step, next: Duration?) {
            self.step = step
            self.next = next
        }
    }

    /// How a load ended: its own load finished, its fresh page was swapped in (`replaced`), its navigation failed, or its
    /// spread was taken down still loading.
    public enum End: String, Sendable { case loaded, replaced, failed, gone }

    /// How a load being replaced ended.
    public struct Report: Equatable, Sendable {
        public var id: ID
        public var end: End
        /// From the replacement's start until the load, or its fresh page, loaded; nil when neither did.
        public var msAfterReplacement: Int?
        /// The page had said it didn't load.
        public var messageShown: Bool
        public init(id: ID, end: End, msAfterReplacement: Int?, messageShown: Bool) {
            self.id = id
            self.end = end
            self.msAfterReplacement = msAfterReplacement
            self.messageShown = messageShown
        }
    }

    /// Where a load stands, and when its wait runs out.
    private enum Stage: Sendable {
        case answered(dueMs: Int)
        case replacing(ms: Int, dueMs: Int)
        case told(replacedMs: Int)
    }
    private var loads: [ID: Stage] = [:]

    public init() {}

    /// Load `id`'s document was answered at `ms`: the wait before it is replaced, or nil when it is already waited on.
    public mutating func answered(_ id: ID, ms: Int) -> Duration? {
        guard loads[id] == nil else { return nil }
        loads[id] = .answered(dueMs: ms + Self.replaceAfter.ms)
        return Self.replaceAfter
    }

    /// `due(_:ms:)`, told how long main was held between two of these ms (`MainHolds.heldMs`).
    public mutating func due(_ id: ID, ms: Int, heldMs: (_ fromMs: Int, _ toMs: Int, _ also: [MainHolds.Span]) -> Int) -> Due? {
        due(id, ms: ms)
    }

    /// The wait on load `id` ran out at `ms`, with the load still standing still: what is due. Nil for a load no
    /// longer waited on.
    public mutating func due(_ id: ID, ms: Int) -> Due? {
        let again = Due(step: .wait, next: Self.replaceAfter)
        switch loads[id] {
        case let .answered(dueMs):
            if ms - dueMs > Self.lateMs {
                loads[id] = .answered(dueMs: ms + Self.replaceAfter.ms)
                return again
            }
            let next = Self.replaceAfter + Self.messageAfter
            loads[id] = .replacing(ms: ms, dueMs: ms + next.ms)
            return Due(step: .replace, next: next)
        case let .replacing(replacedMs, dueMs):
            if ms - dueMs > Self.lateMs {
                loads[id] = .replacing(ms: replacedMs, dueMs: ms + Self.replaceAfter.ms)
                return again
            }
            loads[id] = .told(replacedMs: replacedMs)
            return Due(step: .message, next: nil)
        case .told, nil:
            return nil
        }
    }

    /// Whether load `id`'s page says it didn't load: neither it nor its fresh page loaded in both waits.
    public func saysItDidntLoad(_ id: ID) -> Bool {
        if case .told = loads[id] { return true }
        return false
    }

    /// Whether any load's page says it didn't load.
    public var anySaysItDidntLoad: Bool {
        loads.values.contains { if case .told = $0 { true } else { false } }
    }

    /// Load `id` ended at `ms`. A report for one being replaced; nil for any other.
    public mutating func ended(_ id: ID, _ end: End, ms: Int) -> Report? {
        let loaded = end == .loaded || end == .replaced
        switch loads.removeValue(forKey: id) {
        case let .replacing(replacedMs, _):
            return Report(id: id, end: end, msAfterReplacement: loaded ? ms - replacedMs : nil, messageShown: false)
        case let .told(replacedMs):
            return Report(id: id, end: end, msAfterReplacement: loaded ? ms - replacedMs : nil, messageShown: true)
        case .answered, nil:
            return nil
        }
    }

    /// The book closed: each load being replaced and still under way is reported gone, and nothing is waited on.
    public mutating func end() -> [Report] {
        defer { loads = [:] }
        return loads.compactMap { id, stage in
            switch stage {
            case .answered: nil
            case .replacing: Report(id: id, end: .gone, msAfterReplacement: nil, messageShown: false)
            case .told: Report(id: id, end: .gone, msAfterReplacement: nil, messageShown: true)
            }
        }
    }
}

private extension Duration {
    var ms: Int { Int(components.seconds) * 1_000 + Int(components.attoseconds / 1_000_000_000_000_000) }
}

/// Chapter loads that stand still once their document request reached the server, answered or not, and what the reader
/// does about each (gatefold#858).
/// On main's iPad a turn went into a chapter whose document was answered 2 s in, and then its load stood still for the
/// rest of the run, 15 minutes, the page a spinner with no end (run 46657121020). Nothing loaded it again.
///
/// The host tells this each load's request at the server (`reached`, or `answered` for one not seen there), waits the time it gives back, and asks what is due then (`due`):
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
    /// A wait counts only the time main was answering: the load's own events wait behind a held main thread. Main held
    /// more than this inside a wait, by its frames (`MainHolds`) or by the wait running out that late, the wait is
    /// waited again (`Step.wait`) rather than count the held time as standing still. Why 1 s: a 3 s wait held a second
    /// has lost a third of its length.
    public static var heldMs: Int { MainHolds.overMs }

    /// What is due when a wait runs out.
    /// `wait`: main was held more than `heldMs` in the wait, so it is waited again, `replaceAfter`, before the step it
    /// was waiting for.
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

    /// Where a load stands, and when its wait began and runs out.
    private enum Stage: Sendable {
        case answered(fromMs: Int, dueMs: Int)
        case replacing(ms: Int, fromMs: Int, dueMs: Int)
        case told(replacedMs: Int)
    }
    private var loads: [ID: Stage] = [:]
    /// The steps each load's fresh page has taken (`freshPageMoved`).
    private var freshSteps: [ID: Set<FreshStep>] = [:]

    public init() {}

    /// Load `id`'s document request reached the server at `ms`: the wait before it is replaced, or nil when it is already
    /// waited on. The wait begins here, not at the answer: a request the server never answered left main's iPad on a
    /// blank page for 3 minutes, nothing replacing it nor saying so (run 46790996619). On CI the answer comes in the same
    /// millisecond as the request (probe run 46557736500), so a wait from here is as long as one from the answer.
    public mutating func reached(_ id: ID, ms: Int) -> Duration? { answered(id, ms: ms) }

    /// Load `id`'s document was answered at `ms`, its request not seen to reach the server: the wait before it is
    /// replaced, or nil when it is already waited on.
    public mutating func answered(_ id: ID, ms: Int) -> Duration? {
        guard loads[id] == nil else { return nil }
        loads[id] = .answered(fromMs: ms, dueMs: ms + Self.replaceAfter.ms)
        return Self.replaceAfter
    }

    /// A step of the fresh page replacing a load: its document request reached the server, was answered, or its
    /// navigation committed.
    public enum FreshStep: Hashable, Sendable { case requested, answered, committed }

    /// The longest the page can wait with nothing after a fresh page begins: `replaceAfter` and `messageAfter`, then
    /// `replaceAfter` more for each of the fresh page's three steps (`freshPageMoved`), each taken just before its time
    /// ran out: 22 s. The host waits on the fresh page to load no longer than this; the message, due sooner unless the
    /// page moves on, drops it first.
    public static var freshPageLimit: Duration { replaceAfter + messageAfter + replaceAfter * 3 }

    /// The fresh page replacing load `id` took `step` at `ms`: it is still moving on, so the page doesn't say it didn't
    /// load until it has stood still `replaceAfter` past this step, as a load gets past its own request. Main run
    /// 47094027092's fresh page reached the server 11.2 s in (gatefold#94) and the page said it didn't load 1.6 s after
    /// its answer; a fresh page there loaded 1.1 to 1.8 s after its answer. The new wait, from `ms`, when the step moves
    /// the message later; nil when it doesn't, when the page took the step before (a reload asks again), or for a load
    /// not being replaced. Only the page's own steps count, never a look or a timer: at most three, so the wait is
    /// bounded (`freshPageLimit`).
    public mutating func freshPageMoved(_ id: ID, _ step: FreshStep, ms: Int) -> Duration? {
        guard case let .replacing(replacedMs, fromMs, dueMs) = loads[id],
              freshSteps[id, default: []].insert(step).inserted else { return nil }
        let due = ms + Self.replaceAfter.ms
        guard due > dueMs else { return nil }
        loads[id] = .replacing(ms: replacedMs, fromMs: fromMs, dueMs: due)
        return .milliseconds(due - ms)
    }

    /// The wait on load `id` ran out at `ms`, with the load still standing still: what is due. Nil for a load no
    /// longer waited on. `heldMs`: how long main was held between two of these ms, each moment once with `also`
    /// (`MainHolds.heldMs`); the host asks main's frames (`HeldMain`).
    public mutating func due(_ id: ID, ms: Int, heldMs: (_ fromMs: Int, _ toMs: Int, _ also: [MainHolds.Span]) -> Int) -> Due? {
        let again = Due(step: .wait, next: Self.replaceAfter)
        /// Held in the wait: by main's frames, and from its due time on if it ran out more than `heldMs` late.
        func held(fromMs: Int, dueMs: Int) -> Bool {
            let late = ms - dueMs > Self.heldMs ? [MainHolds.Span(fromMs: dueMs, toMs: ms)] : []
            return heldMs(fromMs, ms, late) > Self.heldMs
        }
        switch loads[id] {
        case let .answered(fromMs, dueMs):
            if held(fromMs: fromMs, dueMs: dueMs) {
                loads[id] = .answered(fromMs: ms, dueMs: ms + Self.replaceAfter.ms)
                return again
            }
            let next = Self.replaceAfter + Self.messageAfter
            loads[id] = .replacing(ms: ms, fromMs: ms, dueMs: ms + next.ms)
            return Due(step: .replace, next: next)
        case let .replacing(replacedMs, fromMs, dueMs):
            if held(fromMs: fromMs, dueMs: dueMs) {
                loads[id] = .replacing(ms: replacedMs, fromMs: ms, dueMs: ms + Self.replaceAfter.ms)
                return again
            }
            loads[id] = .told(replacedMs: replacedMs)
            return Due(step: .message, next: nil)
        case .told, nil:
            return nil
        }
    }

    /// `due(_:ms:heldMs:)` with no frames followed: only a wait running out late tells main was held.
    public mutating func due(_ id: ID, ms: Int) -> Due? {
        due(id, ms: ms) { MainHolds().heldMs(fromMs: $0, toMs: $1, also: $2) }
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
        freshSteps[id] = nil
        switch loads.removeValue(forKey: id) {
        case let .replacing(replacedMs, _, _):
            return Report(id: id, end: end, msAfterReplacement: loaded ? ms - replacedMs : nil, messageShown: false)
        case let .told(replacedMs):
            return Report(id: id, end: end, msAfterReplacement: loaded ? ms - replacedMs : nil, messageShown: true)
        case .answered, nil:
            return nil
        }
    }

    /// The book closed: each load being replaced and still under way is reported gone, and nothing is waited on.
    public mutating func end() -> [Report] {
        defer { loads = [:]; freshSteps = [:] }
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

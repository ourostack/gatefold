/// When a chapter's load has stalled, and is loaded again (gatefold#94). A page whose load stops getting anywhere stays
/// blank for good: nothing in Readium or WebKit starts it again. The host looks at each spread still loading about once
/// a second (`look`), loads again the ones this names, and says which it did (`reloaded`).
///
/// A load is still while nothing about it changes: whether its web view is loading, its progress, its document, and how
/// many documents it has had. Still for `firstReloadMs`, it is loaded again; still for `laterReloadMs` after that, once
/// more; then never again, so a slow but healthy load is not thrown away over and over. Any change starts the still time
/// again. Each load that was loaded again is reported once, when it loads or is taken down (`Ended`), for counts-only
/// telemetry that tells a recovered chapter from one that came on its own.
///
/// Why 15 s and 30 s: on CI's loaded runners a healthy chapter arrived 1.2 to 3.0 s after its turn in 30 launches traced
/// (gatefold probe run 46531963473), and an arrival counts as slow from 5 s (`ChapterArrival.slowMs`). 15 s is five
/// times the slowest healthy arrival seen and three times the slow mark, room for a slow device or a loaded runner. A
/// first web view's page process took 50 to 80 s to start on CI (gatefold#94); a reload doesn't start a new process, so
/// it neither speeds nor stops that wait (inferred, unverified), and two reloads at most bound what it can cost.
///
/// Time not looked at is not still time: a look more than `gapMs` after the one before (the app was suspended, or its
/// main thread held) starts every load's still time again, so a load paused with the app is not reloaded on its return.
public struct StalledLoads<ID: Hashable & Sendable>: Sendable {
    /// What can be seen of a load from outside its web view.
    public struct State: Equatable, Sendable {
        public var loading: Bool
        public var progress: Double
        /// Its current document; nil before its first load has committed.
        public var document: ID?
        /// The documents it has had.
        public var documents: Int
        /// Its document's request reached the navigator's server.
        public var requested: Bool
        /// The server finished answering it.
        public var answered: Bool
        public init(loading: Bool, progress: Double, document: ID?, documents: Int, requested: Bool, answered: Bool) {
            self.loading = loading
            self.progress = progress
            self.document = document
            self.documents = documents
            self.requested = requested
            self.answered = answered
        }
    }

    /// A spread laid out now: its web view, whether it has loaded, and its load as it stands.
    public struct Look: Sendable {
        public var id: ID
        public var loaded: Bool
        public var state: State
        public init(id: ID, loaded: Bool, state: State) {
            self.id = id
            self.loaded = loaded
            self.state = state
        }
    }

    public enum Outcome: String, Sendable { case loaded, gone, shown }

    /// A watched load's document request reached the server, or its response finished, `ms` after it was first seen.
    public struct Event: Equatable, Sendable {
        public enum What: String, Sendable { case requestReached, responseFinished }
        public var id: ID
        public var what: What
        public var ms: Int
        public init(id: ID, what: What, ms: Int) {
            self.id = id
            self.what = what
            self.ms = ms
        }
    }

    /// A load that was loaded again, ended: how many times, whether it loaded or was taken down still loading, and the
    /// time from when it was first seen loading.
    public struct Ended: Equatable, Sendable {
        public var reloads: Int
        public var outcome: Outcome
        public var ms: Int
        public init(reloads: Int, outcome: Outcome, ms: Int) {
            self.reloads = reloads
            self.outcome = outcome
            self.ms = ms
        }
    }

    /// What a look found: the web views to load again now, and the reloaded loads that ended.
    public struct Step: Sendable {
        public var reload: [ID] = []
        public var ended: [Ended] = []
        public var events: [Event] = []
    }

    /// Still this long, a load is loaded again the first time.
    public static var firstReloadMs: Int { 15_000 }
    /// Still this long after a reload, it is loaded again once more.
    public static var laterReloadMs: Int { 30_000 }
    /// Never more reloads than this for one load.
    public static var maxReloads: Int { 2 }
    /// Looks further apart than this were not a watch: the still time starts again.
    public static var gapMs: Int { 5_000 }

    private struct Watched: Sendable {
        var seen: Int
        var stillSince: Int
        var state: State
        var reloads = 0
    }
    private var watched: [ID: Watched] = [:]
    private var lastLook: Int?

    public init() {}

    /// The times `id`'s load has been loaded again.
    public func reloads(of id: ID) -> Int { watched[id]?.reloads ?? 0 }

    /// Some spread is still loading: look again.
    public var isWatching: Bool { !watched.isEmpty }

    /// The spreads laid out at `ms`. The loads it names to load again count as reloaded only once the host says so.
    public mutating func look(_ looks: [Look], ms: Int) -> Step {
        var step = Step()
        if let lastLook, ms - lastLook > Self.gapMs {
            for id in watched.keys { watched[id]?.stillSince = ms }
        }
        lastLook = ms
        var here = Set<ID>()
        for look in looks {
            here.insert(look.id)
            guard var load = watched[look.id] else {
                if !look.loaded { watched[look.id] = Watched(seen: ms, stillSince: ms, state: look.state) }
                continue
            }
            if look.loaded {
                watched[look.id] = nil
                if load.reloads > 0 { step.ended.append(.init(reloads: load.reloads, outcome: .loaded, ms: ms - load.seen)) }
                continue
            }
            if look.state != load.state {
                load.state = look.state
                load.stillSince = ms
            } else if load.reloads < Self.maxReloads,
                      ms - load.stillSince >= (load.reloads == 0 ? Self.firstReloadMs : Self.laterReloadMs) {
                step.reload.append(look.id)
            }
            watched[look.id] = load
        }
        for (id, load) in watched where !here.contains(id) {
            watched[id] = nil
            if load.reloads > 0 { step.ended.append(.init(reloads: load.reloads, outcome: .gone, ms: ms - load.seen)) }
        }
        return step
    }

    /// Readium made a spread.
    public mutating func spreadMade() {}

    /// The app left the foreground at `ms`, or came back.
    public mutating func restartStillTime(ms: Int) {}

    /// The placement watch showed `id`'s page where it stands at `ms`.
    public mutating func shownAsItStands(_ id: ID, ms: Int) -> Ended? { nil }

    /// The host loaded `id` again at `ms`: one more reload, and its still time starts again.
    public mutating func reloaded(_ id: ID, ms: Int) {
        guard var load = watched[id] else { return }
        load.reloads += 1
        load.stillSince = ms
        watched[id] = load
    }

    /// The book closed at `ms`: every reloaded load still watched is reported taken down.
    public mutating func end(ms: Int) -> [Ended] {
        defer { watched = [:]; lastLook = nil }
        return watched.values.filter { $0.reloads > 0 }.map { .init(reloads: $0.reloads, outcome: .gone, ms: ms - $0.seen) }
    }
}

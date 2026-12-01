/// When a chapter's load has stalled, and is loaded again (gatefold#94). A page whose load stops getting anywhere stays
/// blank for good: nothing in Readium or WebKit starts it again. The host looks at each spread still loading about once
/// a second (`look`), loads again the ones this names, and says which it did (`reloaded`).
///
/// A load is still while nothing about it changes: whether its web view is loading, its progress, its document, how
/// many documents it has had, and whether its document's request has reached the navigator's server and been answered.
/// Until the request has reached the server no still time counts: the load is WebKit's (a page process still starting:
/// 50 to 80 s for a first web view on CI), which a reload doesn't help. Still for `firstReloadMs`, it is loaded again;
/// still for `laterReloadMs` after that, once more; then never again, so a slow but healthy load is not thrown away over
/// and over. Any change starts the still time again. Each load that was loaded again is reported once, when it loads,
/// is taken down or is shown where it stands (`Ended`), for counts-only telemetry that tells a recovered chapter from
/// one that came on its own; each watched load's request reaching the server and its response finishing are reported
/// too (`Event`), for the log.
///
/// Why 15 s and 30 s: on CI's loaded runners a healthy chapter arrived 1.2 to 3.0 s after its turn in 30 launches traced
/// (gatefold probe run 46531963473), and an arrival counts as slow from 5 s (`ChapterArrival.slowMs`). 15 s is five
/// times the slowest healthy arrival seen and three times the slow mark. Why two reloads at most: each one throws away
/// whatever the load had done, so a wrong call costs a healthy load twice at most; a load still stuck after two has a
/// cause a reload doesn't reach.
///
/// Time not watched is not still time. The host restarts every load's still time when the app leaves the foreground or
/// comes back (`restartStillTime`), and one look adds at most `lookMs`: a look a minute late (the app suspended, its
/// main thread held, which holds the server too) counts 2 s, yet a main thread so starved that every look is late
/// still sees a stall, later.
///
/// The host watches while a spread may still need it (`isWatching`): a spread made starts the watch (`spreadMade`), as
/// Readium lays out the next spread only after the one before has loaded, and a load that spent its reloads keeps none
/// going. A page the placement watch showed where it stands is the reader's to see and is never reloaded
/// (`shownAsItStands`).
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
    /// The most still time one look adds: a look later than this (the app suspended, its main thread held) may have
    /// been held with the load, which the navigator's server answers on the main thread.
    public static var lookMs: Int { 2_000 }
    /// A spread made is waited for this many looks, though the next may not have it yet.
    public static var madeLooks: Int { 2 }

    private struct Watched: Sendable {
        var seen: Int
        var stillMs = 0
        var state: State
        var reloads = 0
    }
    private var watched: [ID: Watched] = [:]
    /// Pages shown where they stand: the reader's to see, never looked at again.
    private var shown = Set<ID>()
    private var lastLook: Int?
    private var made = 0

    public init() {}

    /// The times `id`'s load has been loaded again.
    public func reloads(of id: ID) -> Int { watched[id]?.reloads ?? 0 }

    /// How long `id`'s load has stood still.
    public func stillMs(of id: ID) -> Int { watched[id]?.stillMs ?? 0 }

    /// Look again: a spread was made a moment ago, or a load still watched may yet be loaded again. One that spent its
    /// reloads keeps no watch going; a look that comes anyway still reports how it ends.
    public var isWatching: Bool { made > 0 || watched.values.contains { $0.reloads < Self.maxReloads } }

    /// The spreads laid out at `ms`. The loads it names to load again count as reloaded only once the host says so.
    public mutating func look(_ looks: [Look], ms: Int) -> Step {
        var step = Step()
        let added = lastLook.map { min(max(ms - $0, 0), Self.lookMs) } ?? 0
        lastLook = ms
        made = max(made - 1, 0)
        var here = Set<ID>()
        for look in looks where !shown.contains(look.id) {
            here.insert(look.id)
            guard var load = watched[look.id] else {
                if !look.loaded { watched[look.id] = Watched(seen: ms, state: look.state) }
                continue
            }
            if look.loaded {
                watched[look.id] = nil
                if load.reloads > 0 { step.ended.append(.init(reloads: load.reloads, outcome: .loaded, ms: ms - load.seen)) }
                continue
            }
            if look.state.requested, !load.state.requested {
                step.events.append(.init(id: look.id, what: .requestReached, ms: ms - load.seen))
            }
            if look.state.answered, !load.state.answered {
                step.events.append(.init(id: look.id, what: .responseFinished, ms: ms - load.seen))
            }
            if look.state != load.state || !look.state.requested {
                load.state = look.state
                load.stillMs = 0
            } else {
                load.stillMs += added
                if load.reloads < Self.maxReloads,
                   load.stillMs >= (load.reloads == 0 ? Self.firstReloadMs : Self.laterReloadMs) {
                    step.reload.append(look.id)
                }
            }
            watched[look.id] = load
        }
        for (id, load) in watched where !here.contains(id) {
            watched[id] = nil
            if load.reloads > 0 { step.ended.append(.init(reloads: load.reloads, outcome: .gone, ms: ms - load.seen)) }
        }
        return step
    }

    /// Readium made a spread: look for it, though everything laid out so far has loaded.
    public mutating func spreadMade() {
        made = Self.madeLooks
    }

    /// The app left the foreground at `ms`, or came back: its loads were throttled, not stalled.
    public mutating func restartStillTime(ms: Int) {
        for id in watched.keys { watched[id]?.stillMs = 0 }
        lastLook = ms
    }

    /// The placement watch showed `id`'s page where it stands at `ms`: never looked at again, and if it was reloaded,
    /// reported shown.
    public mutating func shownAsItStands(_ id: ID, ms: Int) -> Ended? {
        shown.insert(id)
        guard let load = watched.removeValue(forKey: id), load.reloads > 0 else { return nil }
        return .init(reloads: load.reloads, outcome: .shown, ms: ms - load.seen)
    }

    /// The host loaded `id` again at `ms`: one more reload, and its still time starts again.
    public mutating func reloaded(_ id: ID, ms: Int) {
        guard var load = watched[id] else { return }
        load.reloads += 1
        load.stillMs = 0
        watched[id] = load
    }

    /// The book closed at `ms`: every reloaded load still watched is reported taken down.
    public mutating func end(ms: Int) -> [Ended] {
        defer { watched = [:]; lastLook = nil; made = 0 }
        return watched.values.filter { $0.reloads > 0 }.map { .init(reloads: $0.reloads, outcome: .gone, ms: ms - $0.seen) }
    }
}

/// Where each chapter load the reader watches stands, for the log (gatefold#94). A chapter whose load never ends leaves
/// its page blank for minutes (188 s on CI), and nothing said where it was stuck: before its document's request reached
/// the navigator's server (WebKit's: a page process still starting, say), at the server with no answer (the server's,
/// or the publication's read beneath it), or after the answer (the page's own load). The host looks at the spreads
/// laid out (`look`) when the navigator tells a load moved, when a web view's load changes, and when the next still mark
/// comes due (`nextDueMs`), and logs what this tells:
///
/// - the request reaching the server, and the answer, each once, with the time since the load was first seen;
/// - a load that stands still, at 15 s, 60 s and 180 s still, with where its request stands and how far the server got
///   with it (`RequestServe`);
/// - how a load that stood still ended: loaded, taken down still loading, or shown where it stands.
///
/// Nothing is loaded again: in 7 natural slow loads on CI, the request reached the server 4.4 to 8.8 s after the load
/// began and was answered in the same millisecond (gatefold probe run 46557736500), so a reload guards a stall nobody
/// has shown. This shows where the next one stands.
///
/// A load is still while nothing about it changes: whether its web view is loading, its progress, its document, how
/// many documents it has had, and where its document's request stands. Any change starts the still time again. Why
/// 15 s: a healthy chapter arrived 1.2 to 3.0 s after its turn on CI's loaded runners in 30 launches traced (gatefold
/// probe run 46531963473), and an arrival counts as slow from 5 s (`ChapterArrival.slowMs`).
///
/// Time not watched is not still time. The host restarts every load's still time when the app leaves the foreground or
/// comes back (`restartStillTime`). A look counts the time since the last as still, unless it comes more than `lookMs`
/// after the next mark was due: then the app was suspended or its main thread held, and it counts `lookMs`. A main
/// thread so starved that every look is late still sees a stall, later.
///
/// A load is watched from the first look that sees it laid out and not loaded, until it loads or is taken down
/// (`isWatching`). A page the placement watch showed where it stands is the reader's to see and is not watched again
/// (`shownAsItStands`).
public struct ChapterLoads<ID: Hashable & Sendable>: Sendable {
    /// What can be seen of a load from outside its web view.
    public struct State: Equatable, Sendable {
        public var loading: Bool
        public var progress: Double
        /// Its current document; nil before its first load has committed.
        public var document: ID?
        /// The documents it has had.
        public var documents: Int
        /// Its document's request reached the navigator's server; nil when the navigator doesn't follow it.
        public var requested: Bool?
        /// The server finished answering it; nil as `requested` is.
        public var answered: Bool?
        /// How far the server got with it, and whether WebKit stopped it; nil until it reached the server, or when
        /// the navigator doesn't follow it. A step is the load moving.
        public var serve: RequestServe?
        public init(loading: Bool, progress: Double, document: ID?, documents: Int, requested: Bool?, answered: Bool?,
                    serve: RequestServe? = nil) {
            self.loading = loading
            self.progress = progress
            self.document = document
            self.documents = documents
            self.requested = requested
            self.answered = answered
            self.serve = serve
        }
    }

    /// A spread laid out now: its id, whether it has loaded, and its load as it stands.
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

    /// Something to log about load `id`, `ms` after it was first seen, with where its request stood then.
    public struct Event: Equatable, Sendable {
        public enum What: Equatable, Sendable {
            case requestReached, responseFinished
            /// Still `stillMs`, over `looks` looks since it last changed.
            case stoodStill(stillMs: Int, looks: Int)
            /// A load that stood still ended.
            case ended(Outcome)
        }
        public var id: ID
        public var what: What
        public var ms: Int
        public var requested: Bool?
        public var answered: Bool?
        /// How far the server got with its request (`State.serve`).
        public var serve: RequestServe?
        public init(id: ID, what: What, ms: Int, requested: Bool?, answered: Bool?, serve: RequestServe? = nil) {
            self.id = id
            self.what = what
            self.ms = ms
            self.requested = requested
            self.answered = answered
            self.serve = serve
        }
    }

    /// Still this long, a load says where it stands; once each.
    public static var stillMarksMs: [Int] { [15_000, 60_000, 180_000] }
    /// How late after a mark was due a look may come and count all its time: a look later than this (the app
    /// suspended, its main thread held) may have been held with the load, which the navigator's server answers on the
    /// main thread, so it counts this much.
    public static var lookMs: Int { 2_000 }

    private struct Watched: Sendable {
        var seen: Int
        /// Its web view had no document when it was first seen: this is its first.
        var firstDocument: Bool
        var stillMs = 0
        /// The looks that found it unchanged since it last changed.
        var stillLooks = 0
        var state: State
        /// The still marks it has told.
        var told = 0
    }
    private var watched: [ID: Watched] = [:]
    /// Pages shown where they stand: the reader's to see, never looked at again.
    private var shown = Set<ID>()
    private var lastLook: Int?

    public init() {}

    /// A load is still under way.
    public var isWatching: Bool { !watched.isEmpty }

    /// When the next still mark of any load watched comes due, if nothing about it changes first: the host's deadline
    /// to look again. Nil when no load has a mark left to tell.
    public var nextDueMs: Int? {
        guard let lastLook else { return nil }
        return watched.values.compactMap { load in
            load.told < Self.stillMarksMs.count ? lastLook + Self.stillMarksMs[load.told] - load.stillMs : nil
        }.min()
    }

    /// The spreads laid out at `ms`: what to log about them.
    public mutating func look(_ looks: [Look], ms: Int) -> [Event] {
        var events: [Event] = []
        let added = lastLook.map { last in
            let gap = max(ms - last, 0)
            guard let due = nextDueMs, ms - due > Self.lookMs else { return gap }
            return min(gap, Self.lookMs)
        } ?? 0
        lastLook = ms
        var here = Set<ID>()
        func event(_ id: ID, _ what: Event.What, _ load: Watched, _ state: State) -> Event {
            .init(id: id, what: what, ms: ms - load.seen, requested: state.requested, answered: state.answered,
                  serve: state.serve)
        }
        for look in looks where !shown.contains(look.id) {
            here.insert(look.id)
            guard var load = watched[look.id] else {
                if !look.loaded { watched[look.id] = Watched(seen: ms, firstDocument: look.state.documents == 0, state: look.state) }
                continue
            }
            if look.loaded {
                watched[look.id] = nil
                if load.told > 0 { events.append(event(look.id, .ended(.loaded), load, load.state)) }
                continue
            }
            if look.state.requested == true, load.state.requested != true {
                events.append(event(look.id, .requestReached, load, look.state))
            }
            if look.state.answered == true, load.state.answered != true {
                events.append(event(look.id, .responseFinished, load, look.state))
            }
            if look.state != load.state {
                load.state = look.state
                load.stillMs = 0
                load.stillLooks = 0
            } else {
                load.stillMs += added
                load.stillLooks += 1
                if load.told < Self.stillMarksMs.count, load.stillMs >= Self.stillMarksMs[load.told] {
                    load.told += 1
                    events.append(event(look.id, .stoodStill(stillMs: load.stillMs, looks: load.stillLooks), load, load.state))
                }
            }
            watched[look.id] = load
        }
        for (id, load) in watched where !here.contains(id) {
            watched[id] = nil
            if load.told > 0 { events.append(event(id, .ended(.gone), load, load.state)) }
        }
        return events
    }

    /// Whether `id`'s load is its web view's first document, as it was when first seen (gatefold#832); nil when it
    /// isn't watched.
    public func isFirstDocument(_ id: ID) -> Bool? { watched[id]?.firstDocument }

    /// The app left the foreground at `ms`, or came back: its loads were throttled, not stalled.
    public mutating func restartStillTime(ms: Int) {
        for id in watched.keys {
            watched[id]?.stillMs = 0
            watched[id]?.stillLooks = 0
        }
        lastLook = ms
    }

    /// The placement watch showed `id`'s page where it stands at `ms`: never looked at again, and if it stood still,
    /// told shown.
    public mutating func shownAsItStands(_ id: ID, ms: Int) -> Event? {
        shown.insert(id)
        guard let load = watched.removeValue(forKey: id), load.told > 0 else { return nil }
        return .init(id: id, what: .ended(.shown), ms: ms - load.seen, requested: load.state.requested, answered: load.state.answered,
                     serve: load.state.serve)
    }

    /// The book closed at `ms`: every load still under way that stood still is told taken down.
    public mutating func end(ms: Int) -> [Event] {
        defer { watched = [:]; lastLook = nil }
        return watched.filter { $0.value.told > 0 }.map { id, load in
            .init(id: id, what: .ended(.gone), ms: ms - load.seen, requested: load.state.requested, answered: load.state.answered,
                  serve: load.state.serve)
        }
    }
}

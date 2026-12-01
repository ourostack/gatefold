/// Where each chapter load the reader watches stands, for the log (gatefold#94). Red: not yet written.
public struct ChapterLoads<ID: Hashable & Sendable>: Sendable {
    public struct State: Equatable, Sendable {
        public var loading: Bool
        public var progress: Double
        public var document: ID?
        public var documents: Int
        public var requested: Bool?
        public var answered: Bool?
        public init(loading: Bool, progress: Double, document: ID?, documents: Int, requested: Bool?, answered: Bool?) {
            self.loading = loading
            self.progress = progress
            self.document = document
            self.documents = documents
            self.requested = requested
            self.answered = answered
        }
    }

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

    public struct Event: Equatable, Sendable {
        public enum What: Equatable, Sendable {
            case requestReached, responseFinished
            case stoodStill(stillMs: Int)
            case ended(Outcome)
        }
        public var id: ID
        public var what: What
        public var ms: Int
        public var requested: Bool?
        public var answered: Bool?
        public init(id: ID, what: What, ms: Int, requested: Bool?, answered: Bool?) {
            self.id = id
            self.what = what
            self.ms = ms
            self.requested = requested
            self.answered = answered
        }
    }

    public init() {}

    public var isWatching: Bool { false }

    public mutating func look(_ looks: [Look], ms: Int) -> [Event] { [] }

    public mutating func spreadMade() {}

    public mutating func restartStillTime(ms: Int) {}

    public mutating func shownAsItStands(_ id: ID, ms: Int) -> Event? { nil }

    public mutating func end(ms: Int) -> [Event] { [] }
}

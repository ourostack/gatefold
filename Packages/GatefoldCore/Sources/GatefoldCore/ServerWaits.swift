/// How long each chapter's document request took to reach the reader's server after its load was first seen, for
/// counts-only telemetry (gatefold#832): counted by bucket, apart for a web view's first document, which waits on a
/// page process to start, and a later one. On CI a web view's first waited 3.5 to 7.9 s, a later one 0.1 to 1.9 s,
/// and the server answered in milliseconds (gatefold probe run 46811706867). Only devices can say whether he waits
/// there, and so whether a page process kept ready would help. Nothing about the book or the chapter.
///
/// A request that reached the server and stood still unanswered is counted too, by how far the server got with it and
/// whether WebKit stopped it (`unanswered(_:)`, gatefold#94), so phones say where theirs stand. And a load whose
/// request still hadn't reached the server when it had stood still 15 s is counted by kind (`unreached(_:)`): the
/// stall before the server, which no wait above counts, since a wait is counted only as its request arrives.
///
/// The chapter kept beside the page after an open is counted again in buckets of its own (`openNeighbour(ms:)`,
/// gatefold#94): it has no running page process to reuse, and on CI's simulators it waited 4.4 to 7.1 s on a new one
/// (run 47864659471). A phone's wait decides whether a process started before the open is worth its memory.
///
/// The app adds each request as it reaches the server, from the book's open until it closes. Every `batch` loads `add`
/// hands back a summary to send and starts the next; on closing the book or leaving the app, `take` hands back the rest.
public struct ServerWaits: Sendable, Equatable {
    /// Loads in one summary.
    public static let batch = 50

    /// The web view's first document, or a later one.
    public enum Kind: String, CaseIterable, Sendable { case first, later }

    /// The wait's range: <250, 250-500, 500-1000, 1000-2000, 2000-4000, 4000-8000 or >=8000 ms.
    public enum Bucket: String, CaseIterable, Sendable {
        case under250 = "lt250", to500 = "250_500", to1000 = "500_1000", to2000 = "1000_2000", to4000 = "2000_4000"
        case to8000 = "4000_8000", over8000 = "ge8000"
    }

    /// One summary's counts.
    public struct Counts: Sendable, Equatable {
        public private(set) var counts: [Kind: [Bucket: Int]] = [:]
        public private(set) var loads = 0
        /// Requests that stood still unanswered at the server, by the server's last step (`unanswered(_:)`).
        private var unansweredByStage: [RequestServe.Stage: Int] = [:]
        /// Of those, the ones WebKit stopped.
        public private(set) var unansweredStopped = 0
        /// Requests that hadn't reached the server when their load stood still, by kind (`ServerWaits.unreached(_:)`).
        private var unreachedByKind: [Kind: Int] = [:]
        /// The open's first neighbour's wait, by bucket (`ServerWaits.openNeighbour(ms:)`).
        private var openNeighbourByBucket: [Bucket: Int] = [:]
        public init() {}
        public func count(_ kind: Kind, _ bucket: Bucket) -> Int { counts[kind]?[bucket] ?? 0 }
        /// The open's first neighbour's waits in `bucket` (`ServerWaits.openNeighbour(ms:)`).
        public func openNeighbour(_ bucket: Bucket) -> Int { openNeighbourByBucket[bucket] ?? 0 }
        public func unanswered(_ stage: RequestServe.Stage) -> Int { unansweredByStage[stage] ?? 0 }
        /// Requests that hadn't reached the server when their load stood still (`ServerWaits.unreached(_:)`).
        public func unreached(_ kind: Kind) -> Int { unreachedByKind[kind] ?? 0 }
        /// Nothing to send.
        public var isEmpty: Bool {
            loads == 0 && unansweredByStage.isEmpty && unreachedByKind.isEmpty && openNeighbourByBucket.isEmpty
        }
        mutating func add(_ kind: Kind, _ bucket: Bucket) {
            counts[kind, default: [:]][bucket, default: 0] += 1
            loads += 1
        }
        mutating func addUnreached(_ kind: Kind) { unreachedByKind[kind, default: 0] += 1 }
        mutating func addOpenNeighbour(_ bucket: Bucket) { openNeighbourByBucket[bucket, default: 0] += 1 }
        mutating func addUnanswered(_ serve: RequestServe) {
            unansweredByStage[serve.stage, default: 0] += 1
            if serve.stopped { unansweredStopped += 1 }
        }
    }

    public static func bucket(ms: Int) -> Bucket {
        switch ms {
        case ..<250: .under250
        case ..<500: .to500
        case ..<1000: .to1000
        case ..<2000: .to2000
        case ..<4000: .to4000
        case ..<8000: .to8000
        default: .over8000
        }
    }

    private var counts = Counts()

    public init() {}

    /// A request reached the server `ms` after its load was first seen. Returns the summary to send once it holds
    /// `batch` loads.
    @discardableResult
    public mutating func add(_ kind: Kind, ms: Int) -> Counts? {
        counts.add(kind, Self.bucket(ms: ms))
        guard counts.loads >= Self.batch else { return nil }
        return take()
    }

    /// A request that reached the server stood still unanswered, `serve` as far as the server got with it (gatefold#94):
    /// counted by its stage and whether WebKit stopped it, once for each load the app tells. Not another load: its wait
    /// was counted as it reached the server.
    public mutating func unanswered(_ serve: RequestServe) {
        counts.addUnanswered(serve)
    }

    /// A load whose document request hadn't reached the server when it stood still its first mark (gatefold#94):
    /// counted by kind, once for each load the app tells. Not another load: if its request reaches the server later,
    /// its wait is counted then.
    public mutating func unreached(_ kind: Kind) {
        counts.addUnreached(kind)
    }

    /// The request of the chapter kept beside the page after the open reached the server `ms` after its load was first
    /// seen (gatefold#94): counted in buckets of its own, once an open. Not another load: the app also adds it as the
    /// first document of its web view.
    public mutating func openNeighbour(ms: Int) {
        counts.addOpenNeighbour(Self.bucket(ms: ms))
    }

    /// What is counted and not yet sent, and a fresh start. Empty (`isEmpty`) when there is nothing to send.
    public mutating func take() -> Counts {
        defer { counts = Counts() }
        return counts
    }
}

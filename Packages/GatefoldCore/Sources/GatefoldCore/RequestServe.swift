/// How far the navigator's server got answering a chapter's document request, each step recorded as it happened, and
/// whether WebKit stopped the request (gatefold#94). A request that reached the server and was never answered stands
/// at one of these: still waiting on its resource (`started`), on its length or its bytes, or answered but never told
/// (`responseSent`). One WebKit stopped is never answered, whatever stage it reached; its stage is where it stood then.
/// Nothing about the book or the chapter.
public struct RequestServe: Equatable, Sendable {
    /// The serve's steps, in order; each is the last one finished. The raw values are telemetry's keys.
    public enum Stage: String, CaseIterable, Sendable {
        /// The request reached the server: it waits on its resource, from the server's cache or the book.
        case started
        /// The resource is in hand.
        case resourceReady = "resource_ready"
        /// Its length was read.
        case lengthRead = "length_read"
        /// Inside its read: the book's file was opened (its entry in the book's ZIP, or the file itself).
        case fileOpened = "file_opened"
        /// Inside its read: the file's bytes were read; a transform on them may still be under way.
        case bodyRead = "body_read"
        /// Its bytes were read.
        case readDone = "read_done"
        /// The response, the document or an error, was handed to WebKit.
        case responseSent = "response_sent"

        /// As the log says it.
        public var said: String { rawValue.replacingOccurrences(of: "_", with: " ") }
    }

    public var stage: Stage
    /// The resource came from the server's cache; nil until the server looked.
    public var cacheHit: Bool?
    /// WebKit stopped the request.
    public var stopped: Bool
    /// When the server reached each step, in milliseconds since the request reached it.
    public var msSinceStart: [Stage: Int]

    public init(stage: Stage, cacheHit: Bool?, stopped: Bool, msSinceStart: [Stage: Int] = [:]) {
        self.stage = stage
        self.cacheHit = cacheHit
        self.stopped = stopped
        self.msSinceStart = msSinceStart
    }

    /// As the reader's "stood still" line says it, with when each step was reached, in the steps' order.
    public var said: String {
        let cache = cacheHit.map { $0 ? "a cache hit" : "a cache miss" } ?? "not yet looked in its cache"
        let line = "the server stood at \(stage.said), \(cache), \(stopped ? "stopped by WebKit" : "not stopped")"
        let times = Stage.allCases.compactMap { step in msSinceStart[step].map { "\(step.said) at \($0) ms" } }
        return times.isEmpty ? line : "\(line) (\(times.joined(separator: ", ")))"
    }

    /// As the reader's "stood still" line says it, for a request the server may have no serve of.
    public static func said(_ serve: RequestServe?) -> String { serve?.said ?? "the server has no serve of it" }
}

/// How long a chapter took to arrive, for counts-only telemetry (gatefold#94, #783, #784).
public struct ChapterArrival: Sendable {
    public enum Via: String, Sendable { case turn, jump }
    public enum WebView: String, Sendable { case new, reused, unknown }

    public struct Look: Sendable {
        public var ms: Int
        public var view: ObjectIdentifier?
        public var document: ObjectIdentifier?
        public var documents: Int
        public var words: Bool
        public init(ms: Int, view: ObjectIdentifier?, document: ObjectIdentifier?, documents: Int, words: Bool) {
            self.ms = ms
            self.view = view
            self.document = document
            self.documents = documents
            self.words = words
        }
    }

    public struct Report: Equatable, Sendable {
        public var via: Via
        public var bucket: String
        public var webView: WebView
        public init(via: Via, bucket: String, webView: WebView) {
            self.via = via
            self.bucket = bucket
            self.webView = webView
        }
    }

    public static let limitMs = 120_000

    public init() {}

    public var isWatching: Bool { false }

    public static func bucket(ms: Int) -> String { "" }

    public mutating func ask(_ via: Via, look: Look) -> Report? { nil }
    public mutating func moved(_ look: Look) -> Report? { nil }
    public mutating func look(_ look: Look) -> Report? { nil }
    public mutating func end(ms: Int) -> Report? { nil }
}

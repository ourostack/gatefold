/// How long a chapter took to arrive, for counts-only telemetry (gatefold#94, #783, #784): on CI a turn or jump into
/// another chapter waited 50 to 80 s for its web view's page process, and nothing said whether readers wait a little of
/// that. Timed from his ask (a turn, a jump) to the new chapter's words showing, in the buckets `bucket(ms:)` names, with
/// whether the chapter came in a web view made new or one reused from a spread taken down (whose page process was
/// already running). Nothing about the book, the chapter or the place.
///
/// The host asks (`ask`), says when the navigator has moved (`moved`), then looks at the page until a report comes
/// (`look`), and ends the watch when he asks again or closes the book (`end`). Each look is the web view in view: who it
/// is, its current document, how many documents it has had, and whether the page shows words.
public struct ChapterArrival: Sendable {
    public enum Via: String, Sendable { case turn, jump }
    /// `kept`: the web view that held the chapter ready beside his before he asked (gatefold#1142).
    public enum WebView: String, Sendable { case new, reused, kept, unknown }
    /// Where he tapped for a jump.
    public enum From: String, Sendable { case contents, link, other }
    /// How a jump's chapter that never placed was brought after all: by its reload, or by the last resort (gatefold#821);
    /// or how a chapter whose load stood still after its document was answered was: replaced by a fresh page for the same
    /// place, loaded behind it (gatefold#858, #880).
    /// `lastResortReplaced`: by the last resort after another page took its reload's standby slot, so not a reload that
    /// was slow (`LastResort.ReloadMiss`).
    public enum Recovered: String, Sendable {
        case reload, lastResort = "last_resort", lastResortReplaced = "last_resort_replaced", loadStandby = "load_standby"
    }
    /// How the watch ended: its words showed, it was still waiting when reported as slow, or he left before they showed.
    public enum Outcome: String, Sendable { case arrived, waiting, left }

    /// The page in view at one moment, `ms` after his ask.
    public struct Look: Sendable {
        public var ms: Int
        /// The web view most of the page shows.
        public var view: ObjectIdentifier?
        /// Its document now (its back-forward list's current item); nil before its first load has committed.
        public var document: ObjectIdentifier?
        /// The documents it has had, the current one among them: 0 for a web view whose first load hasn't committed.
        public var documents: Int
        /// The page shows words (`PageShows.words`).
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
        /// Where he tapped for a jump; nil for a turn.
        public var from: From?
        /// How its chapter was brought after it never placed; nil when it placed by itself.
        public var recovered: Recovered?
        /// A chapter replaced by a fresh page (`Recovered.loadStandby`): how long from the fresh page's start until it
        /// loaded, in `bucket(ms:)`'s buckets; nil before it has, and for any other chapter.
        public var standbyToLoaded: String?
        public var outcome: Outcome
        public init(via: Via, bucket: String, webView: WebView, from: From? = nil, recovered: Recovered? = nil,
                    standbyToLoaded: String? = nil, outcome: Outcome = .arrived) {
            self.via = via
            self.bucket = bucket
            self.webView = webView
            self.from = from
            self.recovered = recovered
            self.standbyToLoaded = standbyToLoaded
            self.outcome = outcome
        }
    }

    /// From here on an arrival is slow, whatever more it takes.
    public static let slowMs = 5000
    /// A watch that has seen no words by now ends, as slow.
    public static let limitMs = 120_000

    private struct Asked {
        var via: Via
        var from: From?
        var view: ObjectIdentifier?
        var document: ObjectIdentifier?
        /// The web views beside the page whose chapters had loaded when he asked.
        var kept: Set<ObjectIdentifier> = []
        var moved = false
        /// The documents the new chapter's web view had at the last look.
        var documents = 1
        /// Its chapter never placed and is being recovered: it waits for the words its recovery shows.
        var recovering = false
        var recovered: Recovered?
        var standbyToLoaded: String?
    }
    private var asked: Asked?

    public init() {}

    /// A chapter is on its way: the navigator has moved into another one, and its words haven't shown yet.
    public var isWatching: Bool { asked?.moved == true }

    /// The wait's bucket: <250ms, <500ms, <1s, <2s, <5s or >=5s.
    public static func bucket(ms: Int) -> String {
        switch ms {
        case ..<250: "<250ms"
        case ..<500: "<500ms"
        case ..<1000: "<1s"
        case ..<2000: "<2s"
        case ..<slowMs: "<5s"
        default: ">=5s"
        }
    }

    /// Whether a web view was made for this chapter or reused. With its words shown, its own load is in: one document
    /// is a new web view's, more a reused one's. Before then, none means new and two or more reused; one is either a new
    /// web view whose load is in or a reused one still on the document before.
    static func webView(documents: Int, words: Bool) -> WebView {
        if documents >= 2 { return .reused }
        if words { return .new }
        return documents == 0 ? .new : .unknown
    }

    /// He asked for a page, `look` the page as he did. A watch still going ends, and is reported if it was slow.
    /// `kept`: the web views beside the page whose chapters had loaded when he asked.
    public mutating func ask(_ via: Via, from: From? = nil, look: Look, kept: Set<ObjectIdentifier> = []) -> Report? {
        let ended = end(ms: look.ms)
        asked = Asked(via: via, from: from, view: look.view, document: look.document, kept: kept)
        return ended
    }

    /// The navigator has moved. Into the same web view and document, it stayed in the chapter, and nothing is counted.
    public mutating func moved(_ look: Look) -> Report? {
        guard var now = asked, !now.moved else { return nil }
        guard look.view != now.view || look.document != now.document else {
            asked = nil
            return nil
        }
        now.moved = true
        now.documents = look.documents
        asked = now
        return self.look(look)
    }

    /// The page now: a report once the new chapter's words show, once 5 s have passed and its web view is known, or at
    /// the watch's limit.
    public mutating func look(_ look: Look) -> Report? {
        guard var now = asked, now.moved else { return nil }
        now.documents = look.documents
        asked = now
        // Its own document's words: never those of the document he asked from, still in view.
        if look.words, look.view != nil, look.document != nil, look.document != now.document {
            asked = nil
            let kind = look.view.map(now.kept.contains) == true ? .kept : Self.webView(documents: look.documents, words: true)
            return Report(via: now.via, bucket: Self.bucket(ms: look.ms), webView: kind,
                          from: now.from, recovered: now.recovered, standbyToLoaded: now.standbyToLoaded)
        }
        guard look.ms >= Self.slowMs, !now.recovering || look.ms >= Self.limitMs else { return nil }
        let kind = Self.webView(documents: look.documents, words: false)
        guard kind != .unknown || look.ms >= Self.limitMs else { return nil }
        asked = nil
        return Report(via: now.via, bucket: Self.bucket(ms: look.ms), webView: kind, from: now.from, recovered: now.recovered,
                      standbyToLoaded: now.standbyToLoaded, outcome: .waiting)
    }

    /// Asked, and the navigator not yet seen to move.
    public var awaitsMove: Bool { asked.map { !$0.moved } ?? false }

    /// Whether `look` shows another web view or document than the one he asked from, while the move is still awaited. A
    /// jump's move can run on well after its page has changed (a landing's settle, then his words put on top of the left
    /// page): the host looks while it runs, and says `moved` once this is true, so the jump is timed to its words.
    public func leftAsked(_ look: Look) -> Bool {
        guard let now = asked, !now.moved else { return false }
        return look.view != now.view || look.document != now.document
    }

    /// The chapter on its way never placed, and is being recovered: it is no longer reported as slow at 5 s, but when
    /// the words its recovery shows are seen (or at the watch's limit), so the report can say how it was recovered.
    /// The verdict is itself the move, `look` the page as it was judged: a jump whose move (Readium's go) never returns
    /// is watched from here, where it was never watched at all before.
    public mutating func recovering(_ look: Look) {
        guard var now = asked else { return }
        if !now.moved {
            now.moved = true
            now.documents = look.documents
        }
        now.recovering = true
        asked = now
    }

    /// The chapter on its way was brought by `how`. Kept only while a chapter is on its way.
    public mutating func recovered(_ how: Recovered) {
        guard asked?.moved == true else { return }
        asked?.recovered = how
    }

    /// The chapter on its way, replaced (`Recovered.loadStandby`), its fresh page loaded `ms` after it began.
    public mutating func standbyLoaded(ms: Int) {
        guard asked?.moved == true, asked?.recovered == .loadStandby else { return }
        asked?.standbyToLoaded = Self.bucket(ms: ms)
    }

    /// The move was taken back (a curl's leaf laid back down): there is no arrival to count.
    public mutating func drop() { asked = nil }

    /// He left before its words showed, `ms` after this ask: he asked again, closed the book or left the app. Past 5 s,
    /// or while its chapter was recovering, it is reported as left, its web view as the last look knew it; a quick one
    /// before 5 s is not known.
    public mutating func end(ms: Int) -> Report? {
        guard let now = asked else { return nil }
        asked = nil
        guard now.moved, ms >= Self.slowMs || now.recovering else { return nil }
        return Report(via: now.via, bucket: Self.bucket(ms: ms), webView: Self.webView(documents: now.documents, words: false),
                      from: now.from, recovered: now.recovered, standbyToLoaded: now.standbyToLoaded, outcome: .left)
    }
}

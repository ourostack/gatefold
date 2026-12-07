#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

// MARK: - Headings and titles

/// Softens shouting headings ("CHAPTER XIX." reads as "Chapter XIX") and keeps numerals.
public enum Headings {
    public static func tidy(_ s: String) -> String {
        var t = normalize(s)
        while let last = t.last, ".:;,".contains(last) { t.removeLast() }
        t = t.trimmingCharacters(in: .whitespaces)
        let isShouting = t == t.uppercased() && t != t.lowercased()
        let words = t.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        return words.enumerated().map { i, word in
            if isNumeral(word) { return word }
            if isShouting || (i == 0 && word.count > 1 && word == word.uppercased() && word != word.lowercased()) {
                return soften(word)
            }
            return word
        }.joined(separator: " ")
    }

    static func normalize(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func isNumeral(_ word: String) -> Bool {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".:,;"))
        return !core.isEmpty && (core.allSatisfy { "IVXLCDM".contains($0) } || core.allSatisfy(\.isNumber))
    }

    /// "HARKER’S" → "Harker’s", "MOBY-DICK" → "Moby-Dick".
    static func soften(_ word: String) -> String {
        word.split(separator: "-", omittingEmptySubsequences: false).map { part in
            guard let first = part.first else { return String(part) }
            return String(first).uppercased() + part.dropFirst().lowercased()
        }.joined(separator: "-")
    }
}

extension BookTitle {
    /// The title a reader would say: no subtitle, no shouting, no trailing full stop.
    /// "Frankenstein; or, The modern Prometheus" → "Frankenstein".
    public static func display(_ title: String) -> String {
        var t = short(title)
        while let last = t.last, ".;:,".contains(last) { t.removeLast() }
        if t == t.uppercased() || t == t.lowercased() {
            t = t.split(separator: " ").map { Headings.soften(String($0)) }.joined(separator: " ")
        }
        return t
    }
}

// MARK: - Contents

/// Turns a publisher's table of contents into one a reader wants: it starts at the first chapter,
/// leaves out title pages, "Contents" and the licence, and names chapters plainly.
public enum ContentsCleaner {
    public struct Kept: Equatable, Sendable {
        /// Index into the entries given.
        public var index: Int
        public var title: String
    }

    public static func clean(_ entries: [ContentsIndex.Entry], bookTitle: String) -> [Kept] {
        let titleLetters = letters(bookTitle)
        var candidates: [Kept] = []
        for (i, entry) in entries.enumerated() {
            let raw = Headings.normalize(entry.title)
            if raw.isEmpty || raw.range(of: #"^\{[^}]*\}$"#, options: .regularExpression) != nil { continue }
            if BookEnd.isBackMatter(raw) { continue }
            let bare = raw.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
            if ["contents", "table of contents", "content"].contains(bare) { continue }
            let title = Headings.tidy(chapterHeading(raw))
            // The book's own title, or a piece of it ("Frankenstein;", "D R A C U L A").
            let l = letters(title)
            if l.count >= 4, titleLetters.contains(l) || l.contains(titleLetters) { continue }
            candidates.append(Kept(index: i, title: title))
        }
        if let first = candidates.firstIndex(where: { isChapterLike($0.title) }) {
            candidates.removeFirst(first)
        }
        return candidates
    }

    /// "I hope Mr. Bingley will like it. CHAPTER II." → "CHAPTER II."; "CHAPTERXXVII." → "CHAPTER XXVII.".
    static func chapterHeading(_ s: String) -> String {
        var t = s
        if let r = t.range(of: #"(?i)\bchapter(?=\s*[IVXLCDM\d])"#, options: .regularExpression), r.lowerBound != t.startIndex {
            t = String(t[r.lowerBound...])
        }
        if let r = t.range(of: #"(?i)^chapter(?=[IVXLCDM\d])"#, options: .regularExpression) {
            t.replaceSubrange(r, with: String(t[r]) + " ")
        }
        return t
    }

    static func isChapterLike(_ title: String) -> Bool {
        let patterns = [
            #"(?i)^(chapter|letter|book|part|volume|prologue|preface|introduction|foreword|epilogue|stave|canto)\b"#,
            #"^[IVXLCDM]+\.?(\s|$)"#,
            #"^\d+\.?(\s|$)"#,
        ]
        return patterns.contains { title.range(of: $0, options: .regularExpression) != nil }
    }

    static func letters(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.letters.contains($0) }.map(Character.init))
    }
}

/// Where the story ends, so turning past its last page closes the book with care instead of
/// wandering into the licence.
public enum BookEnd {
    /// The contents entry where back matter (a Project Gutenberg licence) begins, if any.
    public static func backMatter(in entries: [ContentsIndex.Entry]) -> ContentsIndex.Entry? {
        entries.first { isBackMatter($0.title) }
    }

    static func isBackMatter(_ title: String) -> Bool {
        title.range(of: #"(?i)licen[cs]e|gutenberg"#, options: .regularExpression) != nil
    }

    /// Without a marker, the last half percent of the book counts as its end.
    public static func isNearEnd(_ totalProgression: Double) -> Bool { totalProgression >= 0.995 }
}

/// Where the story begins, so a place on a title page or a list of illustrations isn't mistaken for
/// a place someone is reading.
public enum FrontMatter {
    /// Before chapter one (with a sliver of grace for a chapter heading's page), or within the first
    /// half percent of a book whose contents don't say where the story starts.
    public static func isUnread(_ totalProgression: Double, storyStart: Double) -> Bool {
        if storyStart > 0 { return totalProgression < storyStart + 0.001 }
        return totalProgression < 0.005
    }
}

// MARK: - Words for moments

/// "just now", "5 min ago", "2 h ago", "yesterday", "4 days ago".
public enum RelativeAge {
    public static func text(from date: Date, to now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "just now"
        case ..<3600: return "\(Int(s / 60)) min ago"
        case ..<(24 * 3600): return "\(Int(s / 3600)) h ago"
        case ..<(48 * 3600): return "yesterday"
        default: return "\(Int(s / 86400)) days ago"
        }
    }
}

/// The paper slip that tells the reader the sync happened.
public struct SyncSlip: Equatable, Sendable {
    public var title: String
    public var detail: String?
    /// A few words of the other device's place.
    public var passage: String?

    /// The book opened on the other device's page.
    public static func landed(device: String, updated: Date, now: Date) -> SyncSlip {
        SyncSlip(title: "From your \(deviceWord(device)) · \(RelativeAge.text(from: updated, to: now))", detail: nil, passage: nil)
    }

    /// The book opened on this app's own last place, kept in the Cloud (after a reinstall, say).
    public static func resumed(updated: Date, now: Date) -> SyncSlip {
        SyncSlip(title: "Right where you left off · \(RelativeAge.text(from: updated, to: now))", detail: nil, passage: nil)
    }

    /// The other device is further on: how far, how long ago, and the words it stopped at.
    public static func ahead(device: String, pagesAhead: Int?, approximate: Bool = false, percentAhead: Int?, updated: Date?, now: Date, passage: String?) -> SyncSlip {
        var how: String
        if let pages = pagesAhead, pages > 0 {
            how = pages == 1 ? "1 page ahead" : "\(pages) pages ahead"
            if approximate, pages > 1 { how = "About " + how }
        } else if let percent = percentAhead, percent > 0 {
            how = "\(percent)% further on"
        } else {
            how = "A little further on"
        }
        if let updated { how += " · \(RelativeAge.text(from: updated, to: now))" }
        return SyncSlip(
            title: "Your \(deviceWord(device)) read on without you",
            detail: how.prefix(1).uppercased() + how.dropFirst(),
            passage: passage.flatMap(excerpt)
        )
    }

    /// His own place, found only after the page was already in view: offered, never jumped to.
    public static func ownPlace(pagesAway: Int?, passage: String?) -> SyncSlip {
        let how: String
        if let pages = pagesAway, pages != 0 {
            let n = abs(pages)
            how = (n == 1 ? "1 page " : "\(n) pages ") + (pages > 0 ? "on" : "back")
        } else {
            how = "Jump back to it"
        }
        return SyncSlip(title: "Where you stopped reading", detail: how, passage: passage.flatMap(excerpt))
    }

    /// The tab his own place's slip folds into.
    public static let ownPlaceTab = "Your place"

    /// The slip folded away into a tab at the page's edge: who, and how far.
    public static func tab(device: String, pagesAhead: Int?) -> String {
        let word = deviceWord(device).prefix(1).uppercased() + deviceWord(device).dropFirst()
        if let pages = pagesAhead, pages > 0 { return "\(word) +\(pages)" }
        return word
    }

    static func deviceWord(_ device: String) -> String {
        JumpSuggestion.deviceKind(device)
    }

    /// The first words, cut at a word boundary, ending in an ellipsis.
    static func excerpt(_ text: String) -> String? {
        let words = Headings.normalize(text).split(separator: " ")
        guard !words.isEmpty else { return nil }
        var out = ""
        for word in words {
            let next = out.isEmpty ? String(word) : out + " " + word
            if next.count > 48 { break }
            out = next
        }
        if out.isEmpty { out = String(words[0].prefix(48)) }
        while let last = out.last, ",;:—-".contains(last) { out.removeLast() }
        return out.count < Headings.normalize(text).count ? out + "…" : out
    }
}

/// The line under "Library" when the shelf first arrives.
public enum ArrivalGreeting {
    public static func text(bookCount: Int, waitingTitle: String?, waitingPercent: Int?) -> String? {
        guard bookCount > 0 else { return nil }
        if let title = waitingTitle, let percent = waitingPercent, percent > 0 {
            return "Welcome back. \(BookTitle.display(title))’s been holding your place at \(percent)%."
        }
        let books = bookCount == 1 ? "1 book" : "\(bookCount) books"
        return "Welcome back. \(books) came over from your e-reader, ready when you are."
    }
}

/// The quiet line under "Library" about the Cloud.
public enum SyncHealth: Equatable, Sendable {
    case checking
    case upToDate(Date)
    case offline(lastSynced: Date?)

    public func text(now: Date) -> String {
        switch self {
        case .checking:
            return "Checking your e-reader…"
        case let .upToDate(date):
            return "In step with your e-reader · \(RelativeAge.text(from: date, to: now))"
        case let .offline(last):
            guard let last else { return "Offline for now. Read on; your place will catch up later." }
            return "Offline for now · last synced \(RelativeAge.text(from: last, to: now)). Read on; your place will catch up."
        }
    }
}

/// "Finished · 11 days, 9 sessions".
public enum FinishLine {
    public static func text(started: Date?, finished: Date, sessions: Int, calendar: Calendar = .current) -> String {
        guard let started else { return fallback }
        if sessions <= 1 { return "Devoured in one sitting" }
        let days = dayCount(from: started, to: finished, calendar: calendar)
        let span = days <= 1 ? "in a day" : "\(days) days"
        return "Finished · \(span), \(sessions) sessions"
    }

    /// When nothing is known about the read: still about the read, never generic praise.
    public static let fallback = "Closed on the very last page"

    /// Calendar days touched, counting both ends: started and finished the same day is 1.
    static func dayCount(from start: Date, to end: Date, calendar: Calendar) -> Int {
        (calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0) + 1
    }
}

/// The end leaf's line about the read itself, the two-device story when there is one:
/// "Started on your e-reader, finished here on your phone" over "Read over 12 days".
public enum ReadStory {
    /// - Parameters:
    ///   - otherDevice: the other device's word ("e-reader") when the book was already being read there
    ///     before it was first opened here; nil when it began here. A word saved by an older build ("InkPad") is reworded the same way, never shown.
    ///   - otherSince: the earliest sign of reading there.
    ///   - started: the first open here.
    ///   - here: this device's word ("phone", "iPad").
    public static func text(otherDevice: String?, otherSince: Date?, started: Date?, finished: Date, sessions: Int,
                            here: String, calendar: Calendar = .current) -> String {
        if let device = otherDevice.map(JumpSuggestion.deviceKind), let since = otherSince, since <= (started ?? finished) {
            // The same span, in the same words, as the Finished shelf's line.
            let days = FinishLine.dayCount(from: since, to: finished, calendar: calendar)
            // The span gets its own line, so a narrow screen never splits "read over 6 days".
            let span = days <= 1 ? "Read in a single day" : "Read over \(days) days"
            return "Started on your \(device), finished here on your \(here)\n\(span)"
        }
        return FinishLine.text(started: started, finished: finished, sessions: sessions, calendar: calendar)
    }

    /// The Finished shelf's line, the same story as the end leaf: counted from the other device's start when
    /// the read began there ("Read over 6 days, e-reader to phone"), else "Read over 12 days, in 9 sittings".
    /// Sittings are counted only here, so a read begun elsewhere doesn't claim them. Nil when too little is known.
    public static func shelfLine(otherDevice: String?, otherSince: Date?, started: Date?, finished: Date, sessions: Int,
                                 here: String, calendar: Calendar = .current) -> String? {
        if let device = otherDevice.map(JumpSuggestion.deviceKind), let since = otherSince, since <= (started ?? finished), since <= finished {
            let days = FinishLine.dayCount(from: since, to: finished, calendar: calendar)
            return days <= 1 ? "Read in a single day, \(device) to \(here)" : "Read over \(days) days, \(device) to \(here)"
        }
        guard let started, finished >= started else { return nil }
        let days = max(1, FinishLine.dayCount(from: started, to: finished, calendar: calendar))
        let span = days == 1 ? "Read in a single day" : "Read over \(days) days"
        return sessions > 1 ? "\(span), in \(sessions) sittings" : span
    }
}

/// Cover sizes for the shelf, scaled to the screen so an iPad shelf is as full as a phone's.
public struct ShelfMetrics: Equatable, Sendable {
    /// Reading Now's covers.
    public var large: CGFloat
    /// The grid's (and Finished shelf's) smallest cover.
    public var grid: CGFloat
    public var gutter: CGFloat
    public var spacing: CGFloat

    public static func forWidth(_ width: CGFloat) -> ShelfMetrics {
        switch width {
        case ..<500: ShelfMetrics(large: 150, grid: 100, gutter: 20, spacing: 14)
        case ..<900: ShelfMetrics(large: 200, grid: 124, gutter: 32, spacing: 22)
        default: ShelfMetrics(large: 220, grid: 140, gutter: 44, spacing: 26)
        }
    }
}

// MARK: - Layout helpers

/// Keeps the reader's controls clear of what the system reports as occluded (the folded Duo's
/// cover-screen camera and status column), with 8 pt to spare.
public struct ChromeClearance: Equatable, Sendable {
    /// Extra inset for the top bar's leading and trailing edges.
    public var leading: CGFloat = 0
    public var trailing: CGFloat = 0
    /// How far down the top bar must start: a region across the middle of the top can't be cleared
    /// sideways, so the bar steps below it.
    public var top: CGFloat = 0
    /// The trailing corner is taken: Bookmark sits beside Close instead.
    public var bookmarkLeading: Bool { trailing > 0 }
    var containerWidth: CGFloat = 0

    public static let spare: CGFloat = 8
    /// Regions starting below this are not in the top bar's way.
    static let topBand: CGFloat = 120

    public init() {}

    public static func resolve(container: CGSize, occlusions: [CGRect]) -> ChromeClearance {
        var c = ChromeClearance()
        c.containerWidth = container.width
        for region in occlusions where region.minY < topBand && region.width > 0 && region.height > 0 {
            // Across the middle (a fresh iPad Pro 13-inch upright reports a band the window's whole width):
            // no side clears it. Taken as a corner it cost 1040 pt of a 1032-pt window (build 19).
            if region.minX < container.width / 2, region.maxX > container.width / 2 {
                c.top = max(c.top, region.maxY + spare)
            } else if region.midX > container.width / 2 {
                c.trailing = max(c.trailing, container.width - region.minX + spare)
            } else {
                c.leading = max(c.leading, region.maxX + spare)
            }
        }
        return c
    }

    /// How far a header row `width` wide must move down so nothing in it sits under an occlusion that
    /// reaches into its band (`band` points from the top). Books moves the whole header down rather than
    /// squeezing buttons away from the trailing edge. Regions outside the row (the folded Duo's status
    /// column sits in the trailing safe area, beside the content) don't move it.
    /// A strip down the side (long and narrow, reaching well below the band: an iPad Pro on its side
    /// reports one the window's whole height) is beside the header, not above it; dropping below it put the header off
    /// screen (build 19).
    public static func headerDrop(occlusions: [CGRect], band: CGFloat, width: CGFloat) -> CGFloat {
        occlusions
            .filter { $0.width > 0 && $0.height > 0 && $0.maxY > 0 && $0.minY < band && $0.minX < width && $0.maxX > 0 }
            .filter { !($0.maxY > band * 2 && $0.height > $0.width * 3) }
            .map { $0.maxY + spare }
            .max() ?? 0
    }

    /// Where the ribbon hangs: near the page's trailing edge, but never under an occlusion.
    public func ribbonX(pageMaxX: CGFloat, ribbonWidth: CGFloat) -> CGFloat {
        let preferred = pageMaxX - 54
        guard trailing > 0 else { return preferred }
        return min(preferred, containerWidth - trailing - ribbonWidth - Self.spare)
    }
}

/// A book's measure: lines of about 66 characters, the way a printed page sets them.
public enum Measure {
    /// The web view's body text at 100 %, and an average serif character's width in ems.
    static let baseFont: CGFloat = 16
    static let averageCharacter: CGFloat = 0.46
    /// Readium's own padding either side of the text.
    static let readiumPadding: CGFloat = 24
    public static let targetCharacters: CGFloat = 66

    static func characterWidth(_ fontScale: Double) -> CGFloat { baseFont * CGFloat(fontScale) * averageCharacter }

    /// Inset either side of a single column so its lines stay near `targetCharacters`.
    public static func sideInset(width: CGFloat, fontScale: Double) -> CGFloat {
        let column = targetCharacters * characterWidth(fontScale) + 2 * readiumPadding
        return max(0, ((width - column) / 2).rounded(.down))
    }

    public static func charactersPerLine(column: CGFloat, fontScale: Double) -> Int {
        Int(((column - 2 * readiumPadding) / characterWidth(fontScale)).rounded())
    }
}

extension ReaderPreferences {
    /// On a regular-width screen (iPad) the first book starts a step larger. Build 15 sets it larger
    /// again, for Apple Books' default density.
    public static func initialFontScale(forContentSizeRank rank: Int, regularWidth: Bool) -> Double {
        let raised = legacyInitialFontScale(forContentSizeRank: rank, regularWidth: regularWidth) * densityRaise(regularWidth: regularWidth)
        return min(fontScaleRange.upperBound, (raised * 100).rounded() / 100)
    }

    /// Build 14's first size, for telling a size never changed from one he chose.
    public static func legacyInitialFontScale(forContentSizeRank rank: Int, regularWidth: Bool) -> Double {
        let base = initialFontScale(forContentSizeRank: rank)
        return regularWidth ? (base * 1.15 * 100).rounded() / 100 : base
    }
}

// MARK: - Colour

/// Gatefold's own colours (outside the reader's themes), light and dark.
public struct Brand: Sendable {
    public var ribbon: UInt32
    /// Labels on a ribbon-coloured fill.
    public var onRibbon: UInt32
    public var paper: UInt32
    public var ink: UInt32

    public static let light = Brand(ribbon: 0x2F5D8A, onRibbon: 0xFFFFFF, paper: 0xFFFFFF, ink: 0x1D1D1F)
    /// White on the light blue of the night accent would be too faint, so labels there are near-black (6.8:1).
    public static let dark = Brand(ribbon: 0x7FA6D6, onRibbon: 0x1C1C1E, paper: 0x000000, ink: 0xF5F5F7)
}

/// Quiet words: a page number, a caption, a search result's words around the match, when a bookmark was made. They are
/// the primary ink, black by day and white by night, at an opacity over whatever is behind them, so they keep their
/// step below the words they sit with on any glass. The system's `.secondary` read 2.9:1 to 3.9:1 on the reader's
/// panels and 3.4:1 on the shelf, by day and by night (run 47721065393).
///
/// The opacity is the least that reads at 4.5:1 on the hardest place they were measured: Search's half-height glass,
/// which shows the most of the page behind it (`QuietInk.measured`).
public enum QuietInk {
    public static let day = 0.6
    public static let night = 0.65
    /// Increase Contrast.
    public static let dayIncreased = 0.75
    public static let nightIncreased = 0.85
    /// A field's prompt sits on the field's own fill, lighter than the glass by night.
    public static let nightPrompt = 0.75

    public static func opacity(dark: Bool, increased: Bool) -> Double {
        dark ? (increased ? nightIncreased : night) : (increased ? dayIncreased : day)
    }

    /// The colour quiet words come out as over `background`, at `opacity` of black by day or white by night.
    public static func ink(over background: UInt32, dark: Bool, opacity: Double) -> UInt32 {
        let b = ThemePalette.components(background), ink = dark ? 1.0 : 0.0
        func mix(_ c: Double) -> UInt32 { UInt32(((ink * opacity + c * (1 - opacity)) * 255).rounded()) }
        return mix(b.r) << 16 | mix(b.g) << 8 | mix(b.b)
    }

    /// What quiet words were measured on, on CI's iPad (run 47721065393), each the colour most of its words sat on.
    public static let measured: [(place: String, dark: Bool, background: UInt32)] = [
        ("the shelf", false, 0xFFFFFF),
        ("the shelf, under a cover's shadow", false, 0xEDEDED),
        ("the shelf", true, 0x000000),
        ("Contents, Bookmarks and Highlights", false, 0xF3F4F2),
        ("Contents, Bookmarks and Highlights", true, 0x141912),
        ("Search's results over Daylight's page", false, 0xDDDDDD),
        ("Search's results over Fog's page", false, 0xD6D7D8),
        ("Search's results over Sage's page", false, 0xD2D6D1),
        ("Search's results over Dusk's page", true, 0x464648),
        ("Search's results over Midnight's page", true, 0x313132),
    ]

    /// The fills a field's prompt was measured on (run 47721065393).
    public static let promptFills: [(place: String, dark: Bool, background: UInt32)] = [
        ("Search's field", false, 0xEEEEEE),
        ("Search's field over Dusk's page", true, 0x5A5A5D),
        ("Search's field over Midnight's page", true, 0x49494A),
    ]
}

extension ThemePalette {
    /// WCAG 2 contrast ratio between two colours.
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The label colour for a button filled with the accent: white or ink, whichever reads better.
    public var onAccent: UInt32 {
        let white: UInt32 = 0xFFFFFF, ink: UInt32 = 0x1B1A18
        return Self.contrast(white, accent) >= Self.contrast(ink, accent) ? white : ink
    }
}

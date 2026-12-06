import Foundation

/// The last resort for a jump's chapter that never placed its page (`NeverPlaced`) and that its reload didn't bring
/// either: its page shown at his anchor, words rather than nothing. And a loading sign wherever the screen would
/// otherwise look frozen or bare.
///
/// On CI's Duo (main run 46568767335) a Contents jump's chapter never placed. The veil let go at its 5 s limit onto a
/// bare page, the reload waited out its 30 s, and then the chapter was shown where it stood: blank, controls up, for
/// 31 s, and then the file's head, the tail of Chapter XXXVI, about 7,600 characters short of the Chapter XXXVII he
/// tapped. Its two bars: from a Contents or link tap the screen is never blank (no words, no veil, no loading sign) for
/// more than 1 s, and the last resort shows his anchor.
public enum LastResort {
    /// A veil held this long shows the loading sign: past it the screen looks frozen, and he can't tell his tap took.
    public static let veilSignAfter: Duration = .seconds(1)
    /// A page left bare (no words, no spinner) under a jump still on its way shows the loading sign at once: a veil
    /// lets go onto one only past its longest hold (`JumpLanding.letsGo`), and Readium's own spinner stops after 2 s on a
    /// spread that never begins loading.
    public static let bareSignAfter: Duration = .zero
    /// Any other page left bare with no veil over it shows the loading sign after this, whatever left it so (a jump
    /// whose reload made no page, a veil let go at its longest hold): never blank for longer than the bar's second.
    /// Not at once, so a page between two of Readium's spreads doesn't flash it.
    public static let bareAloneSignAfter: Duration = .seconds(1)
    /// How long the page's own scripts get to answer a landing before it is made natively.
    public static let scriptWait: Duration = .milliseconds(500)
    /// How long the last resort's page gets for its layout to have its load, stylesheets and fonts before its script
    /// lands and the check measures it. A page measured before its stylesheets came was laid out again once they did,
    /// and his anchor was 2 pages on as revealed (run 47676665399). Past this it lands as it stands, and the log says so.
    public static let settleLimit: Duration = .seconds(1)
    /// How many times the landing's check scrolls a miss away before the page is revealed. A re-measure that still
    /// misses is scrolled again: a late scroll from the page's process can undo the first (run 47660625696, revealed 9
    /// pages short after one move). Past this the page is revealed as it stands, and the log says so.
    public static let checkMoves = 3
    /// How long a chapter's reload waits on its page to load before the last resort shows the chapter instead.
    public static let reloadLimit: Duration = .seconds(30)

    /// Why a chapter's reload wasn't swapped in, so its last resort says why and reports it as such. A reload whose
    /// page another took the one standby slot from didn't wait out its limit: probe run 46720832123 logged one as
    /// "didn't load in 30 s" 90 ms after it was let go, and devices would have counted it as a slow load.
    public enum ReloadMiss: String, Sendable {
        /// Its page was still loading when its limit ran out.
        case notLoaded
        /// No page was made for it.
        case neverMade
        /// Its page was made, then another took the standby slot (or was swapped in from it) before this one could be.
        case replaced

        /// `made`: a page was made for the reload; `stillInSlot`: that page was still in the slot when it was given up.
        public init(made: Bool, stillInSlot: Bool) {
            self = !made ? .neverMade : stillInSlot ? .notLoaded : .replaced
        }

        /// How its chapter's arrival reports the last resort that follows.
        public var recovered: ChapterArrival.Recovered { self == .replaced ? .lastResortReplaced : .lastResort }

        /// For the log: what happened to the reload, waited on for `limit`.
        public func said(limit: Duration) -> String {
            switch self {
            case .notLoaded: "didn't load in \(limit.components.seconds) s"
            case .neverMade: "made no page"
            case .replaced: "lost its page to another in the standby slot before it could be swapped in"
            }
        }
    }

    /// Whether the loading sign shows: over a veil held `veilSignAfter` or longer, or over a page left bare for
    /// `bareSignAfter` or longer under a jump still on its way (`underAJump`), `bareAloneSignAfter` with none.
    /// `veilHeld` is nil with no veil up, `bareFor` nil with words, a spinner or a picture on the page.
    public static func showsSign(veilHeld: Duration?, bareFor: Duration?, underAJump: Bool = true) -> Bool {
        if let veilHeld { return veilHeld >= veilSignAfter }
        if let bareFor { return bareFor >= (underAJump ? bareSignAfter : bareAloneSignAfter) }
        return false
    }

    /// How long from now until the loading sign shows (`showsSign`) with nothing else changing: zero once it shows, nil
    /// when no time brings it (no veil held and no page bare). The reader sets one deadline by it, never a look loop.
    public static func signDue(veilHeld: Duration?, bareFor: Duration?, underAJump: Bool = true) -> Duration? {
        let (since, bar): (Duration, Duration)
        if let veilHeld { (since, bar) = (veilHeld, veilSignAfter) }
        else if let bareFor { (since, bar) = (bareFor, underAJump ? bareSignAfter : bareAloneSignAfter) }
        else { return nil }
        return max(.zero, bar - since)
    }

    /// What he sees, read in one look (UI tests' `reader.seen`): "sign" with the loading sign up, else "veil" with a
    /// veil over the page, else what the page shows ("words", "spinner" or "bare"). One look, so a test can't pair a
    /// bare page from before a reload's swap with no sign from after it (main run 46632243878 called that 3 s blank;
    /// its recording shows the sign, then words).
    public static func seen(sign: Bool, veil: Bool, page: PageShows) -> String {
        sign ? "sign" : veil ? "veil" : page.rawValue
    }

    /// Whether what he sees (`seen`) is blank: a veil, or a bare page, with no loading sign. Words, Readium's spinner
    /// or the sign are not.
    public static func isBlank(seen: String) -> Bool {
        !["sign", PageShows.words.rawValue, PageShows.spinner.rawValue].contains(seen)
    }

    /// Where the element with `id` starts in the text he reads of `html`, and that text's length, in characters: tags,
    /// comments, scripts, styles and the head count for nothing, an entity counts as one, and a run of white space
    /// as one (none before the first word or after the last). Nil when no tag carries the id.
    public static func textPlace(ofID id: String, inHTML html: String) -> (offset: Int, total: Int)? {
        let s = Array(html.unicodeScalars)
        let n = s.count
        var i = 0, count = 0, pendingSpace = false
        var found: Int?

        func lower(_ c: Unicode.Scalar) -> Unicode.Scalar {
            (c >= "A" && c <= "Z") ? Unicode.Scalar(c.value + 32)! : c
        }
        func starts(_ word: String, at at: Int) -> Bool {
            let w = Array(word.unicodeScalars)
            guard at + w.count <= n else { return false }
            for k in 0..<w.count where lower(s[at + k]) != w[k] { return false }
            return true
        }
        func index(of word: String, from: Int) -> Int? {
            var k = from
            while k < n { if starts(word, at: k) { return k }; k += 1 }
            return nil
        }
        func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\n" || c == "\t" || c == "\r" || c == "\u{0C}" }
        func carriesID(_ tag: String) -> Bool {
            for quote in ["\"", "'"] {
                let pattern = "(^|\\s)id\\s*=\\s*\(quote)\(NSRegularExpression.escapedPattern(for: id))\(quote)"
                if tag.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil { return true }
            }
            return false
        }

        while i < n {
            let c = s[i]
            if c == "<" {
                if starts("<!--", at: i) {
                    i = index(of: "-->", from: i + 4).map { $0 + 3 } ?? n
                    continue
                }
                // A whole element that is none of his text.
                var skipped = false
                for name in ["script", "style", "head"] where starts("<" + name, at: i) {
                    let after = i + name.count + 1
                    guard after < n, s[after] == ">" || isSpace(s[after]) || s[after] == "/" else { continue }
                    i = index(of: "</" + name, from: after).flatMap { end in index(of: ">", from: end).map { $0 + 1 } } ?? n
                    skipped = true
                    break
                }
                if skipped { continue }
                let end = index(of: ">", from: i + 1) ?? n
                if found == nil {
                    var tag = String.UnicodeScalarView()
                    tag.append(contentsOf: s[(i + 1)..<min(end, n)])
                    if carriesID(String(tag)) { found = count + (pendingSpace ? 1 : 0) }
                }
                i = end + 1
                continue
            }
            if isSpace(c) {
                if count > 0 { pendingSpace = true }
                i += 1
                continue
            }
            if pendingSpace { count += 1; pendingSpace = false }
            count += 1
            if c == "&" {
                // An entity: one character of his, `&name;` or `&#123;`.
                var k = i + 1
                while k < n, k - i <= 10, s[k] != ";", !isSpace(s[k]), s[k] != "<", s[k] != "&" { k += 1 }
                i = (k < n && s[k] == ";") ? k + 1 : i + 1
                continue
            }
            i += 1
        }
        return found.map { ($0, count) }
    }

    /// The page, of `pages`, that a place `fraction` of the way through its chapter's text is on.
    public static func page(at fraction: Double, of pages: Int) -> Int {
        guard pages > 0, fraction.isFinite else { return 0 }
        return min(pages - 1, max(0, Int((fraction * Double(pages)).rounded(.down))))
    }

    /// How many pages the anchor is from the page in view, by its left edge in the page's coordinates: 0 is on screen,
    /// 1 the next page, -1 the one before.
    public static func miss(anchorLeft: Double, pageWidth: Double) -> Int {
        guard pageWidth > 0, anchorLeft.isFinite else { return 0 }
        return Int((anchorLeft / pageWidth).rounded(.down))
    }

    /// How many pages the anchor is from the page the scroll view shows, from what the page's script read: the anchor's
    /// box (its left edge, or top in scroll mode) against the page's own scroll, both the script's, and the scroll
    /// view's offset (`shownFrom`, in the same terms: `scrollViewOffset`). The script can still see itself where the scroll
    /// view was before a native scroll: on CI's Duo (run 46990963632) it read his anchor 9 pages on from a page it still
    /// saw at the chapter's start, while the scroll view showed the estimate's page 10, one page past it.
    public static func miss(box: Double, pageScroll: Double, shownFrom: Double, pageWidth: Double) -> Int {
        miss(anchorLeft: box + pageScroll - shownFrom, pageWidth: pageWidth)
    }

    /// The page's own scroll (`window.scrollX`) as the scroll view's offset: the same left to right; right to left,
    /// WebKit's runs from 0 at the right page down to minus the rest, where the scroll view's runs from 0 at the left.
    public static func scrollViewOffset(ofPageScroll scroll: Double, rightToLeft: Bool, contentWidth: Double, pageWidth: Double) -> Double {
        rightToLeft ? max(0, contentWidth - pageWidth) + scroll : scroll
    }
}

extension JumpLanding {
    /// Whether a veil whose limit has come lets go onto a page showing `page`: onto words or Readium's spinner, never a
    /// bare page. Over a bare page it holds, the loading sign over it, until the page shows something; his tap on it
    /// brings up the controls instead, so the tap is answered and he can go elsewhere.
    public nonisolated static func letsGo(onto page: PageShows) -> Bool {
        page != .bare
    }

    /// The longest a veil holds over a bare page: past it, it lets go and the bare page shows the loading sign.
    public static let veilHoldsAtMost: Duration = veilLimit + NeverPlaced.spinnerLimit

    /// Whether a veil at its limit, held for `held`, lets go onto a page showing `page`: onto words or the spinner at
    /// once, onto a bare page only once it has held it for `veilHoldsAtMost`.
    public static func letsGo(onto page: PageShows, heldFor held: Duration) -> Bool {
        letsGo(onto: page) || held >= veilHoldsAtMost
    }
}

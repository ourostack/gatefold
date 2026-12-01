import Foundation

/// The last resort for a jump's chapter that never placed its page (`NeverPlaced`): its page shown at once, at his
/// anchor, while a reload loads behind it; and a loading sign wherever the screen would otherwise look frozen or bare.
///
/// On CI's Duo (main run 46568767335) a Contents jump's chapter never placed. The veil let go at its 5 s limit onto a
/// bare page, the reload waited out its 30 s, and then the chapter was shown where it stood: blank, controls up, for
/// 31 s, and then the file's head, the tail of Chapter XXXVI, about 7,600 characters short of the Chapter XXXVII he
/// tapped. Its two bars: from a Contents or link tap the screen is never blank with no words for more than 1 s, and
/// the last resort shows his anchor.
public enum LastResort {
    /// A veil held this long shows the loading sign: past it the screen looks frozen, and he can't tell his tap took.
    public static let veilSignAfter: Duration = .seconds(1)
    /// A page left bare (no words, no spinner) under a jump still on its way shows the loading sign at once: only his
    /// tap lets a veil go onto one (`JumpLanding.letsGo`), and Readium's own spinner stops after 2 s on a spread that
    /// never begins loading.
    public static let bareSignAfter: Duration = .zero
    /// How long the page's own scripts get to answer a landing, or a look at where the anchor is, before the landing is
    /// made natively (or the look is given up).
    public static let scriptWait: Duration = .milliseconds(500)

    /// Whether the loading sign shows: over a veil held `veilSignAfter` or longer, or over a page left bare under a jump
    /// still on its way for `bareSignAfter` or longer. `veilHeld` is nil with no veil up, `bareFor` nil with words or a
    /// spinner on the page, or no jump on its way.
    public static func showsSign(veilHeld: Duration?, bareFor: Duration?) -> Bool {
        if let veilHeld { return veilHeld >= veilSignAfter }
        if let bareFor { return bareFor >= bareSignAfter }
        return false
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

    /// A turn of his while the last resort shows the chapter: the page moves natively, whatever its scripts do.
    public enum Turn: Equatable {
        /// Scroll the page to `toX`.
        case move(toX: Double)
        /// Past the chapter's first or last page: on to the neighbouring chapter.
        case neighbour
    }

    /// His turn from the page at `x` (the page it is nearest), the page `pageWidth` wide, the chapter `contentWidth`.
    public static func turn(forward: Bool, x: Double, pageWidth: Double, contentWidth: Double) -> Turn {
        guard pageWidth > 0 else { return .neighbour }
        let pages = max(1, Int((contentWidth / pageWidth).rounded()))
        let next = Int((x / pageWidth).rounded()) + (forward ? 1 : -1)
        guard next >= 0, next < pages else { return .neighbour }
        return .move(toX: Double(next) * pageWidth)
    }

    /// His place in the chapter when the reload is swapped in: the start of the page in view at `x`.
    public static func progression(x: Double, contentWidth: Double) -> Double {
        guard contentWidth > 0 else { return 0 }
        return min(1, max(0, x / contentWidth))
    }
}

extension JumpLanding {
    /// Whether a veil whose limit has come lets go onto a page showing `page`: onto words or Readium's spinner, never
    /// a bare page (it holds, with the loading sign, until the page shows something or the last resort does). His tap
    /// lets it go whatever is under it: a veil he can't dismiss held his screen like a panel (Ari).
    public nonisolated static func letsGo(onto page: PageShows, byTap: Bool) -> Bool {
        byTap || page != .bare
    }
}

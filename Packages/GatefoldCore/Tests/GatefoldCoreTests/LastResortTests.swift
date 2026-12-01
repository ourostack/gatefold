import Testing
@testable import GatefoldCore

/// The last resort for a jump's chapter that never placed its page (`NeverPlaced`). On CI's Duo (main run
/// 46568767335) the page sat blank, controls up, for 31 s while a reload waited out its 30 s; then the chapter was shown
/// at its file's head, the tail of Chapter XXXVI, about 7,600 characters short of the Chapter XXXVII he tapped.
@Suite struct LastResortTests {
    // MARK: Never blank

    /// A veil lets go at its limit only onto words or Readium's spinner, never onto a bare page; his tap lets it go
    /// whatever is under it (a veil he can't dismiss held his screen like a panel, Ari).
    @Test func aVeilAtItsLimitLetsGoOnlyOntoWordsOrTheSpinner() {
        #expect(JumpLanding.letsGo(onto: .words, byTap: false))
        #expect(JumpLanding.letsGo(onto: .spinner, byTap: false))
        #expect(!JumpLanding.letsGo(onto: .bare, byTap: false), "the veil let go onto a page with nothing on it")
        #expect(JumpLanding.letsGo(onto: .bare, byTap: true), "his tap lets the veil go")
    }

    /// The loading sign: over a veil held past 1 s, so the tap is seen to have taken, and over a page left bare under
    /// a jump still on its way past half a second.
    @Test func theLoadingSignShowsOverAVeilHeldPastASecond() {
        #expect(!LastResort.showsSign(veilHeld: .milliseconds(999), bareFor: nil))
        #expect(LastResort.showsSign(veilHeld: .seconds(1), bareFor: nil))
    }

    @Test func theLoadingSignShowsOverABarePageUnderAJumpPastHalfASecond() {
        #expect(!LastResort.showsSign(veilHeld: nil, bareFor: nil), "no jump on its way, or words on the page")
        #expect(!LastResort.showsSign(veilHeld: nil, bareFor: .milliseconds(499)))
        #expect(LastResort.showsSign(veilHeld: nil, bareFor: .milliseconds(500)))
    }

    // MARK: The anchor

    /// Counted in the text he reads: tags, scripts, styles, comments and the head are no characters of his, an
    /// entity is one, and a run of white space is one.
    @Test func theAnchorsPlaceCountsOnlyTheTextHeReads() throws {
        let html = """
        <html><head><title>Pride</title><style>p { margin: 0 }</style></head><body>
        <p class="x">ab&amp;cd</p>   <!-- a long comment that is not his -->
        <script>var notHis = "0123456789";</script>
        <h2 id="pgepubid00295"><span>CHAPTER</span></h2><p>efghij</p></body></html>
        """
        // His text: "ab&cd" (5), one space, "CHAPTER" (7), "efghij" (6), with the spaces between collapsed.
        let place = try #require(LastResort.textPlace(ofID: "pgepubid00295", inHTML: html))
        #expect(place.offset == 6, "after \"ab&cd \"")
        #expect(place.total == 6 + 7 + 6)
    }

    @Test func anIDInSingleQuotesOrAmongOtherAttributesIsFound() {
        let html = "<body><p>abcd</p><div class='c' id='x2'>ef</div></body>"
        #expect(LastResort.textPlace(ofID: "x2", inHTML: html)?.offset == 4)
        #expect(LastResort.textPlace(ofID: "x", inHTML: html) == nil, "a prefix of an id is not the id")
        #expect(LastResort.textPlace(ofID: "missing", inHTML: html) == nil)
    }

    /// Chapter XXXVII in Pride and Prejudice's h-9: 7,757 of 38,091 characters, about a fifth of the way through.
    @Test func theAnchorsPageIsItsShareOfThePages() {
        #expect(LastResort.page(at: 7_757.0 / 38_091.0, of: 20) == 4)
        #expect(LastResort.page(at: 0, of: 20) == 0)
        #expect(LastResort.page(at: 1, of: 20) == 19, "the last page, not one past it")
        #expect(LastResort.page(at: 0.5, of: 0) == 0)
    }

    /// The miss after a landing, in pages: the anchor's left edge against the page in view (0 is on screen).
    @Test func theMissIsCountedInPages() {
        #expect(LastResort.miss(anchorLeft: 10, pageWidth: 466) == 0)
        #expect(LastResort.miss(anchorLeft: 465.9, pageWidth: 466) == 0)
        #expect(LastResort.miss(anchorLeft: 466, pageWidth: 466) == 1, "on the next page")
        #expect(LastResort.miss(anchorLeft: -1, pageWidth: 466) == -1, "on the page before")
        #expect(LastResort.miss(anchorLeft: 3 * 466 + 5, pageWidth: 466) == 3)
    }

    // MARK: His turns before the reload lands

    /// A turn moves the page natively, a page at a time, whatever the page's scripts do; past the chapter's first or
    /// last page it goes to the neighbouring chapter, never nothing.
    @Test func aTurnMovesThePageAPageAtATime() {
        #expect(LastResort.turn(forward: true, x: 932, pageWidth: 466, contentWidth: 4660) == .move(toX: 1398))
        #expect(LastResort.turn(forward: false, x: 932, pageWidth: 466, contentWidth: 4660) == .move(toX: 466))
        #expect(LastResort.turn(forward: true, x: 930.5, pageWidth: 466, contentWidth: 4660) == .move(toX: 1398), "from the page it is nearest")
    }

    @Test func aTurnPastTheChaptersEdgeGoesToItsNeighbour() {
        #expect(LastResort.turn(forward: true, x: 4194, pageWidth: 466, contentWidth: 4660) == .neighbour)
        #expect(LastResort.turn(forward: false, x: 0, pageWidth: 466, contentWidth: 4660) == .neighbour)
        #expect(LastResort.turn(forward: true, x: 0, pageWidth: 466, contentWidth: 466) == .neighbour, "a one-page chapter")
    }

    /// When the reload is swapped in, his place is the page he turned to: the start of the page in view.
    @Test func hisPlaceAtTheSwapIsThePageInView() {
        #expect(LastResort.progression(x: 1398, contentWidth: 4660) == 0.3)
        #expect(LastResort.progression(x: 0, contentWidth: 0) == 0)
    }
}

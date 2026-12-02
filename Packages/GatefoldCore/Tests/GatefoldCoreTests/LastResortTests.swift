import Testing
@testable import GatefoldCore

/// The last resort for a jump's chapter that never placed its page (`NeverPlaced`), when its reload didn't bring it
/// either. On CI's Duo (main run 46568767335) the page sat blank, controls up, for 31 s while a reload waited out its
/// 30 s; then the chapter was shown at its file's head, the tail of Chapter XXXVI, about 7,600 characters short of the
/// Chapter XXXVII he tapped.
@Suite struct LastResortTests {
    // MARK: Never blank

    /// What he sees is read in one look: the sign, else a veil, else the page. A UI test that read the page, then the
    /// sign, then the veil as separate looks read a bare page from before a reload's swap and no sign from after it, when
    /// the page already had its words, and called it 3 s blank (main run 46632243878: the recording shows the sign, then
    /// words, never a blank frame).
    @Test func whatHeSeesIsOneLookSignFirstThenVeilThenThePage() {
        #expect(LastResort.seen(sign: true, veil: true, page: .bare) == "sign")
        #expect(LastResort.seen(sign: true, veil: false, page: .bare) == "sign")
        #expect(LastResort.seen(sign: false, veil: true, page: .words) == "veil")
        #expect(LastResort.seen(sign: false, veil: false, page: .words) == "words")
        #expect(LastResort.seen(sign: false, veil: false, page: .spinner) == "spinner")
        #expect(LastResort.seen(sign: false, veil: false, page: .bare) == "bare")
    }

    /// Only the sign, words or Readium's spinner count as not blank; a veil or a bare page with no sign is blank.
    @Test func blankIsAVeilOrABarePageWithNoSign() {
        #expect(!LastResort.isBlank(seen: "sign"))
        #expect(!LastResort.isBlank(seen: "words"))
        #expect(!LastResort.isBlank(seen: "spinner"))
        #expect(LastResort.isBlank(seen: "veil"))
        #expect(LastResort.isBlank(seen: "bare"))
        #expect(LastResort.isBlank(seen: "unread"))
    }

    /// A veil lets go at its limit only onto words or Readium's spinner, never onto a bare page: there it holds, the
    /// loading sign over it, and his tap brings up the controls instead (main run 46568767335: bare, controls up, 31 s).
    @Test func aVeilAtItsLimitLetsGoOnlyOntoWordsOrTheSpinner() {
        #expect(JumpLanding.letsGo(onto: .words))
        #expect(JumpLanding.letsGo(onto: .spinner))
        #expect(!JumpLanding.letsGo(onto: .bare), "the veil let go onto a page with nothing on it")
    }

    /// Over a bare page the veil holds for its own limit and Readium's spinner's past it (`veilHoldsAtMost`, 65 s), and
    /// then lets go onto the loading sign: a veil held for ever would leave his taps answered only by the controls.
    @MainActor @Test func aVeilHoldsABarePageAtMostASpinnersLimitPastItsOwn() {
        #expect(JumpLanding.veilHoldsAtMost == JumpLanding.veilLimit + NeverPlaced.spinnerLimit)
        #expect(!JumpLanding.letsGo(onto: .bare, heldFor: .seconds(64)), "let go of a bare page before its longest hold")
        #expect(JumpLanding.letsGo(onto: .bare, heldFor: .seconds(65)), "held a bare page past its longest hold")
        #expect(JumpLanding.letsGo(onto: .words, heldFor: .seconds(5)))
        #expect(JumpLanding.letsGo(onto: .spinner, heldFor: .seconds(5)))
    }

    /// The loading sign: over a veil held past 1 s, so the tap is seen to have taken, and at once over a page left bare
    /// under a jump still on its way.
    @Test func theLoadingSignShowsOverAVeilHeldPastASecond() {
        #expect(!LastResort.showsSign(veilHeld: .milliseconds(999), bareFor: nil))
        #expect(LastResort.showsSign(veilHeld: .seconds(1), bareFor: nil))
    }

    @Test func theLoadingSignShowsAtOnceOverABarePageUnderAJump() {
        #expect(!LastResort.showsSign(veilHeld: nil, bareFor: nil), "no jump on its way, or words on the page")
        #expect(LastResort.showsSign(veilHeld: nil, bareFor: .zero))
    }

    /// A page bare with no jump on its way (a reload that made no page, a veil let go at its longest hold) shows the
    /// sign too, once it has been bare for the bar's second: never blank longer than that, whatever left it so.
    @Test func theLoadingSignShowsOverAnyBarePageWithinASecond() {
        #expect(!LastResort.showsSign(veilHeld: nil, bareFor: .milliseconds(999), underAJump: false))
        #expect(LastResort.showsSign(veilHeld: nil, bareFor: .seconds(1), underAJump: false))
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

    /// A reload that lost its page to another in the one standby slot isn't a slow load: its last resort says so and is
    /// reported as its own reason, so devices' numbers don't count it with reloads that didn't load in time. Probe run
    /// 46720832123 logged one "didn't load in 30 s" 90 ms after it was let go.
    @Test func aReloadWhosePageAnotherReplacedIsNotASlowLoad() {
        let replaced = LastResort.ReloadMiss(made: true, stillInSlot: false)
        #expect(replaced == .replaced)
        #expect(replaced.recovered == .lastResortReplaced)
        #expect(ChapterArrival.Recovered.lastResortReplaced.rawValue == "last_resort_replaced")
        #expect(!replaced.said(limit: .seconds(30)).contains("30 s"), "\(replaced.said(limit: .seconds(30)))")

        let slow = LastResort.ReloadMiss(made: true, stillInSlot: true)
        #expect(slow == .notLoaded)
        #expect(slow.recovered == .lastResort)
        #expect(slow.said(limit: .seconds(30)) == "didn't load in 30 s")

        let none = LastResort.ReloadMiss(made: false, stillInSlot: false)
        #expect(none == .neverMade)
        #expect(none.recovered == .lastResort)
        #expect(!none.said(limit: .seconds(30)).contains("30 s"))
    }

    /// The reader's reload waits 30 s on its page before the last resort.
    @Test func aReloadWaitsThirtySecondsOnItsPage() {
        #expect(LastResort.reloadLimit == .seconds(30))
    }
}

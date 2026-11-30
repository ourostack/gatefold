import Testing
@testable import GatefoldCore

/// gatefold#562: a landing's settle put the Cloud's words at the top of the left page, and the read of his first
/// words made straight after found the left page as it was before that move. Here the page answers with the
/// pre-move page for `stale` reads, then with the placed words. Stand-in words, never a book's.
@MainActor @Suite struct PlacedWordsTests {
    static let placed = "the stand-in words the landing placed at the top of the left page"
    static let before = "stand-in words from the top of the left page before the move"

    private func page(stale: Int) -> (read: () async -> String?, reads: () -> Int) {
        var made = 0
        let read: () async -> String? = {
            made += 1
            // As the page's script reads them: the first 64 characters, whitespace as the book has it.
            return String((made <= stale ? Self.before : "the  stand-in words\nthe landing placed at the top of the left page, and on").prefix(64))
        }
        return (read, { made })
    }

    @Test func aReadOfThePageBeforeTheMoveIsReadAgainUntilItShowsThePlacedWords() async {
        let (read, made) = page(stale: 1)
        var beats = 0
        let result = await PlacedWords.read(read, placed: Self.placed, beat: { beats += 1 })
        #expect(result.begun, "kept the page before the move: \(result.words ?? "nil")")
        #expect(PlacedWords.begin(result.words, with: Self.placed))
        #expect(result.reads == 2 && made() == 2 && beats == 1, "read \(made()) times with \(beats) beats, said \(result.reads)")
    }

    /// A page already showing the placed words is read once: nothing waits on it.
    @Test func aPageShowingThePlacedWordsIsReadOnce() async {
        let (read, made) = page(stale: 0)
        let result = await PlacedWords.read(read, placed: Self.placed, beat: {})
        #expect(result.begun && result.reads == 1 && made() == 1)
    }

    /// A page that never shows them is given up on after its reads, and says so.
    @Test func aPageThatNeverShowsThemIsGivenUpOnAfterItsReads() async {
        let (read, made) = page(stale: .max)
        let result = await PlacedWords.read(read, placed: Self.placed, beat: {})
        #expect(!result.begun && result.reads == PlacedWords.reads && made() == PlacedWords.reads)
    }

    /// He moved, or the book closed: no more reads.
    @Test func aReadStopsOnceTheLandingIsNoLongerCurrent() async {
        let (read, made) = page(stale: .max)
        var current = true
        let result = await PlacedWords.read(read, placed: Self.placed, beat: { current = false }, current: { current })
        #expect(!result.begun && made() == 1)
    }

    @Test func wordsBeginWithThePlacedOnesWhateverTheWhitespace() {
        #expect(PlacedWords.begin("  the stand-in\nwords the landing placed", with: Self.placed))
        #expect(!PlacedWords.begin(Self.before, with: Self.placed))
        #expect(!PlacedWords.begin(nil, with: Self.placed))
        #expect(!PlacedWords.begin("", with: Self.placed))
        // A read cut short at the end of a short paragraph still compares on what it has.
        #expect(PlacedWords.begin("the stand-in", with: Self.placed))
    }

    /// gatefold#793 (App runs 46448538014, 46412935611 and 46271144150, a starved iPad): the settle reported the
    /// Cloud's words placed on the left page, but every read for 2.3 s found the spread before, and the screen stayed
    /// on that spread until he left. The landing's own words were kept as his place, so the reopen came back a spread
    /// later than the page he left. A page that is really early is put back on the placed words once.
    @Test func aPageThatStaysOnOtherWordsIsSettledAgainOnce() async {
        var settled = false, settles = 0, made = 0
        let read: () async -> String? = {
            made += 1
            return settled ? Self.placed : Self.before
        }
        let kept = await PlacedWords.keep(read, placed: Self.placed, beat: {},
                                          settleAgain: { settles += 1; settled = true; return true })
        #expect(settles == 1, "settled again \(settles) times")
        #expect(kept == .shownAfterSettlingAgain(reads: PlacedWords.reads + 1), "kept \(kept) after \(made) reads")
    }

    /// Settled again and still on other words: the screen is what he reads, so its words are his place, and a reopen
    /// comes back to the page he left.
    @Test func aPageThatStaysOnOtherWordsAfterASecondSettleKeepsTheWordsOnScreen() async {
        var settles = 0
        let (read, made) = page(stale: .max)
        let kept = await PlacedWords.keep(read, placed: Self.placed, beat: {},
                                          settleAgain: { settles += 1; return true })
        #expect(settles == 1)
        #expect(kept == .onScreen(String(Self.before.prefix(64)), reads: 2 * PlacedWords.reads), "kept \(kept) after \(made()) reads")
    }

    /// gatefold#562 stays as it was: reads of the page before the move find the placed words once it has laid out,
    /// and nothing is settled again.
    @Test func aStaleReadIsReadAgainWithoutASecondSettle() async {
        var settles = 0
        let (read, _) = page(stale: 1)
        let kept = await PlacedWords.keep(read, placed: Self.placed, beat: {},
                                          settleAgain: { settles += 1; return true })
        #expect(kept == .shown(reads: 2) && settles == 0, "kept \(kept), settled again \(settles) times")
    }

    /// A page whose words can't be read keeps the landing's own words, as the settle placed them.
    @Test func aPageWithNoWordsToReadKeepsTheLandingsWords() async {
        var settles = 0
        let kept = await PlacedWords.keep({ nil }, placed: Self.placed, beat: {},
                                          settleAgain: { settles += 1; return true })
        #expect(kept == .landing(reads: 2 * PlacedWords.reads) && settles == 1, "kept \(kept)")
    }

    /// He moved during the first look: nothing is settled again and nothing is kept.
    @Test func aLandingOvertakenBeforeItsSecondSettleKeepsNothing() async {
        var settles = 0, current = true
        let (read, _) = page(stale: .max)
        let kept = await PlacedWords.keep(read, placed: Self.placed, beat: { current = false },
                                          settleAgain: { settles += 1; return true }, current: { current })
        #expect(kept == .overtaken && settles == 0)
    }

    /// A second settle that couldn't run (a reflow took the page) leaves the page where it is: its words are his place.
    @Test func aSecondSettleThatCouldNotRunKeepsTheWordsOnScreen() async {
        let (read, _) = page(stale: .max)
        let kept = await PlacedWords.keep(read, placed: Self.placed, beat: {}, settleAgain: { false })
        #expect(kept == .onScreen(String(Self.before.prefix(64)), reads: PlacedWords.reads + 1), "kept \(kept)")
    }
}

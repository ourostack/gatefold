import Testing
@testable import GatefoldCore

/// gatefold#94, #783, #784: on CI a turn or jump into another chapter waited 50 to 80 s for its web view's page process.
/// Whether readers wait a little of that is counted, bucketed: from his ask to the new chapter's words showing, and
/// whether that chapter came in a web view made new or one reused from a spread taken down.
struct ChapterArrivalTests {
    final class View {}
    final class Document {}
    let old = View(), next = View()
    let oldDocument = Document(), nextDocument = Document()

    func look(_ ms: Int, _ view: View?, _ document: Document?, documents: Int, words: Bool) -> ChapterArrival.Look {
        .init(ms: ms, view: view.map(ObjectIdentifier.init), document: document.map(ObjectIdentifier.init), documents: documents, words: words)
    }

    func asked(_ via: ChapterArrival.Via = .turn) -> ChapterArrival {
        var arrival = ChapterArrival()
        _ = arrival.ask(via, look: look(0, old, oldDocument, documents: 1, words: true))
        return arrival
    }

    @Test func theBucketsAreTheOnesAsked() {
        #expect(ChapterArrival.bucket(ms: 0) == "<250ms")
        #expect(ChapterArrival.bucket(ms: 249) == "<250ms")
        #expect(ChapterArrival.bucket(ms: 250) == "<500ms")
        #expect(ChapterArrival.bucket(ms: 999) == "<1s")
        #expect(ChapterArrival.bucket(ms: 1999) == "<2s")
        #expect(ChapterArrival.bucket(ms: 4999) == "<5s")
        #expect(ChapterArrival.bucket(ms: 5000) == ">=5s")
        #expect(ChapterArrival.bucket(ms: 80_000) == ">=5s")
    }

    @Test func aTurnIntoANewWebViewIsTimedToItsWords() {
        var a = asked()
        #expect(a.moved(look(60, next, nil, documents: 0, words: false)) == nil)
        #expect(a.isWatching)
        #expect(a.look(look(300, next, nil, documents: 0, words: false)) == nil, "reported before its words showed")
        let report = a.look(look(1400, next, nextDocument, documents: 1, words: true))
        #expect(report == .init(via: .turn, bucket: "<2s", webView: .new))
        #expect(!a.isWatching)
        #expect(a.look(look(1500, next, nextDocument, documents: 1, words: true)) == nil, "reported twice")
    }

    @Test func aChapterInAReusedWebViewSaysSo() {
        var a = asked(.jump)
        _ = a.moved(look(40, next, oldDocument, documents: 1, words: false))
        // Reused: it held the spread before's document, and its own load is the second it has had.
        #expect(a.look(look(420, next, nextDocument, documents: 2, words: true)) == .init(via: .jump, bucket: "<500ms", webView: .reused))
    }

    @Test func aPreloadedChapterArrivesAtOnce() {
        var a = asked()
        #expect(a.moved(look(30, next, nextDocument, documents: 1, words: true)) == .init(via: .turn, bucket: "<250ms", webView: .new))
    }

    /// A chapter kept ready beside his (gatefold#1142) arrives in the web view that loaded it before he asked: its page
    /// process was running and its document in, so it is neither new nor reused, though it has had one document.
    @Test func aChapterKeptReadyBesideHimSaysSo() {
        var a = ChapterArrival()
        _ = a.ask(.turn, look: look(0, old, oldDocument, documents: 1, words: true), kept: [ObjectIdentifier(next)])
        #expect(a.moved(look(30, next, nextDocument, documents: 1, words: true)) == .init(via: .turn, bucket: "<250ms", webView: .kept))
    }

    /// A web view kept beside him that isn't the one the chapter came in leaves the chapter's as it was.
    @Test func aWebViewKeptElsewhereLeavesTheChaptersAsItWas() {
        var a = ChapterArrival()
        _ = a.ask(.jump, look: look(0, old, oldDocument, documents: 1, words: true), kept: [ObjectIdentifier(View())])
        _ = a.moved(look(40, next, nil, documents: 0, words: false))
        #expect(a.look(look(900, next, nextDocument, documents: 1, words: true)) == .init(via: .jump, bucket: "<1s", webView: .new))
    }

    @Test func aTurnWithinTheChapterIsNotCounted() {
        var a = asked()
        #expect(a.moved(look(30, old, oldDocument, documents: 1, words: true)) == nil)
        #expect(!a.isWatching)
    }

    @Test func aJumpThatReloadsTheSameWebViewIsAChapterArrival() {
        // A far jump whose new spread took the very web view the old one gave up: same view, its own new document.
        var a = asked(.jump)
        _ = a.moved(look(50, old, nextDocument, documents: 2, words: false))
        #expect(a.isWatching)
        #expect(a.look(look(700, old, nextDocument, documents: 2, words: true)) == .init(via: .jump, bucket: "<1s", webView: .reused))
    }

    @Test func theOldChaptersWordsAreNotItsArrival() {
        var a = asked()
        _ = a.moved(look(30, next, nil, documents: 0, words: false))
        #expect(a.look(look(200, next, oldDocument, documents: 1, words: true)) == nil, "the old chapter's words counted as the new one's")
    }

    @Test func fiveSecondsWithoutWordsIsReportedAsSlowOnceItsWebViewIsKnown() {
        var a = asked()
        _ = a.moved(look(30, next, nil, documents: 0, words: false))
        #expect(a.look(look(4990, next, nil, documents: 0, words: false)) == nil)
        // Nothing loaded in it yet: a new web view, whatever comes.
        #expect(a.look(look(5010, next, nil, documents: 0, words: false)) == .init(via: .turn, bucket: ">=5s", webView: .new, outcome: .waiting))
        #expect(!a.isWatching)
    }

    @Test func aSlowWebViewThatCouldBeEitherWaitsForItsWords() {
        // One document: a new web view whose load is in, or a reused one still on the document before.
        var a = asked()
        _ = a.moved(look(30, next, oldDocument, documents: 1, words: false))
        #expect(a.look(look(6000, next, oldDocument, documents: 1, words: false)) == nil)
        #expect(a.look(look(52_000, next, nextDocument, documents: 2, words: true)) == .init(via: .turn, bucket: ">=5s", webView: .reused))
    }

    @Test func aSlowArrivalCutShortIsReportedAsSlow() {
        var a = asked()
        _ = a.moved(look(30, next, oldDocument, documents: 1, words: false))
        _ = a.look(look(6000, next, oldDocument, documents: 1, words: false))
        #expect(a.end(ms: 9000) == .init(via: .turn, bucket: ">=5s", webView: .unknown, outcome: .left))
        #expect(!a.isWatching)
    }

    @Test func aQuickArrivalCutShortIsNotReported() {
        // He turned again, or closed the book, before the words came and before 5 s: nothing honest to send.
        var a = asked()
        _ = a.moved(look(30, next, nil, documents: 0, words: false))
        #expect(a.end(ms: 1200) == nil)
    }

    @Test func aNewAskEndsTheOneBefore() {
        var a = asked()
        _ = a.moved(look(30, next, nil, documents: 0, words: false))
        let ended = a.ask(.jump, look: look(7000, next, nil, documents: 0, words: false))
        #expect(ended == .init(via: .turn, bucket: ">=5s", webView: .new, outcome: .left))
    }

    @Test func aTurnLaidBackIsNotCounted() {
        // A curl's leaf let go and laid back down: the navigator is back on the page he never left.
        var a = asked()
        _ = a.moved(look(30, next, nil, documents: 0, words: false))
        a.drop()
        #expect(!a.isWatching)
        #expect(a.look(look(6000, old, oldDocument, documents: 1, words: true)) == nil)
        #expect(a.end(ms: 9000) == nil)
    }

    @Test func aWatchGivesUpAtItsLimit() {
        var a = asked()
        _ = a.moved(look(30, next, oldDocument, documents: 1, words: false))
        #expect(a.look(look(ChapterArrival.limitMs, next, oldDocument, documents: 1, words: false))
            == .init(via: .turn, bucket: ">=5s", webView: .unknown, outcome: .waiting))
        #expect(!a.isWatching)
    }

    /// A jump says where he tapped for it: a Contents entry or a link in the book (or neither: a search, the scrubber).
    @Test func aJumpSaysWhereHeTappedForIt() {
        var a = ChapterArrival()
        _ = a.ask(.jump, from: .contents, look: look(0, old, oldDocument, documents: 1, words: true))
        _ = a.moved(look(60, next, nil, documents: 0, words: false))
        #expect(a.look(look(700, next, nextDocument, documents: 1, words: true))?.from == .contents)
        _ = a.ask(.jump, from: .link, look: look(0, next, nextDocument, documents: 1, words: true))
        _ = a.moved(look(60, old, nil, documents: 0, words: false))
        let slow = a.end(ms: 6_000)
        #expect(slow?.from == .link, "a slow jump says so too")
    }

    @Test func aTurnSaysNoWhere() {
        var a = asked()
        _ = a.moved(look(60, next, nil, documents: 0, words: false))
        #expect(a.look(look(700, next, nextDocument, documents: 1, words: true))?.from == nil)
    }

    // MARK: A chapter that never placed (gatefold#821)

    /// A jump whose chapter never placed is recovered by a reload or, failing that, the last resort. While it recovers it
    /// isn't reported as slow at 5 s: it waits for the words its recovery shows, and says which recovery showed them.
    @Test func aChapterBroughtByItsReloadSaysSo() {
        var a = asked(.jump)
        _ = a.moved(look(40, next, oldDocument, documents: 2, words: false))
        a.recovering(look(3_000, next, nil, documents: 0, words: false))
        #expect(a.look(look(6_000, next, nextDocument, documents: 2, words: false)) == nil,
                "reported as slow while its reload was still on its way")
        a.recovered(.reload)
        let reloaded = View(), reloadedDocument = Document()
        let report = a.look(look(9_000, reloaded, reloadedDocument, documents: 1, words: true))
        #expect(report == .init(via: .jump, bucket: ">=5s", webView: .new, recovered: .reload))
    }

    /// A jump whose chapter never placed can have a move (Readium's go) that never returns: the host says it moved only
    /// once the move returns, so before #632's fold its recovery found nothing on its way and the jump reported nothing.
    /// The never-placed verdict is itself the move: the jump is watched from there and says how it was recovered.
    @Test func aNeverPlacedJumpWhoseMoveNeverReturnsStillReports() {
        var a = asked(.jump)
        #expect(a.awaitsMove)
        a.recovering(look(3_000, old, nextDocument, documents: 2, words: false))
        #expect(a.isWatching, "the verdict didn't start the watch")
        #expect(!a.awaitsMove, "the move was still awaited after the verdict")
        #expect(a.look(look(6_000, old, nextDocument, documents: 2, words: false)) == nil,
                "reported as slow while its reload was still on its way")
        a.recovered(.reload)
        let reloaded = View(), reloadedDocument = Document()
        #expect(a.look(look(9_000, reloaded, reloadedDocument, documents: 1, words: true))
                == .init(via: .jump, bucket: ">=5s", webView: .new, recovered: .reload))
        #expect(a.moved(look(40_000, reloaded, reloadedDocument, documents: 1, words: true)) == nil,
                "the move's late return counted it again")
    }

    /// Left before its reload's words showed, the same jump is sent as left, with its recovery.
    @Test func aNeverPlacedJumpWhoseMoveNeverReturnsIsSentAsLeft() {
        var a = asked(.jump)
        a.recovering(look(3_000, old, nextDocument, documents: 2, words: false))
        a.recovered(.reload)
        #expect(a.end(ms: 20_000) == .init(via: .jump, bucket: ">=5s", webView: .reused, recovered: .reload, outcome: .left))
    }

    /// Nothing asked: a verdict starts nothing.
    @Test func aVerdictWithNothingAskedStartsNothing() {
        var a = ChapterArrival()
        #expect(!a.awaitsMove)
        a.recovering(look(3_000, next, nextDocument, documents: 1, words: false))
        #expect(!a.isWatching)
    }

    @Test func aChapterTheLastResortShowedSaysSo() {
        var a = asked(.jump)
        _ = a.moved(look(40, next, nil, documents: 0, words: false))
        a.recovering(look(3_000, next, nil, documents: 0, words: false))
        a.recovered(.lastResort)
        let report = a.look(look(34_000, next, nextDocument, documents: 1, words: true))
        #expect(report?.recovered == .lastResort)
        #expect(ChapterArrival.Recovered.lastResort.rawValue == "last_resort")
        #expect(ChapterArrival.Recovered.reload.rawValue == "reload")
    }

    /// A turn whose chapter stood still after its document was answered is replaced by a fresh page for the same place
    /// (gatefold#858, #880): its arrival says so, and how long the fresh page took to load, so devices can tune the
    /// waits (gatefold#861).
    @Test func aChapterReplacedSaysSoAndHowLongItsFreshPageTook() {
        var a = asked(.turn)
        _ = a.moved(look(40, next, nil, documents: 0, words: false))
        a.recovering(look(4_000, next, nextDocument, documents: 1, words: false))
        a.recovered(.loadStandby)
        #expect(a.look(look(6_000, next, nextDocument, documents: 1, words: false)) == nil,
                "reported as slow while its fresh page was still on its way")
        a.standbyLoaded(ms: 1_200)
        #expect(a.look(look(6_500, next, nextDocument, documents: 1, words: true))
                == .init(via: .turn, bucket: ">=5s", webView: .new, recovered: .loadStandby, standbyToLoaded: "<2s"))
        #expect(ChapterArrival.Recovered.loadStandby.rawValue == "load_standby")
    }

    /// A fresh page's time is only a replaced chapter's: a chapter brought another way never says one.
    @Test func aFreshPagesTimeIsKeptOnlyForAChapterReplaced() {
        var a = asked(.jump)
        _ = a.moved(look(40, next, nil, documents: 0, words: false))
        a.recovering(look(3_000, next, nil, documents: 0, words: false))
        a.recovered(.lastResort)
        a.standbyLoaded(ms: 1_200)
        #expect(a.end(ms: 20_000)?.standbyToLoaded == nil)
    }

    /// He asked again before the recovered chapter's words were seen: the slow report still says how it was recovered.
    @Test func aRecoveredChapterEndedEarlySaysSoToo() {
        var a = asked(.jump)
        _ = a.moved(look(40, next, nil, documents: 0, words: false))
        a.recovering(look(3_000, next, nil, documents: 0, words: false))
        a.recovered(.reload)
        #expect(a.end(ms: 8_000)?.recovered == .reload)
    }

    /// An arrival with no recovery says nothing of one, and a recovery marked with no chapter on its way is not kept for
    /// the next.
    @Test func anArrivalWithNoRecoverySaysNothingOfOne() {
        var a = asked(.jump)
        a.recovered(.reload)
        #expect(a.moved(look(40, next, nextDocument, documents: 1, words: true))?.recovered == nil,
                "a recovery marked before the chapter was on its way was kept")
        var b = asked(.jump)
        _ = b.moved(look(40, next, nil, documents: 0, words: false))
        #expect(b.look(look(900, next, nextDocument, documents: 1, words: true))?.recovered == nil)
    }

    // MARK: He left before it arrived

    /// The worst arrivals are the likeliest to be cut short: he closes the book, leaves the reader or the app while a
    /// chapter that never placed is still recovering. That is sent, with the time so far and that he left, never dropped,
    /// even before 5 s.
    @Test func aChapterStillRecoveringWhenHeLeavesIsSentAsLeft() {
        var a = asked(.jump)
        _ = a.moved(look(40, next, nil, documents: 0, words: false))
        a.recovering(look(3_000, next, nil, documents: 0, words: false))
        #expect(a.end(ms: 4_000) == .init(via: .jump, bucket: "<5s", webView: .new, outcome: .left))
        #expect(!a.isWatching)
    }

    @Test func aChapterHeLeftWhileItsReloadWasOnItsWaySaysHowLongHeWaited() {
        var a = asked(.jump)
        _ = a.moved(look(40, next, oldDocument, documents: 2, words: false))
        a.recovering(look(3_000, next, nil, documents: 0, words: false))
        _ = a.look(look(20_000, next, oldDocument, documents: 2, words: false))
        #expect(a.end(ms: 21_000) == .init(via: .jump, bucket: ">=5s", webView: .reused, outcome: .left))
    }

    @Test func theOutcomesAreNamedForTheirReports() {
        #expect(ChapterArrival.Outcome.arrived.rawValue == "arrived")
        #expect(ChapterArrival.Outcome.waiting.rawValue == "waiting")
        #expect(ChapterArrival.Outcome.left.rawValue == "left")
    }

    /// One arrival is sent once. One sent as `waiting` at 5 s is done: its words showing later, his leaving, or his next
    /// ask send nothing more for it, so counts of arrivals and of slow ones never double up. (Its bucket was already the
    /// last, >=5s; only whether it came at last goes unsaid.)
    @Test func anArrivalSentAsWaitingIsNeverSentAgain() {
        var a = asked(.jump)
        _ = a.moved(look(30, next, nil, documents: 0, words: false))
        #expect(a.look(look(5_010, next, nil, documents: 0, words: false))?.outcome == .waiting)
        #expect(a.look(look(9_000, next, nextDocument, documents: 1, words: true)) == nil, "its words were sent again as arrived")
        #expect(a.end(ms: 12_000) == nil, "it was sent again as left")
        #expect(a.ask(.turn, look: look(13_000, next, nextDocument, documents: 1, words: true)) == nil, "its next ask sent it again")
    }

    /// Nor is one sent as arrived or left sent again.
    @Test func anArrivalSentAsArrivedOrLeftIsNeverSentAgain() {
        var a = asked(.jump)
        _ = a.moved(look(30, next, nil, documents: 0, words: false))
        #expect(a.look(look(800, next, nextDocument, documents: 1, words: true))?.outcome == .arrived)
        #expect(a.end(ms: 9_000) == nil)
        var b = asked(.jump)
        _ = b.moved(look(30, next, nil, documents: 0, words: false))
        b.recovering(look(3_000, next, nil, documents: 0, words: false))
        #expect(b.end(ms: 4_000)?.outcome == .left)
        #expect(b.look(look(4_500, next, nextDocument, documents: 1, words: true)) == nil)
        #expect(b.end(ms: 9_000) == nil)
    }

    /// A jump's move can run on long after its page has changed: a Cloud place's landing goes, settles, then puts his
    /// words on top of the left page and records them. Timed from his ask to the move's end, main's App run 46568767335
    /// (ipad-place-late) said 28196 ms for a landing whose words were on screen at 15.8 s. Looked at while the move
    /// runs, the jump is timed to its words.
    @Test func aJumpWhosePageChangesWhileItsMoveRunsIsTimedToItsWords() {
        var a = asked(.jump)
        let asking = look(400, old, oldDocument, documents: 1, words: true)
        #expect(!a.leftAsked(asking), "the page he asked from is not the jump's")
        #expect(a.awaitsMove, "a look at the page he asked from ended the jump")
        let loaded = look(3000, old, nextDocument, documents: 2, words: false)
        #expect(a.leftAsked(loaded), "the jump's own document in view is not seen while its move runs")
        #expect(a.moved(loaded) == nil)
        #expect(!a.awaitsMove)
        #expect(a.look(look(4200, old, nextDocument, documents: 2, words: true)) == .init(via: .jump, bucket: "<5s", webView: .reused))
        // The move's end comes later, and counts nothing more.
        #expect(!a.awaitsMove)
        #expect(a.moved(look(28_196, old, nextDocument, documents: 2, words: true)) == nil)
    }

    /// Nothing asked, or the move already seen: there is no move to wait for.
    @Test func onlyAnAskedJumpAwaitsItsMove() {
        var a = ChapterArrival()
        #expect(!a.awaitsMove)
        #expect(!a.leftAsked(look(10, next, nextDocument, documents: 1, words: true)))
        _ = a.ask(.jump, look: look(0, old, oldDocument, documents: 1, words: true))
        #expect(a.awaitsMove)
        _ = a.moved(look(50, next, nil, documents: 0, words: false))
        #expect(!a.leftAsked(look(60, next, nextDocument, documents: 1, words: false)), "a move seen twice")
    }
}

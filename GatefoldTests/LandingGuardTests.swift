import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose place the test sets, the way a reopen's page slipped in gatefold#780: put back on his spread, then
/// on its chapter file's first spread a moment later. A jump lands at once. Counted in reads, never seconds.
@MainActor
final class SlipPage: ReaderPage {
    var currentLocation: Locator?
    var isTurning = false
    weak var model: ReaderModel?
    /// Every place the page was sent to, in order.
    private(set) var sent: [Locator] = []
    /// Reads of the page's own range.
    private(set) var reads = 0
    /// Called before each read with its number, so a test can move the page between looks.
    var beforeRead: (@MainActor (Int) -> Void)?
    /// Pictures held over the page while it was moved, and how each went.
    private(set) var picturesHeld = 0
    private(set) var picturesReleased: [Bool] = []

    init(at start: Locator) { currentLocation = start }

    /// Called as the page is sent somewhere, before it moves.
    var onGo: (@MainActor () -> Void)?

    @discardableResult func go(to locator: Locator) async -> Bool {
        onGo?()
        sent.append(locator)
        currentLocation = locator
        return true
    }

    func go(to link: ReadiumShared.Link) async {}

    func slip(toProgression p: Double) { currentLocation = currentLocation?.copy(locations: { $0.progression = p }, text: { $0 = Locator.Text() }) }

    /// Where the screen shows, when it differs from the place Readium names (`currentLocation`): a slip Readium never
    /// reports. Nil: the screen shows what Readium names.
    var screenAt: Double?

    private func range() -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        // A spread of a 31-spread file, as on CI's iPad: his spread 0.19355..0.22581 holds his place 0.20968.
        let spread = 1.0 / 31
        let start = ((screenAt ?? here.locations.progression ?? 0) / spread).rounded(.down) * spread
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + spread), text: "words at \(start)")
    }

    func pageRange() async -> VisibleRange? {
        reads += 1
        beforeRead?(reads)
        return answers ? range() : nil
    }

    /// A chapter still loading (Readium's spinner, a web view loading): the guard can't judge the page meanwhile.
    var isLoadingChapter = false
    /// False: the page's script never answers a read of its range, as on a starved runner.
    var answers = true

    func visibleRange() async -> VisibleRange? { range() }

    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }

    /// Set: the next read of the page's words waits for `releaseAnchorRead()`, so a test can move the page while a report
    /// is reading them.
    var holdNextAnchorRead = false
    private var heldAnchorRead: CheckedContinuation<Void, Never>?
    private var anchorReadWaiter: CheckedContinuation<Void, Never>?

    /// Returns once a held read of the words is waiting.
    func anchorReadIsHeld() async {
        guard heldAnchorRead == nil else { return }
        await withCheckedContinuation { anchorReadWaiter = $0 }
    }

    func releaseAnchorRead() {
        heldAnchorRead?.resume()
        heldAnchorRead = nil
    }

    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        if holdNextAnchorRead {
            holdNextAnchorRead = false
            await withCheckedContinuation { read in
                heldAnchorRead = read
                anchorReadWaiter?.resume()
                anchorReadWaiter = nil
            }
        }
        guard let here = range(), let at = currentLocation else { return nil }
        let text = here.text ?? ""
        return (ReadingAnchor(href: here.href, progression: here.start, text: ReaderJS.normalize(text)),
                at.copy(text: { $0 = Locator.Text(highlight: text) }))
    }

    func holdLandingPicture() -> Bool { picturesHeld += 1; return true }
    func releaseLandingPicture(landed: Bool, current: @escaping @MainActor () -> Bool) async { picturesReleased.append(landed) }
}

/// gatefold#780: a reopen on a place with no words was put back on his spread, then the page went to its chapter
/// file's first spread and stayed there, 6 spreads short (main's App run 46428376091). Whatever moves it, the page
/// is checked against his saved place once the cover lifts: off it, it is put back once, under a picture of the
/// page as it is. Never once he has moved, touched the page or begun a turn.
@MainActor @Suite(.serialized) struct LandingGuardTests {
    struct Opened {
        let model: ReaderModel
        let saved: Locator
        let page: SlipPage
        var app: AppModel? = nil
    }

    /// Opens the book on a saved place at `progression` (no words unless `words`), the page on it.
    func open(at progression: Double, words: String? = nil) async throws -> Opened {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "landing-guard-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        var saved = try #require(await ReaderSyncTests.locate(publication, progression))
        saved = saved.copy(text: { $0 = Locator.Text(highlight: words) })
        let id = ReaderSyncTests.frankenstein.fastHash
        app.library.recordPlace(bookID: id, locatorJSON: try saved.jsonString(), totalProgression: saved.locations.totalProgression ?? 0,
                                progression: saved.locations.progression ?? 0)
        let book = try #require(app.library.book(id))
        let page = SlipPage(at: saved)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        model.landingGuardLooks = 4
        model.landingGuardBeat = .milliseconds(10)
        model.landingGuardCap = .seconds(2)
        return Opened(model: model, saved: saved, page: page, app: app)
    }

    @Test func aPageThatSlippedToItsFileStartIsPutBackOnHisPlaceOnce() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "the page off his place was not put back once")
        #expect(o.page.sent.first?.href.string == o.saved.href.string)
        #expect(o.page.sent.first?.locations.progression == o.saved.locations.progression, "put back somewhere other than his place")
        #expect(o.model.landingGuardPutBacks == 1)
        #expect(o.page.picturesHeld == 1, "moved with nothing over the page")
        #expect(o.page.picturesReleased == [true])
        o.page.slip(toProgression: 0)
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "put back more than once")
    }

    /// Probe run 46475584623, round 3: the slipped page's first words were taken as his anchor as the cover lifted
    /// ("location after reflow; no anchor to keep, his words taken" at @0.00000). The put-back landed on his place, then
    /// the next report kept that anchor, and its landing check put the page back on those words, at the file's start.
    /// Words read off his place are not his: from the put-back on, his anchor is his saved place. Since PR #930 they aren't
    /// taken while the guard holds his place either; words that were (any door still open) are dropped at the put-back.
    @Test func wordsTakenFromTheSlippedPageAreNotKeptThroughThePutBack() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        #expect(await o.model.captureAnchor() == nil, "words were taken from the slipped page while the guard holds his place")
        #expect(o.model.keeper.anchor == nil)
        let (slipped, _) = try #require(await o.page.currentAnchor(), "no words on the slipped page")
        o.model.keeper.userSettled(on: slipped)
        #expect(o.model.keeper.anchor == slipped)
        var anchorAtPutBack: ReadingAnchor?
        o.page.onGo = { [model = o.model] in anchorAtPutBack = model.keeper.anchor }
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1)
        let held = try #require(anchorAtPutBack, "no anchor held as the page was put back")
        #expect(held.text != slipped.text, "the slipped page's words were still his anchor as the page was put back")
        #expect(held.href == o.saved.href.string && held.progression == o.saved.locations.progression,
                "the anchor through the put-back is not his saved place")
        #expect(o.model.keeper.anchor?.text != slipped.text, "the slipped page's words are his anchor after the put-back")
    }

    /// Build 78's red (App run 46532191695, RotationRepro:329, rounds 2 and 3): Readium named his page throughout, so the
    /// page's slip to its file's start and the put-back onto his place moved the page without changing what Readium
    /// names, and no report came of either. Everything a report refreshes stayed on the slipped page: the words the
    /// test reads, and the ribbon of a page he had bookmarked. Round 1 was green only because Readium happened to
    /// report the slip, and so the put-back too. A put-back that lands with no report since is reported as it stands.
    @Test func aPutBackReadiumNeverReportsRefreshesWhatAReportWould() async throws {
        let o = try await open(at: 0.20968)
        // Readium names his place as the restore places it, and goes on naming it through the slip and the put-back.
        await o.model.locationDidChange(o.saved)
        o.page.slip(toProgression: 0)
        // A bookmark on the slipped page, the file's start: its ribbon is up while that page shows.
        await o.model.toggleBookmark()
        #expect(o.model.isBookmarked, "no ribbon on the bookmarked slipped page to begin with")
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "the slipped page was not put back")
        #expect(!o.model.isBookmarked, "his page is back under the file start's ribbon: nothing refreshed after a put-back Readium never reported")
        #expect(o.model.location?.href.string == o.saved.href.string, "the running head and the scrubber name no page of his")
        // His place within its file, a page of the file's 31 either way (0.20968 is the book's progression, not the file's).
        let his = try #require(o.saved.locations.progression)
        #expect(o.model.location.flatMap { $0.locations.progression }.map { abs($0 - his) < 1.0 / 31 } == true,
                "the running head and the scrubber name a page other than his")
    }

    /// A put-back Readium does report is that report's to refresh: the guard gives no second one.
    @Test func aPutBackReadiumReportsIsNotReportedTwice() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        o.page.onGo = { [model = o.model, saved = o.saved] in Task { await model.locationDidChange(saved) } }
        let before = o.model.locationReports
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1)
        #expect(o.model.locationReports == before + 1, "the guard reported a put-back Readium had already reported")
    }

    /// Readium's own report of the put-back page, coming in after the guard reported it as it stands (on a starved
    /// runner it can be seconds late), is that report again. It is taken in full, but its landing check is not counted
    /// (each spends one of the open's three), and the ribbon, the running head and the place stay as they were.
    ///
    /// A report checks the landing only when it is the layout's, as one just after a reflow is: the reopen's restore has
    /// just put the page up when the guard looks. With no reflow, neither report checked one, every run, and the test
    /// proved nothing (PR run 46564307455: checks 0). The reflow's window is lengthened so a slow runner can't push the
    /// reports past it.
    @Test func readiumsLateReportOfThePageReportedAsItStandsSpendsNoLandingCheck() async throws {
        let o = try await open(at: 0.20968)
        o.model.reflowReportWindow = 600
        o.model.reflowDidBegin()
        o.model.reflowDidFinish(visible: await o.page.visibleRange())
        o.page.slip(toProgression: 0)
        await o.model.toggleBookmark()
        await o.model.guardLanding()
        #expect(!o.model.isBookmarked)
        let checks = o.model.landingChecks
        #expect(checks == 1, "the report as it stands checked no landing, so this test proves nothing about a second")
        let location = o.model.location
        await o.model.locationDidChange(try #require(o.page.currentLocation))
        #expect(o.model.landingChecks == checks, "Readium's late report of the page already reported spent a landing check")
        #expect(!o.model.isBookmarked, "the ribbon moved on Readium's late report")
        #expect(o.model.location == location, "the running head moved on Readium's late report")
        #expect(o.model.lateReportsOfThePageAsItStands == 1, "Readium's late report was not the one taken as late")
    }

    /// Readium's late report is taken in full, not dropped: a page that slid again under the place Readium names (the
    /// gatefold#780 slip, here after the put-back) has its ribbon judged again from what the screen shows.
    @Test func readiumsLateReportIsTakenInFull() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        await o.model.toggleBookmark()
        await o.model.guardLanding()
        #expect(!o.model.isBookmarked, "the report as it stands left the file start's ribbon up on his page")
        // The screen slides back to the bookmarked file start while Readium still names his page.
        o.page.screenAt = 0
        await o.model.locationDidChange(try #require(o.page.currentLocation))
        #expect(o.model.lateReportsOfThePageAsItStands == 1)
        #expect(o.model.isBookmarked, "Readium's late report was dropped: the ribbon was not judged again from the screen")
    }

    /// A reflow begun since (a rotation, a change of type) lays the page out anew: its report of the same page is the
    /// reflow's, never the report as it stands come late.
    @Test func aReportAfterAReflowIsNotTakenForTheLateOne() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        await o.model.guardLanding()
        o.model.reflowDidBegin()
        await o.model.locationDidChange(try #require(o.page.currentLocation))
        #expect(o.model.lateReportsOfThePageAsItStands == 0, "a reflow's report of the page was dropped as the late one")
    }

    /// A keyboard turn (no touch) whose report names the page it left, as Readium does while the next chapter loads, is
    /// his move: never taken for Readium's late report of the page reported as it stands. Its place is written.
    @Test func aTurnReportedOnThePageReportedAsItStandsIsHisMove() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        await o.model.guardLanding()
        let stood = try #require(o.page.currentLocation)
        let writes = o.model.placeRecords
        // The turn's own report (`turnLook`) is the next one, naming the page it left.
        o.model.userTurnedPage()
        #expect(o.page.currentLocation == stood)
        for _ in 0..<150 where o.model.placeRecords == writes { try await Task.sleep(for: .milliseconds(20)) }
        #expect(o.model.lateReportsOfThePageAsItStands == 0, "his turn's report was taken for Readium's late one")
        #expect(o.model.placeRecords > writes, "his turn's report wrote no place")
    }

    /// A jump that lands on the page reported as it stands (a footnote or a link back on that page): its report is his
    /// move's, never taken for Readium's late one. Its place is written and the way back to his own page goes down.
    @Test func aJumpReportedOnThePageReportedAsItStandsIsHisMove() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        await o.model.guardLanding()
        let stood = try #require(o.page.currentLocation)
        let writes = o.model.placeRecords
        await o.model.go(to: stood, rememberBack: true)
        await o.model.locationDidChange(stood)
        for _ in 0..<150 where o.model.placeRecords == writes { try await Task.sleep(for: .milliseconds(20)) }
        #expect(o.model.lateReportsOfThePageAsItStands == 0, "the jump's report was taken for Readium's late one")
        #expect(o.model.placeRecords > writes, "the jump's report wrote no place")
        #expect(o.model.backLocator == nil, "the way back to the page he is on stayed up")
    }

    /// His swipe in slide or scroll mode, a spread on: its touch, the page moving, and Readium's report of it, which
    /// clears the touch that brought it (`touchesSinceLocation`).
    private func swipe(_ o: Opened, to progression: Double) async {
        o.model.noteInteraction()
        o.page.slip(toProgression: progression)
        if let here = o.page.currentLocation { await o.model.locationDidChange(here) }
    }

    /// A swipe of his is Readium's own move: it raises no `hisMoves`, and its report clears its touch. Made before one of
    /// the guard's looks, the look found the page off his saved place with no touch and no move counted, and pulled
    /// the page back from under his swipe. Any step of his (`hisSteps`, which a swipe's report counts) ends the guard.
    @Test func aSwipeOfHisBeforeALookIsNeverPulledBack() async throws {
        let o = try await open(at: 0.20968)
        // Readium reports the restore's page, as on a reopen once the cover lifts.
        await o.model.locationDidChange(o.saved)
        await swipe(o, to: 0.26)
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "the guard pulled the page back from under his swipe")
    }

    /// The same swipe with no report before it: the reader has no opened place yet, so it never sets `hasMoved`.
    @Test func aSwipeOfHisAsTheFirstReportIsNeverPulledBack() async throws {
        let o = try await open(at: 0.20968)
        await swipe(o, to: 0.26)
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "the guard pulled the page back from under his first swipe")
    }

    /// The same swipe reported just after a reflow finished (a turn of the iPad inside the guard's looks): its report
    /// is taken as the reflow's, which never sets `hasMoved`. The reflow's window is lengthened so the swipe's report
    /// is the reflow's on any runner, however slow.
    @Test func aSwipeOfHisJustAfterAReflowIsNeverPulledBack() async throws {
        let o = try await open(at: 0.20968)
        o.model.reflowReportWindow = 600
        await o.model.locationDidChange(o.saved)
        o.model.reflowDidBegin()
        o.model.reflowDidFinish(visible: await o.page.visibleRange())
        await swipe(o, to: 0.26)
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "the guard pulled the page back from under his swipe after a reflow")
    }

    /// A report of the slipped page that no touch brought is the layout's, not his: the guard still puts it back.
    @Test func anUntouchedReportOfTheSlippedPageIsStillPutBack() async throws {
        let o = try await open(at: 0.20968)
        await o.model.locationDidChange(o.saved)
        o.page.slip(toProgression: 0)
        if let here = o.page.currentLocation { await o.model.locationDidChange(here) }
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "a report of the slipped page with no touch stopped the guard")
    }

    @Test func aPageThatSlipsAfterTheFirstLookIsPutBack() async throws {
        let o = try await open(at: 0.20968)
        o.page.beforeRead = { [page = o.page] read in if read == 2 { page.slip(toProgression: 0) } }
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "a slip after the cover lifted was not put back")
        #expect(o.model.landingGuardPutBacks == 1)
    }

    @Test func aPageOnHisPlaceIsLeftAlone() async throws {
        let o = try await open(at: 0.20968)
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "a page on his place was moved")
        #expect(o.page.reads == 4, "the guard stopped looking before its window ended")
        #expect(o.model.landingGuardPutBacks == 0)
    }

    @Test func aSpreadOnEitherSideCountsAsOff() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0.17)
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "a page one spread short of his place was left there")
    }

    @Test func aTurnOfHisLeavesThePageWhereHeTookIt() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        o.model.userTurnedPage()
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "the guard fought his turn")
    }

    @Test func aTouchLeavesThePageAlone() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        o.model.noteInteraction()
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "the guard moved a page he had touched")
    }

    @Test func aTurnStillAnimatingLeavesThePageAlone() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        o.page.isTurning = true
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "the guard pulled back a page he was turning")
    }

    @Test func aTouchBetweenLooksStopsTheGuard() async throws {
        let o = try await open(at: 0.20968)
        o.page.beforeRead = { [page = o.page, model = o.model] read in
            if read == 2 { model.noteInteraction(); page.slip(toProgression: 0) }
        }
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "the guard moved a page he touched after the cover lifted")
    }

    @Test func aClosedReaderNeverMoves() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        o.model.close()
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty, "a closed reader jumped")
    }

    /// A place with his words is the anchor's to hold: its reflow, settle and late looks find his words.
    @Test func aPlaceWithHisWordsIsNotGuarded() async throws {
        let o = try await open(at: 0.20968, words: "Miss Bingley, said he")
        o.page.slip(toProgression: 0)
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty)
    }

    /// gatefold#868 (App run 46612571034, RotationRepro round 1): the slipped page was forced ready on a starved runner and
    /// its chapter was still loading 9 s after the cover lifted. The guard's looks were spent while the page couldn't be
    /// judged, and it gave up without a word. It waits for a page it can judge, and puts the slip back then.
    @Test func aSlipUnderALoadLongerThanTheLooksIsStillPutBack() async throws {
        let o = try await open(at: 0.20968)
        o.page.slip(toProgression: 0)
        o.page.isLoadingChapter = true
        // Ends after many more beats than the guard's looks: 4 looks of 10 ms against a load of 300 ms.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            o.page.isLoadingChapter = false
        }
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "the guard gave up while the chapter loaded, and the slip stayed")
        #expect(o.page.sent.first?.locations.progression == o.saved.locations.progression)
    }

    /// A load that never ends within the guard's cap: at the cap the page is judged as it answers, and a slip put back.
    @Test func aLoadThatOutlastsTheCapIsJudgedAtTheCap() async throws {
        let o = try await open(at: 0.20968)
        o.model.landingGuardCap = .milliseconds(200)
        o.page.slip(toProgression: 0)
        o.page.isLoadingChapter = true
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "the slip stayed though the page answered at the cap")
    }

    /// A page that never answers by the cap can't be judged: the guard says so and leaves it.
    @Test func aPageThatNeverAnswersEndsTheGuardWithItsReason() async throws {
        let o = try await open(at: 0.20968)
        o.model.landingGuardCap = .milliseconds(200)
        o.page.slip(toProgression: 0)
        o.page.answers = false
        await o.model.guardLanding()
        #expect(o.page.sent.isEmpty)
        #expect(o.model.landingGuardGaveUp == "the page never answered", "the guard ended without saying why")
    }

    /// Main's App run 46882017676 at edb9cb46 (ipad-rotate-stalled, RotationRepro:329, round 1): a reopen on a place
    /// with no words, the restore put the page on his spread, and the page slipped to its file's start. At the cover's
    /// lift Readium already named his spread (@0.193548) while the screen showed the file's start, so the page as shown
    /// stood in for Readium's report: "location after reflow; no anchor to keep, his words taken", the file start's
    /// first words. The landing guard put the page back, and the spread then put those words back, at the file's start.
    /// A page shown off the open's place the guard holds is the guard's to put back: no stand-in, no words taken from
    /// it, and the place kept carries his spread's words, never the slipped page's.
    @Test func aStandInForAPageSlippedOffTheGuardedPlaceTakesNothingFromIt() async throws {
        let o = try await open(at: 0.20968)
        o.model.reflowReportWindow = 600
        o.model.reflowDidBegin()
        o.model.reflowDidFinish(visible: await o.page.visibleRange())
        // Readium names his place; the screen slipped to the file's start, unreported.
        o.page.screenAt = 0
        let spread = 1.0 / 31
        let slippedWords = ReaderJS.normalize("words at 0.0")
        let his = try #require(o.saved.locations.progression)
        let hisWords = ReaderJS.normalize("words at \((his / spread).rounded(.down) * spread)")
        await o.model.reportPageAsShown(o.saved, at: 0)
        #expect(o.model.keeper.anchor?.text != slippedWords, "the slipped page's words were taken as his anchor by the stand-in")
        // The guard puts the page back on his place; the screen is on it from then on.
        o.page.onGo = { [page = o.page] in page.screenAt = nil }
        await o.model.guardLanding()
        #expect(o.page.sent.count == 1, "the slipped page was not put back")
        #expect(o.model.keeper.anchor?.text == hisWords, "his anchor after the reopen is not his spread's words")
        let kept = o.app?.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        let keptAt = try #require(kept?.locations.progression, "no place kept")
        #expect(abs(keptAt - his) < spread, "the place kept is off his spread")
        #expect(kept?.text.highlight.map(ReaderJS.normalize) != slippedWords, "the place kept carries the file start's words")
    }

    /// The same slip through Readium's own report (main's App run 46882017676's fix, PR #929's proof run 46904087176,
    /// round 3): Readium's late report of the slipped page found no anchor, and its read of the words ran on after the
    /// guard's put-back began, before the guard's look. Words read then are the slipped page's, never his.
    @Test(.timeLimit(.minutes(1))) func readiumsLateReportOfAPageSlippedOffTheGuardedPlaceTakesNothingFromIt() async throws {
        let o = try await open(at: 0.20968)
        o.model.reflowReportWindow = 600
        o.model.reflowDidBegin()
        o.model.reflowDidFinish(visible: await o.page.visibleRange())
        // The page slipped to its file's start, and Readium names it there.
        o.page.slip(toProgression: 0)
        o.page.screenAt = 0
        let spread = 1.0 / 31
        let slippedWords = ReaderJS.normalize("words at 0.0")
        let his = try #require(o.saved.locations.progression)
        let hisWords = ReaderJS.normalize("words at \((his / spread).rounded(.down) * spread)")
        let slipped = try #require(o.page.currentLocation)
        // Readium's report reaches its read of the words with no anchor held, and waits there. Armed in the report's own
        // task: the reflow's end reads the words too (for the running head), in a task queued before this one.
        var takenByTheReport: String?? = nil
        let report = Task { @MainActor in
            o.page.holdNextAnchorRead = true
            await o.model.locationDidChange(slipped)
            takenByTheReport = .some(o.model.keeper.anchor?.text)
            // The put-back lands once the report is done: the guard's look finds his place.
            o.page.screenAt = nil
        }
        await o.page.anchorReadIsHeld()
        #expect(o.model.keeper.anchor == nil, "an anchor was held before the report read the words")
        // The guard's put-back begins; the report's read goes on while the screen still shows the slipped page.
        o.page.onGo = { [page = o.page] in page.releaseAnchorRead() }
        await o.model.guardLanding()
        await report.value
        let taken = try #require(takenByTheReport, "the report never finished")
        #expect(taken != slippedWords, "Readium's late report took the slipped page's words as his anchor")
        #expect(o.page.sent.count == 1, "the page was sent \(o.page.sent.count) times, not put back once")
        #expect(o.model.keeper.anchor?.text == hisWords, "his anchor after the reopen is not his spread's words")
        let kept = o.app?.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        let keptAt = try #require(kept?.locations.progression, "no place kept")
        #expect(abs(keptAt - his) < spread, "the place kept is off his spread")
        #expect(kept?.text.highlight.map(ReaderJS.normalize) != slippedWords, "the place kept carries the file start's words")
    }
}

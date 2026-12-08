import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose jumps hang, as Readium's navigator hangs on a chapter that never placed, until the test swaps a new
/// page in under them (`reloadNeverPlaced`'s swap): the hung jumps then come back, in the order the test says, onto
/// the swapped page. Jumps sent after the swap land at once.
@MainActor
final class SwappedUnderJumpsPage: ReaderPage {
    var currentLocation: Locator?
    private(set) var sent: [Locator] = []
    private var hung: [CheckedContinuation<Void, Never>] = []
    private var swapped = false
    var hanging: Int { hung.count }

    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool {
        sent.append(locator)
        guard !swapped else { currentLocation = locator; return true }
        await withCheckedContinuation { hung.append($0) }
        return false
    }
    func go(to link: ReadiumShared.Link) async {}

    /// A new page at `place` takes the old one's place; the jumps hung on the old one stay hung until `comeBack`.
    /// `naming`: what Readium's new navigator names first, when that isn't `place` (gatefold#947: its file's start).
    func swap(to place: Locator, naming: Locator? = nil) {
        swapped = true
        currentLocation = naming ?? place
    }

    /// Readium's report catches up with the page the swap put up: the start of the page that holds his place.
    func settle(at shown: Locator) { currentLocation = shown }

    /// The jump hung `index`th comes back, as the old page's go returns once the old page is taken down.
    func comeBack(_ index: Int) { hung[index].resume() }

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: "words on the page")
    }
    func pageRange() async -> VisibleRange? { await visibleRange() }
    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: "words on the page"), here)
    }
}

/// His jump into a chapter hangs, he jumps again to a place in the same chapter, and a reload swaps in a page at his
/// newer place (`reloadNeverPlaced`). The overtaken jump's late answer never moves the page: main run 46775851771's
/// `LastResortHostTests.aNewerJumpToAPlaceInTheSameFileLandsThereNotOnTheAnchoredReload` came back to the book's start.
/// Either jump may come back first, so both orders are tried.
@MainActor @Suite(.serialized) struct OvertakenJumpTests {
    /// Which jump comes back when: `newerBeforeSwap`, the newer one's send given up before the swap (the reload it
    /// waited on was another's, dropped), as on main run 46775851771.
    /// `newerFirstOnItsPageStart`: as `newerFirst`, as in gatefold#947: the swapped page's navigator names its file's
    /// start when the newer jump comes back, then the start of the page that holds his place, short of it.
    enum Order { case overtakenFirst, newerFirst, newerBeforeSwap, newerFirstOnItsPageStart }

    private func jumpTwiceAndSwap(_ order: Order) async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "overtaken-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let start = Locator(href: try #require(AnyURL(string: publication.readingOrder[0].url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0, totalProgression: 0))
        let chapter = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let first = Locator(href: chapter, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.3))
        let newer = Locator(href: chapter, mediaType: .xhtml, locations: .init(progression: 0.8, totalProgression: 0.34))
        let page = SwappedUnderJumpsPage(at: start)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        defer { model.close() }
        // The veils' limits on a clock the test moves past them, not 7 s of real waiting (run 47995155956: 7.9 s a test).
        let veils = DeadlineClock()
        model.veilClock = { veils.now }
        await model.load()
        await model.locationDidChange(start)

        let overtaken = Task { await model.go(to: first, rememberBack: true) }
        for _ in 0..<100 where page.hanging < 1 { try await Task.sleep(for: .milliseconds(20)) }
        try #require(page.hanging == 1, "the first jump reached the page")
        let jump = Task { await model.go(to: newer, rememberBack: true) }
        for _ in 0..<100 where page.hanging < 2 { try await Task.sleep(for: .milliseconds(20)) }
        try #require(page.hanging == 2, "the newer jump reached the page")
        // Past both veils' limits, as on CI, where the reload came 15 s after the first jump. Each veil lets go at its
        // next beat (200 ms).
        veils.skip(JumpLanding.veilLimit)
        for _ in 0..<100 where model.jumpsPastTheVeil < 2 { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.jumpsPastTheVeil == 2, "both jumps' veils let go once their limit passed on the clock")

        if order == .newerBeforeSwap { page.comeBack(1); await jump.value }
        let fileStart = Locator(href: chapter, mediaType: .xhtml, locations: .init(progression: 0, totalProgression: 0.27))
        // The start of the page that holds his place, short of it (gatefold#947's 0.78846 for 0.8).
        let pageStart = Locator(href: chapter, mediaType: .xhtml, locations: .init(progression: 0.788, totalProgression: 0.34))
        page.swap(to: newer, naming: order == .newerFirstOnItsPageStart ? fileStart : nil)
        // As `reloadNeverPlaced` tells the model once its page is swapped in.
        model.landedBySwap(at: newer)
        // The swapped page names its file's start first, as Readium's new navigator did.
        await model.locationDidChange(fileStart)
        let sentBefore = page.sent.count
        let putBackBefore = model.jumpsPutBack
        switch order {
        case .overtakenFirst:
            page.comeBack(0); await overtaken.value
            page.comeBack(1); await jump.value
        case .newerFirst:
            page.comeBack(1); await jump.value
            page.comeBack(0); await overtaken.value
        case .newerFirstOnItsPageStart:
            page.comeBack(1); await jump.value
            page.settle(at: pageStart)
            await model.locationDidChange(pageStart)
            page.comeBack(0); await overtaken.value
        case .newerBeforeSwap:
            page.comeBack(0); await overtaken.value
        }
        try await Task.sleep(for: .milliseconds(500))

        let stray = page.sent.dropFirst(sentBefore).filter { $0.locations.progression != newer.locations.progression }
        #expect(stray.isEmpty, "a jump overtaken by his newer one moved the page: \(stray.map { "\($0.href.string) @\($0.locations.progression ?? -1)" })")
        // On the page that holds 0.8 into the chapter: the page it starts may be short of it.
        let shown = await page.visibleRange()
        #expect(shown?.contains(ReadingAnchor(href: chapter.string, progression: 0.8, text: nil)) == true,
                "he didn't stay on the page 0.8 into the chapter he jumped to: \(page.currentLocation.map { "\($0.href.string) @\($0.locations.progression ?? -1)" } ?? "nowhere")")
        // His newer jump had landed when the overtaken one came back: nothing to put back. Sent again, the page went to the
        // book's start in gatefold#947.
        #expect(model.jumpsPutBack == putBackBefore, "the overtaken jump's late arrival put the page back \(model.jumpsPutBack - putBackBefore) times over his landing")
    }

    @Test(.timeLimit(.minutes(1))) func theOvertakenJumpBackFirstNeverMovesThePage() async throws {
        try await jumpTwiceAndSwap(.overtakenFirst)
    }

    @Test(.timeLimit(.minutes(1))) func theOvertakenJumpBackLastNeverMovesThePage() async throws {
        try await jumpTwiceAndSwap(.newerFirst)
    }

    /// The swapped page settles on the start of the page that holds his place, short of the place itself, and the
    /// overtaken jump comes back after his newer one. It is still his landing: nothing is put back (gatefold#947, where
    /// the put-back left him at the book's start).
    @Test(.timeLimit(.minutes(1))) func theOvertakenJumpBackLastLeavesThePageThatHoldsHisPlace() async throws {
        try await jumpTwiceAndSwap(.newerFirstOnItsPageStart)
    }

    /// The newer jump's send gave up before the swap, so the page it then stood on (the book's start) read as its
    /// landing; the swap that brought its place must count as its landing instead.
    @Test(.timeLimit(.minutes(1))) func aNewerJumpLandedByTheSwapIsWhereTheOvertakenOneLeavesThePage() async throws {
        try await jumpTwiceAndSwap(.newerBeforeSwap)
    }
}

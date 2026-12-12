import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose late look can leave his words off the screen: the put-back judged from the page's script, and the
/// screen not on it.
@MainActor
final class LateLookPage: ReaderPage {
    var currentLocation: Locator?
    var words: String
    /// What the late look (`keepWordsOnPage`) leaves on screen: other words, as main run 46780060763's iPad did.
    var lookLeaves: String?
    /// What each ask to put his words on screen (`wordsOnScreen`) leaves, in order; the last one repeats.
    var screenLeaves: [String] = []
    private(set) var screenAsks = 0

    init(at location: Locator, words: String) {
        currentLocation = location
        self.words = words
    }

    @discardableResult func go(to locator: Locator) async -> Bool { currentLocation = locator; return true }
    func go(to link: ReadiumShared.Link) async {}

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words + " and on down the page")
    }

    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }

    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        let anchor = ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: ReaderJS.normalize(words))
        return (anchor, here.copy(text: { $0 = Locator.Text(highlight: self.words) }))
    }

    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        guard let lookLeaves else { return nil }
        words = lookLeaves
        return await visibleRange()
    }

    func wordsOnScreen(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        screenAsks += 1
        if let next = screenLeaves.first {
            words = next
            if screenLeaves.count > 1 { screenLeaves.removeFirst() }
        }
        return await visibleRange()
    }
}

/// Main run 46780060763, ipad-rotate-midturn :297: turned on its side, the late look put his words back "on the left
/// page" as the page's script judged it, the check a millisecond later found them gone (the spread before his), and
/// the reflow's cover lifted on that spread. The late look ends on the screen now: his words on the spread the scroll
/// view shows, put back again until they are, for at most `wordsOnScreenCap`, then the cover lifts and says why.
@MainActor @Suite(.serialized) struct LateLookOnScreenTests {
    static let hisWords = "these are the words at the top of the page he is reading now"
    static let beforeWords = "the words that start the spread before his in the new columns"

    static func open() async throws -> (model: ReaderModel, page: LateLookPage, anchor: ReadingAnchor) {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "late-look-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = publication.readingOrder[10].url().string
        let start = Locator(href: try #require(AnyURL(string: href)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.30))
        let page = LateLookPage(at: start, words: hisWords)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        try await Task.sleep(for: .milliseconds(300))
        let anchor = try #require(model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(hisWords), "his words were read")
        return (model, page, anchor)
    }

    /// A reflow whose restore found his words, then whose new columns landed late.
    static func rotate(_ model: ReaderModel, page: LateLookPage) async -> Bool {
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        let placed = await page.visibleRange()
        return await model.finishRestore(visible: placed) { true }
    }

    @Test func aLateLookThatLeavesHisWordsOffTheScreenPutsThemBackBeforeTheCoverLifts() async throws {
        let (model, page, anchor) = try await Self.open()
        page.lookLeaves = Self.beforeWords
        page.screenLeaves = [Self.beforeWords, Self.hisWords]
        let finished = await Self.rotate(model, page: page)
        #expect(finished, "the restore didn't finish")
        #expect(page.screenAsks == 2, "his words were put on screen \(page.screenAsks) times, not until they were there (2)")
        #expect(model.anchorCheck.hasPrefix("anchor-visible "), "the cover lifted on \(model.anchorCheck), not his words")
        #expect(model.wordsOnScreenGaveUp.isEmpty, "the look gave up: \(model.wordsOnScreenGaveUp)")
        #expect(model.keeper.anchor == anchor, "his words stayed his place")
        model.close()
    }

    @Test func aLateLookThatFindsHisWordsChecksTheScreenOnce() async throws {
        let (model, page, _) = try await Self.open()
        page.lookLeaves = Self.hisWords
        let finished = await Self.rotate(model, page: page)
        #expect(finished, "the restore didn't finish")
        #expect(page.screenAsks == 1, "the screen was asked \(page.screenAsks) times for words already on it, not once")
        #expect(model.anchorCheck.hasPrefix("anchor-visible "), "the check read \(model.anchorCheck)")
        model.close()
    }

    @Test(.timeLimit(.minutes(2))) func aLateLookThatNeverFindsHisWordsLetsTheCoverLiftAtTheCapAndSaysWhy() async throws {
        let (model, page, anchor) = try await Self.open()
        model.wordsOnScreenCap = .milliseconds(600)
        page.lookLeaves = Self.beforeWords
        page.screenLeaves = [Self.beforeWords]
        // His words never come, so the cap is the look's only way out: finishing at all is lifting at the cap, and the
        // test's limit guards a hang. A fixed 3 s bar on how soon raced a busy runner.
        let finished = await Self.rotate(model, page: page)
        #expect(finished, "the restore didn't finish")
        #expect(page.screenAsks >= 2, "his words were put on screen only \(page.screenAsks) times before the cap")
        #expect(!model.wordsOnScreenGaveUp.isEmpty, "the cover lifted without his words and said nothing")
        #expect(model.keeper.anchor == anchor, "the spread before his became his place")
        model.close()
    }
}

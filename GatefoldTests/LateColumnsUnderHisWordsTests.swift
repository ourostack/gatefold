import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose layout can change under it at the same scroll offset, as late columns do: the scroll view's width
/// changes, the screen stays where it was, and the words on it are the next page's.
@MainActor
final class RelaidPage: ReaderPage {
    var currentLocation: Locator?
    var words: String
    /// The scroll view's width now (`screenNow`).
    var width: Double = 50912
    /// The scroll view's offset now (`screenNow`).
    var offset: Double = 8256
    /// Each look that put his words back (`keepWordsOnPage`): whether it may place them as a restore would.
    private(set) var putBacks: [Bool] = []
    /// What a put-back leaves on screen, and where.
    var putBackLeaves: (words: String, at: Locator)?

    init(at location: Locator, words: String) {
        currentLocation = location
        self.words = words
    }

    @discardableResult func go(to locator: Locator) async -> Bool { currentLocation = locator; return true }
    func go(to link: ReadiumShared.Link) async {}

    /// The scroll view's new width hasn't been found to be the page's yet: `screenNow` can't be read (gatefold#1097's
    /// guard), while the scroll view as it is (`screenAsItIs`) already has it.
    var sizePending = false

    func screenNow() -> ScreenNow? { sizePending ? nil : screenAsItIs() }

    func screenAsItIs() -> ScreenNow? {
        guard let here = currentLocation else { return nil }
        return ScreenNow(path: here.href.string, scrollLeft: offset, scrollWidth: width, viewportWidth: 1376)
    }

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: words + " and on down the page")
    }

    /// Where his words are in the page as it is laid out now, when that differs from the page shown (late columns).
    var hisWordsAt: Double?

    func progression(of quote: String) async -> Double? {
        if let hisWordsAt, ReaderJS.normalize(quote) == ReaderJS.normalize(LateColumnsUnderHisWordsTests.hisWords) { return hisWordsAt }
        return currentLocation?.locations.progression
    }


    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        let anchor = ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: ReaderJS.normalize(words))
        return (anchor, here.copy(text: { $0 = Locator.Text(highlight: self.words) }))
    }

    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        putBacks.append(placing)
        guard let putBackLeaves else { return nil }
        words = putBackLeaves.words
        currentLocation = putBackLeaves.at
        return await visibleRange()
    }
}

/// Main's run 46820264138 at e70c37de, ipad-reviewer-controls, ReopenAfterControls :232 (job 143254641542). A catch-up
/// landed while the page was still in its old layout (50912 pt) and read his words there at 0.162162. The late columns
/// came 11 s after the tap and laid the page out again at the same offset (41280 pt), so the screen showed the next
/// page, @0.2. That report carried no move of his, and the rule for words read before the page (gatefold#143) took
/// 0.162162 as before 0.2, two progressions from two layouts, and read his anchor again from the page on screen. His
/// place became the next page's first words, and the reopen showed other words. His anchor is never read again from a
/// page laid out differently from the one his words were read on: they stay his and are put back on screen.
@MainActor @Suite(.serialized) struct LateColumnsUnderHisWordsTests {
    static let hisWords = "miss bingley however was incapable of disappointing mr darcy"
    static let nextWords = "certainly replied elizabeth there are such people but i hope"

    @Test func aPageLaidOutAgainUnderHisWordsKeepsThemAndPutsThemBack() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let next = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        // He moves to his page, and his words are read there in the old layout.
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        let anchor = try #require(model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The late columns: the same offset in a narrower layout shows the next page, and Readium reports it.
        page.putBackLeaves = (Self.hisWords, his.copy(locations: { $0.progression = 0.166667 }))
        page.width = 41280
        page.words = Self.nextWords
        page.currentLocation = next
        await model.locationDidChange(next)
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.keeper.anchor?.text == anchor.text, "his anchor was read again from the page laid out anew: \(model.keeper.anchor?.text ?? "none")")
        #expect(page.putBacks == [true], "his words were put back \(page.putBacks.count) times (placing: \(page.putBacks)), not once as a restore places them")
        model.close()
    }

    /// The late columns as the screen's guard sees them (gatefold#1097's follow-up): the scroll view's width changes, and
    /// until the page has answered that it is its length, `screenNow` reads nothing. Readium's report of the next page
    /// can come in that gap. The page was laid out again under his words all the same, at the same offset: his words
    /// stay his and are put back, as when the new width could be read.
    @Test func aPageLaidOutAgainWhoseNewWidthIsUnsizedStillKeepsHisWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-unsized-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let next = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        let anchor = try #require(model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The late columns, and Readium's report of the next page before the page has answered its new length.
        page.putBackLeaves = (Self.hisWords, his.copy(locations: { $0.progression = 0.166667 }))
        page.width = 41280
        page.sizePending = true
        page.words = Self.nextWords
        page.currentLocation = next
        await model.locationDidChange(next)
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.keeper.anchor?.text == anchor.text, "his anchor was read again from the page laid out anew while its width was unsized: \(model.keeper.anchor?.text ?? "none")")
        #expect(page.putBacks == [true], "his words were put back \(page.putBacks.count) times (placing: \(page.putBacks)), not once as a restore places them")
        model.close()
    }

    /// The scroll view as it is (`screenAsItIs`) can still have the width of the document a reused or handed-on web view
    /// held before (gatefold#1097). That width never reads as his words' page laid out again: the check compares only a
    /// screen on the document his words were read on (`laidOutSinceWordsRead`'s path check). Here Readium reports the
    /// next chapter's page at the same offset, with no move of his, and the scroll view still a one-page document's
    /// width: that is not his page laid out again, so his words are not put back over it. (A report with no move of his
    /// in another chapter keeps his words as his place, as before: `lies(_:before:)` compares places in one file only.)
    @Test func aWidthLeftFromAnotherDocumentIsNotHisPageLaidOutAgain() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-other-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let nextHref = try #require(AnyURL(string: publication.readingOrder[11].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let nextChapter = Locator(href: nextHref, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.33))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The next chapter in a web view whose scroll view still has a one-page document's width, at the same offset.
        page.putBackLeaves = (Self.hisWords, his)
        page.width = 466
        page.sizePending = true
        page.words = Self.nextWords
        page.currentLocation = nextChapter
        await model.locationDidChange(nextChapter)
        // As long as a put-back takes when the page was laid out again (`aPageLaidOutAgainUnderHisWordsKeepsThemAndPutsThemBack`).
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(page.putBacks.isEmpty, "a width from another document read as his page laid out again: his words were put back \(page.putBacks.count) times")
        model.close()
    }

    /// The other way a page is laid out again: #911's head on ipad-rotate-midturn (run 46840992142, job 143329392014,
    /// `testATurnBackIntoAChapterWhoseParagraphsComeLateLandsOnItsLastSpread` at :462). A turn back into a chapter whose
    /// paragraphs came late read his words on the page the chapter's half-laid end left on screen (19264 of 36464 pt);
    /// the chapter grew, and Readium's end hold took the page on to the chapter's real end (35776 of 37152 pt). The
    /// late-layout rule put the half-laid end's words back and left him mid-chapter. A page Readium moved is not the
    /// layout moving the page under his words: there the words are read again from the page (gatefold#143).
    @Test func aPageReadiumMovesToAGrownChaptersEndTakesItsWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-end-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let halfEnd = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.933333, totalProgression: 0.30))
        let end = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.962963, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        // His turn lands on the end the chapter has so far.
        page.width = 36464
        page.offset = 19264
        page.words = Self.hisWords
        page.currentLocation = halfEnd
        model.noteInteraction()
        await model.locationDidChange(halfEnd)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on the half-laid end")
        // The chapter grows, and Readium takes the page on to its real end.
        page.width = 37152
        page.offset = 35776
        page.words = Self.nextWords
        page.currentLocation = end
        page.putBackLeaves = (Self.hisWords, halfEnd)
        await model.locationDidChange(end)
        try await Task.sleep(for: .milliseconds(300))
        #expect(page.putBacks.isEmpty, "the page Readium moved to the chapter's end was put back \(page.putBacks.count) times to words from its half-laid end")
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.nextWords), "his words stayed those read on the half-laid end: \(model.keeper.anchor?.text ?? "none")")
        model.close()
    }

    /// The rule's limit, kept in view: nothing tells the reader that Readium moved the page (its end hold's moves and
    /// its navigation reports reach the host as plain location reports), so a page Readium moved is told from the
    /// layout by its scroll offset alone. A move of Readium's that happens to leave the offset where it was, the width
    /// having changed, reads as the layout's: his words are kept and put back, as after late columns.
    @Test func aMoveOfReadiumsThatLeavesTheOffsetWhereItWasReadsAsTheLayouts() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-same-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.5, totalProgression: 0.30))
        let moved = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.6, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.width = 20640
        page.offset = 10320
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The chapter grows to 17200 pt and Readium moves the page on: by chance its new place is 10320 pt in again.
        page.width = 17200
        page.offset = 10320
        page.words = Self.nextWords
        page.currentLocation = moved
        page.putBackLeaves = (Self.hisWords, his)
        await model.locationDidChange(moved)
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "read as the layout's, his words stay his anchor")
        #expect(page.putBacks == [true], "read as the layout's, his words are put back once (\(page.putBacks))")
        model.close()
    }

    /// Back after a late layout (#911's third comparison across layouts, `lagsBehindThePage`): a jump he makes while
    /// the late columns still show the next page, before his words are put back, remembers his words, not the page the
    /// new layout happened to leave on screen. His words are his place; that page was never his.
    @Test func aJumpAfterALateLayoutRemembersHisWordsForBack() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "relaid-back-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.162162, totalProgression: 0.30))
        let next = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.2, totalProgression: 0.302))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // The late columns show the next page, and the put-back hasn't moved the page yet when he jumps. In the new
        // layout his words are on the spread before, at 0.166667.
        page.width = 41280
        page.hisWordsAt = 0.166667
        page.words = Self.nextWords
        page.currentLocation = next
        await model.locationDidChange(next)
        _ = await model.go(toProgression: 0.7, rememberBack: true)
        let back = try #require(model.backLocator, "the jump left no way back")
        #expect(back.href == his.href && abs((back.locations.progression ?? -1) - 0.166667) < 0.001,
                "Back goes to \(back.locations.progression ?? -1), not his words where the new layout has them (0.166667)")
        model.close()
    }
}

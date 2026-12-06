import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// gatefold#1079: main run 47602411844 at e8ef39e0, "Unfold at 0.31 / Place" (job 145949887986). An early unfold's
/// restore ended with the page one spread past his words, and its check said so: "reflow check (restore): anchor-lost".
/// Two seconds later Readium reported that page with no move of his behind it, and the rule for words read before the
/// page (gatefold#143) read his anchor again from it: "location without a move; his words were before this page,
/// anchor taken again at @0.16667". His place became the spread after his words. His place changes only on his own
/// move or on a restore that confirmed his words are on screen: a report with no move after a reflow that lost his
/// words keeps them and puts them back.
@MainActor @Suite(.serialized) struct UnfoldKeepsHisPlaceTests {
    static let hisWords = "it was on a dreary night of november that i beheld the accomplishment"
    static let nextWords = "the rain pattered dismally against the panes and my candle was nearly burnt out"

    @Test func aReportWithNoMoveAfterAReflowLostHisWordsKeepsThemAndPutsThemBack() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "unfold-place-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.144928, totalProgression: 0.3096))
        let ahead = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.166667, totalProgression: 0.31115))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        // Folded: he turns to his page, and his words are read there.
        page.width = 20000
        page.offset = 2900
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        let anchor = try #require(model.keeper.anchor)
        try #require(anchor.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        // He unfolds. The restore ends with the page a spread past his words (6657 of 39942 pt; his are at 5706).
        model.keeper.reflowWillBegin(.posture)
        model.reflowDidBegin()
        page.width = 39942
        page.offset = 6657
        page.words = Self.nextWords
        page.currentLocation = ahead
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try #require(model.anchorCheck.hasPrefix("anchor-lost"), "the reflow's check didn't lose his words (\(model.anchorCheck)); this test no longer sets up the failure")
        // Readium reports the page ahead, with no move of his, after the reflow's own reports are done.
        model.reflowReportWindow = 0
        page.putBackLeaves = (Self.hisWords, his)
        await model.locationDidChange(ahead)
        for _ in 0..<200 where page.putBacks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.keeper.anchor?.text == anchor.text, "a report with no move after the reflow lost his words took the page ahead as his place: \(model.keeper.anchor?.text ?? "none")")
        #expect(page.putBacks == [true], "his words were put back \(page.putBacks.count) times (placing: \(page.putBacks)), not once as a restore places them")
        model.close()
    }

    /// The rule's other side: once he moves himself, the page he moved to is his, lost reflow or not.
    @Test func hisOwnTurnAfterALostReflowTakesThePageHeTurnedTo() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "unfold-turn-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let href = try #require(AnyURL(string: publication.readingOrder[10].url().string))
        let start = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.05, totalProgression: 0.29))
        let his = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.144928, totalProgression: 0.3096))
        let ahead = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.166667, totalProgression: 0.31115))
        let turned = Locator(href: href, mediaType: .xhtml, locations: .init(progression: 0.19, totalProgression: 0.312))
        let page = RelaidPage(at: start, words: "the words at the start of the chapter")
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        page.width = 20000
        page.offset = 2900
        page.words = Self.hisWords
        page.currentLocation = his
        model.noteInteraction()
        await model.locationDidChange(his)
        try #require(model.keeper.anchor?.text == ReaderJS.normalize(Self.hisWords), "his words were read on his page")
        model.keeper.reflowWillBegin(.posture)
        model.reflowDidBegin()
        page.width = 39942
        page.offset = 6657
        page.words = Self.nextWords
        page.currentLocation = ahead
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        try #require(model.anchorCheck.hasPrefix("anchor-lost"), "the reflow's check didn't lose his words (\(model.anchorCheck))")
        model.reflowReportWindow = 0
        // He turns on himself.
        let turnedWords = "i saw the dull yellow eye of the creature open"
        page.offset = 7608
        page.words = turnedWords
        page.currentLocation = turned
        model.noteInteraction()
        await model.locationDidChange(turned)
        #expect(model.keeper.anchor?.text == ReaderJS.normalize(turnedWords), "his own turn after a lost reflow didn't take the page he turned to: \(model.keeper.anchor?.text ?? "none")")
        model.close()
    }
}

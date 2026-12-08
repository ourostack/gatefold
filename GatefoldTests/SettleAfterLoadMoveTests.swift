import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page as Readium loads it: laid out at its chapter's start until Readium's own move to the place it opens at,
/// which it makes after the load (`spreadDidLoad`, at least 0.2 s after it) and then shows the spread
/// (`SpreadLoadEvent.shown`). Every go the app sends is kept.
@MainActor
final class LoadMovePage: ReaderPage {
    var currentLocation: Locator?
    let his: String
    /// Readium has made its move to his place and shown the spread.
    var shown = false
    /// False: Readium never shows the spread.
    var willShow = true
    private(set) var sent: [Locator] = []

    init(at place: Locator, his: String) {
        currentLocation = place
        self.his = his
    }

    @discardableResult func go(to locator: Locator) async -> Bool {
        sent.append(locator)
        return true
    }

    func go(to link: ReadiumShared.Link) async {}

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let at = here.locations.progression ?? 0
        return shown
            ? VisibleRange(href: here.href.string, start: at, end: min(1, at + 0.03), text: his + " and on down the page")
            : VisibleRange(href: here.href.string, start: 0, end: 0.03, text: "the chapter's first words, pages before his")
    }

    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }

    func currentAnchor() async -> (ReadingAnchor, Locator)? { nil }

    func untilSpreadShown(within limit: Duration) async -> Bool {
        let ends = ContinuousClock.now.advanced(by: limit)
        while !shown, ContinuousClock.now < ends { try? await Task.sleep(for: .milliseconds(10)) }
        return shown
    }
}

/// Main run 47944536245 (job 147073760599, ReviewerChecksUITests.swift:407): Pride and Prejudice, closed and opened
/// again behind the shelf, came up a page short of his place. Its settle read the page 295 ms after it began, 161 ms
/// after the web view loaded and before Readium's own move to his place; it found the chapter's start, sent its own go
/// (to 3600 pt), Readium's move followed 44 ms later, and the page stayed at 0.114 of the chapter, not his 0.171. An
/// open's settle reads the page only once Readium has shown it, after its own move, so it sends nothing then.
@MainActor @Suite(.serialized) struct SettleAfterLoadMoveTests {
    static let his = "it is a truth universally acknowledged that a single man in possession"

    func open(showsAfter: Duration?) async throws -> (model: ReaderModel, page: LoadMovePage) {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "settle-move-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let located = await ReaderSyncTests.locate(publication, 0.2)
        var saved = try #require(located)
        saved = saved.copy(text: { $0 = Locator.Text(highlight: Self.his) })
        let id = ReaderSyncTests.frankenstein.fastHash
        app.library.recordPlace(bookID: id, locatorJSON: try saved.jsonString(), totalProgression: saved.locations.totalProgression ?? 0,
                                progression: saved.locations.progression ?? 0)
        let book = try #require(app.library.book(id))
        let page = LoadMovePage(at: saved, his: Self.his)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        if let showsAfter {
            // Readium's move to his place, and its show, come later than the settle's first read (250 ms).
            Task { @MainActor in
                try? await Task.sleep(for: showsAfter)
                page.shown = true
            }
        }
        return (model, page)
    }

    @Test func anOpensSettleSendsNoGoBeforeReadiumHasMovedThePageToHisPlace() async throws {
        let (model, page) = try await open(showsAfter: .milliseconds(600))
        await model.load()
        let sent = page.sent.count
        #expect(sent == 0, "the settle sent \(sent) gos before Readium's own move to his place")
    }
}

/// The wait has a bound: a spread Readium never shows is still read, and its settle still goes to his words.
@MainActor @Suite(.serialized) struct SettleNeverShownTests {
    @Test func aSpreadNeverShownIsStillSettledOnceTheBoundHasPassed() async throws {
        let (model, page) = try await SettleAfterLoadMoveTests().open(showsAfter: nil)
        model.settleShownBound = .milliseconds(300)
        await model.load()
        let sent = page.sent.count
        #expect(sent > 0, "a spread never shown was never settled")
    }
}

import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose chapter reads short until its layout has what it is laid out from (`ReaderPage.layoutSettled`): a web
/// view measured before its stylesheets or fonts came reads fewer columns, however many times it is looked at.
@MainActor
final class LateLayoutPage: ReaderPage {
    var currentLocation: Locator?
    static let shortColumns = 10
    static let laidOutColumns = 14
    private(set) var settled = false
    private(set) var settleAsks = 0

    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool { currentLocation = locator; return true }
    func go(to link: ReadiumShared.Link) async {}
    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.014), text: "words on the page")
    }
    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: "words"), here)
    }
    func countPages(_ hrefs: [String], record: @escaping @MainActor (String, Int) -> Void, finished: @escaping @MainActor () -> Void) {}
    func stopCounting() {}
    func screenGeometry() async -> (href: String, geometry: ScreenPageGeometry)? {
        guard let here = currentLocation else { return nil }
        let columns = settled ? Self.laidOutColumns : Self.shortColumns
        return (here.href.string, ScreenPageGeometry(scrollWidth: Double(columns) * 400, scrollLeft: 0, viewportWidth: 400,
                                                     columnsPerScreen: 1))
    }
    func layoutSettled(within limit: Duration) async -> Bool {
        settleAsks += 1
        settled = true
        return true
    }
}

/// The chapter in view is counted from its layout once that layout has its load, its stylesheets and its fonts
/// (`ReaderJS.layoutSettled`), not from two looks 200 ms apart: a page still waiting on its stylesheet reads short at
/// both looks, and the short count was kept for that layout.
@MainActor @Suite(.serialized) struct ChapterCountWaitsForLayoutTests {
    @Test func theChapterInViewIsCountedFromItsSettledLayout() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "count-settle-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let opening = Locator(href: try #require(AnyURL(string: publication.readingOrder[11].url().string)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0.33))
        let page = LateLayoutPage(at: opening)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(opening)
        await model.refreshScreenNumbers()
        let href = opening.href.string
        let counted = model.screenPages?.pages(of: href)
        #expect(counted == LateLayoutPage.laidOutColumns,
                "the chapter in view counted \(counted.map(String.init) ?? "nil") pages, its settled layout \(LateLayoutPage.laidOutColumns), asked to settle \(page.settleAsks) times")
    }
}

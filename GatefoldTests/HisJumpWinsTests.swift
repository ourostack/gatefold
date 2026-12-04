import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page that takes every go at once and keeps the order they came in.
@MainActor
final class SentGoesPage: ReaderPage {
    var currentLocation: Locator?
    private(set) var sent: [String] = []

    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool {
        sent.append("\(locator.href.string)@\(locator.locations.totalProgression ?? -1)")
        currentLocation = locator
        return true
    }
    func go(to link: ReadiumShared.Link) async {
        sent.append(link.url().string)
        currentLocation = Locator(href: link.url(), mediaType: .xhtml, locations: .init(progression: 0))
    }

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: "words on the page")
    }
    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: "words on the page"), here)
    }
}

/// His newest move wins: a jump of his, or our own work, begun before it never moves the page after it.
@MainActor @Suite(.serialized) struct HisJumpWinsTests {
    private struct Open {
        let model: ReaderModel
        let page: SentGoesPage
        let publication: Publication
    }

    private func open() async throws -> Open {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "his-jump-wins-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let start = Locator(href: try #require(AnyURL(string: publication.readingOrder[10].url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.30))
        let page = SentGoesPage(at: start)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        return Open(model: model, page: page, publication: publication)
    }

    /// Two scrubs made back to back: the first is still finding its place in the book when the second begins, so
    /// only the second is sent. Before, the first was sent after it and landed last.
    @Test func anOlderScrubStillOnItsWayIsNeverSentAfterANewerOne() async throws {
        let o = try await open()
        let older = Task { await o.model.go(toProgression: 0.2, rememberBack: true) }
        let newer = Task { await o.model.go(toProgression: 0.8, rememberBack: true) }
        _ = await (older.value, newer.value)
        nonisolated(unsafe) let publication = o.publication
        let located = await publication.locate(progression: 0.8)
        let newest = try #require(located)
        #expect(o.page.sent.last?.hasPrefix(newest.href.string) == true, "the older scrub landed after the newer: \(o.page.sent)")
        #expect(o.page.sent.count == 1, "the older scrub was sent though a newer one had begun: \(o.page.sent)")
        o.model.close()
    }
}

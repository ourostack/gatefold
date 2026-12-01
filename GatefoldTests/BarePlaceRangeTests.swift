import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose own place and Readium's name for it can differ, as on CI's iPad in gatefold#780. `visibleRange` is
/// what the host's reads: its start is Readium's named place, its end the page's own end as last read. `pageRange` is
/// the page's own columns, both ends.
@MainActor
final class NamedApartPage: ReaderPage {
    var currentLocation: Locator?
    var isTurning = false
    weak var model: ReaderModel?
    /// The start of the spread the page really shows.
    var pageAt: Double
    /// The end the page's last read gave: its own end then, which may be a spread it has since left.
    var readEnd: Double
    private(set) var sent: [Locator] = []
    static let spread = 1.0 / 31

    init(named: Locator, pageAt: Double, readEnd: Double) {
        currentLocation = named
        self.pageAt = pageAt
        self.readEnd = readEnd
    }

    @discardableResult func go(to locator: Locator) async -> Bool {
        sent.append(locator)
        currentLocation = locator
        pageAt = ((locator.locations.progression ?? 0) / Self.spread).rounded(.down) * Self.spread
        readEnd = pageAt + Self.spread
        return true
    }

    func go(to link: ReadiumShared.Link) async {}

    func pageRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        return VisibleRange(href: here.href.string, start: pageAt, end: min(1, pageAt + Self.spread))
    }

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: max(start, readEnd))
    }

    func progression(of quote: String) async -> Double? { currentLocation?.locations.progression }
    func currentAnchor() async -> (ReadingAnchor, Locator)? { nil }
}

/// gatefold#780: the bare place's check read the page as Readium's named start to the page's own end. In probe run
/// 46463715090 that read was 0.00000..0.22581, seven spreads wide, from Readium naming the file's start while the page
/// was on his spread ("the open's place (no words) is on screen at 0.000000..0.225806; left there"). Such a read can't
/// tell the file's start from his spread: a page sitting at the start, with an end read while it was on his spread,
/// passes as on his place and is left there. The check reads the page's own columns, both ends.
@MainActor @Suite(.serialized) struct BarePlaceRangeTests {
    struct Opened {
        let model: ReaderModel
        let saved: Locator
        let page: NamedApartPage
    }

    func open(at progression: Double) async throws -> Opened {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "bare-range-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        // His place in its file is `progression`, as in the probe: on his spread, which the wide read 0..0.22581 covers.
        let saved = try #require(await ReaderSyncTests.locate(publication, 0.2))
            .copy(locations: { $0.progression = progression }, text: { $0 = Locator.Text() })
        let id = ReaderSyncTests.frankenstein.fastHash
        app.library.recordPlace(bookID: id, locatorJSON: try saved.jsonString(), totalProgression: saved.locations.totalProgression ?? 0,
                                progression: saved.locations.progression ?? 0)
        let book = try #require(app.library.book(id))
        // Readium names the file's start; the page sits there too, but its end was read while it was on his spread.
        let fileStart = saved.copy(locations: { $0.progression = 0 })
        let page = NamedApartPage(named: fileStart, pageAt: 0, readEnd: 0.22581)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        page.model = model
        return Opened(model: model, saved: saved, page: page)
    }

    @Test func aPageAtItsFileStartWithAWideReadIsPutBackUnderTheCover() async throws {
        let o = try await open(at: 0.20968)
        let p = try #require(o.saved.locations.progression)
        o.model.putBackBarePlaceUnderCover()
        for _ in 0..<100 where o.page.sent.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(o.page.sent.contains { $0.locations.progression == p },
                "a page at its file's start, read from Readium's start to an end it had left, was judged on his place")
    }

    @Test func aPageOnHisSpreadIsLeftThereThoughReadiumNamesTheStart() async throws {
        let o = try await open(at: 0.20968)
        o.page.pageAt = 0.19355
        o.model.putBackBarePlaceUnderCover()
        try await Task.sleep(for: .milliseconds(400))
        #expect(o.page.sent.isEmpty, "a page on his spread was moved because Readium named the file's start")
    }
}

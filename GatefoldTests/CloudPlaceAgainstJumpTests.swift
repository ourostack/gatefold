import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A Cloud place and a jump made here race at the open: the newer, each by its own time, is where the book opens, and a
/// Cloud place older than the jump never pulls the page back to it (gatefold#1049). In one Screenshots pass Moby-Dick
/// opened at Chapter 46, near the fake Cloud's 0.42 (written two hours before), instead of the scene's launch jump to
/// 0.47: the app's check of the Cloud on becoming active ran while the book was opening, before the jump went, and
/// landed on the older place.
@MainActor @Suite(.serialized) struct CloudPlaceAgainstJumpTests {
    struct Opening {
        let model: ReaderModel
        let page: ScriptedPage
        let app: AppModel
        let start: Locator
        let target: Locator
        let cloudHref: String
    }

    /// Frankenstein, opened with a launch jump to 0.6, and the InkPad's place at 31%, two hours old (as the fake Cloud
    /// seeds Moby-Dick's), in another file.
    static func opening() async throws -> Opening {
        let publication = try await ReaderSyncTests.publication()
        let mapped = await ReaderSyncTests.mapper(publication)
        let mapper = try #require(mapped)
        let cloud = try await ReaderSyncTests.inkPadPlace(publication, mapper, index: 10, percent: 31,
                                                          updated: Date().addingTimeInterval(-2 * 3600))
        let goTo = 0.6
        let located = await ReaderSyncTests.locate(publication, goTo)
        let target = try #require(located)
        let cloudHref = publication.readingOrder[10].url().string
        #expect(target.href.string != cloudHref, "the jump's place is in the Cloud place's file; the test proves nothing")

        let sync = StubSync()
        var listed = ReaderSyncTests.frankenstein
        listed.position = cloud
        await sync.setLibrary(.success([listed]))
        await sync.setRemote(cloud)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "cloud-against-jump-\(UUID().uuidString)"))
        await app.library.refresh()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = await ReaderSyncTests.locate(publication, 0)
        let start = try #require(first).copy(locations: { $0.totalProgression = 0 })
        let page = ScriptedPage(at: start)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page, goTo: goTo)
        model.pageStore = ScreenPageStore(directory: URL.temporaryDirectory.appending(path: "screen-pages-\(UUID().uuidString)"))
        page.model = model
        return Opening(model: model, page: page, app: app, start: start, target: target, cloudHref: cloudHref)
    }

    /// The book opened at the launch jump's place, kept it, and offers no Cloud place behind it.
    static func openedAtTheJump(_ o: Opening) throws {
        let shown = try #require(o.page.currentLocation)
        #expect(shown.href.string == o.target.href.string,
                "the book opened in \(shown.href.string) @\(shown.locations.totalProgression ?? -1), not at the jump's \(o.target.href.string)")
        let kept = o.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
        #expect(kept?.href.string == o.target.href.string, "the place kept is \(kept?.href.string ?? "none"), not the jump's")
        #expect(o.model.suggestion == nil, "the older Cloud place, behind the jump, was offered: \(o.model.suggestion.map { $0.headline } ?? "")")
    }

    /// The Cloud's place arrives while the book opens, before the launch jump has gone: older than the jump, it isn't
    /// landed on or offered, and the book opens at the jump.
    @Test func anOlderCloudPlaceArrivingBeforeTheJumpNeverPullsThePageBack() async throws {
        let o = try await Self.opening()
        // The seam: the page reports no place until the Cloud check has run, so the open waits there, its book's pages
        // counted and its launch jump not yet gone, as the app's check on becoming active found it.
        o.page.currentLocation = nil
        let opening = Task { await o.model.load() }
        for _ in 0..<400 where o.model.chapterMap.positionCount <= 1 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(o.model.chapterMap.positionCount > 1, "the open never counted the book's pages")
        #expect(o.page.jumps.isEmpty, "a jump went before the Cloud check; the race isn't the one in the Screenshots pass")
        await o.model.checkRemote()
        #expect(o.page.jumps.filter { $0.href.string == o.cloudHref }.isEmpty,
                "a Cloud place two hours old was landed on ahead of the launch jump made now")
        if o.page.currentLocation == nil { o.page.currentLocation = o.start }
        await opening.value
        try Self.openedAtTheJump(o)
        o.model.close()
    }

    /// The Cloud's place arrives while the launch jump is out (Readium still loading its page): older than the jump,
    /// it isn't landed on or offered.
    @Test func anOlderCloudPlaceArrivingDuringTheJumpIsNeitherLandedNorOffered() async throws {
        let o = try await Self.opening()
        o.page.holdsJumps = true
        let opening = Task { await o.model.load() }
        for _ in 0..<400 where o.page.heldJumps == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(o.page.heldJumps == 1, "the launch jump never went")
        await o.model.checkRemote()
        #expect(o.model.suggestion == nil, "the older Cloud place was offered while the launch jump was out")
        o.page.holdsJumps = false
        o.page.releaseJumps()
        await opening.value
        #expect(o.page.jumps.filter { $0.href.string == o.cloudHref }.isEmpty, "the older Cloud place was landed on")
        try Self.openedAtTheJump(o)
        o.model.close()
    }
}

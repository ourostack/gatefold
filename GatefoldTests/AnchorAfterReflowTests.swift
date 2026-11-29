import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A reflow that ends before the reader has any words to keep, and a report that arrives just after it, must
/// still give him words. Main's App run 46206398808 (ipad-place-counting, `PostureLeafUITests.testHalfOpenToFlatPlaysNoLeaf`):
/// opened in tabletop on a starved runner, the posture's reflow began before the book loaded, gave up waiting after
/// 12 s and ended with no anchor ("no-anchor 1"). The launch jump's landing arrived 0.6 s later, inside the 1.2 s in which
/// a report is taken as the restore's ("location after reflow; anchor kept"), and kept the anchor it didn't have.
/// Nothing took one after that: 3 minutes on, the reader still had no words to keep through a change of posture.
@MainActor @Suite(.serialized) struct AnchorAfterReflowTests {
    @Test func aReportJustAfterAReflowThatEndedWithNoWordsTakesHisWords() async throws {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "anchor-after-reflow-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let first = publication.readingOrder[0].url().string
        let opening = Locator(href: try #require(AnyURL(string: first)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = TwoStepJumpPage(at: opening, readsToLand: 1)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page, jumpBeat: { await Task.yield() })
        page.model = model
        // Opened in tabletop: the posture's reflow begins before the book has loaded, so the open's look at the page
        // finds a reflow moving it and takes no words.
        model.keeper.reflowWillBegin(.rotation)
        model.reflowDidBegin()
        await model.load()
        // The reflow ends (given up after its wait) with no words held.
        model.keeper.restoreDidComplete()
        model.reflowDidFinish(visible: await page.visibleRange())
        #expect(model.keeper.anchor == nil, "the open took words under the reflow; this test no longer sets up the failure")
        // A report a moment later, as the launch jump's landing was.
        await model.locationDidChange(try #require(page.currentLocation))
        // Waited on as events: the anchor may be taken in a task of its own.
        for _ in 0..<200 where model.keeper.anchor == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.keeper.anchor != nil, "a report just after a reflow that ended with no words took none (\(model.anchorCheck))")
        #expect(model.anchorCheck.hasPrefix("ready "), "the reader never said it was ready: \(model.anchorCheck)")
        model.close()
    }
}

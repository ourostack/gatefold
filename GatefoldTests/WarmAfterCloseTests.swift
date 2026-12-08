import Foundation
import Testing
@testable import Gatefold

/// The books that wait open behind the shelf, after a book closes onto it.
@MainActor struct WarmAfterCloseTests {
    static let shelf = ["pride", "moby", "frankenstein", "emma"]

    /// While the closed book zooms back onto its cover, no book opens behind the shelf: each is a reader's setup on main
    /// and a page load, and the closed book's chapter beside and the next book's each a new page process. They started
    /// 0.4 s and 2.0 to 2.4 s after the close's tap, inside the close's longest frames (414 ms at 2.18 s, 199 ms at
    /// 1.42 s; probe run 47961571131).
    @Test func noBookOpensBehindTheShelfWhileTheClosedBookZoomsBackOntoIt() {
        let leaving = RootView.warmKeys(onboarded: true, readerUp: false, opening: false, askedFor: nil, leaving: true, off: false,
                                        readingNow: Self.shelf)
        #expect(leaving.isEmpty, "books opened behind the shelf while the closed book zoomed back onto it: \(leaving)")
        let after = RootView.warmKeys(onboarded: true, readerUp: false, opening: false, askedFor: nil, leaving: false, off: false,
                                      readingNow: Self.shelf)
        #expect(after == ["pride", "moby", "frankenstein"], "once the zoom is over, Reading Now's first three open behind the shelf")
    }

    /// The next warm open waits for the one before's page, told when it is up: not a read every 100 ms.
    @Test func aWaitForTheWarmPageEndsWhenItIsUp() async throws {
        let f = try await ReaderSyncTests.make(remote: { _, _ in nil })
        f.model.warm()
        let up = await f.model.untilPageReady(bound: .seconds(60))
        #expect(up && f.model.pageReady, "the wait ended before the warm page was up")
        f.model.close()
    }

    /// A reader closed before its page is up lets its waiter go at once, with no page.
    @Test func aWaitForTheWarmPageEndsWhenItsReaderCloses() async throws {
        let f = try await ReaderSyncTests.make(remote: { _, _ in nil })
        let began = ContinuousClock.now
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            f.model.close()
        }
        let up = await f.model.untilPageReady(bound: .seconds(60))
        #expect(!up, "a closed reader's page was taken as up")
        #expect(ContinuousClock.now - began < .seconds(10), "the wait outlasted its reader's close")
    }

    /// A page that never comes up holds the next open no longer than the bound.
    @Test func aWaitForTheWarmPageEndsAtItsBound() async throws {
        let f = try await ReaderSyncTests.make(remote: { _, _ in nil })
        let began = ContinuousClock.now
        let up = await f.model.untilPageReady(bound: .milliseconds(300))
        #expect(!up, "a page never loaded was taken as up")
        #expect(ContinuousClock.now - began >= .milliseconds(300), "the wait ended before its bound")
        f.model.close()
    }

    /// A wait whose caller goes (the shelf's keys changed) ends with it.
    @Test func aWaitForTheWarmPageEndsWithItsCaller() async throws {
        let f = try await ReaderSyncTests.make(remote: { _, _ in nil })
        let waiter = Task { @MainActor in await f.model.untilPageReady(bound: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(200))
        let began = ContinuousClock.now
        waiter.cancel()
        let up = await waiter.value
        #expect(!up, "a cancelled wait said the page was up")
        #expect(ContinuousClock.now - began < .seconds(10), "the wait outlasted its caller")
        f.model.close()
    }
}

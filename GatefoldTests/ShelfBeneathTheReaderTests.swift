import Foundation
import Observation
import Testing
@testable import Gatefold

/// While a book covers the shelf, the reader's own writes about it (his place, a session begun) don't build the shelf
/// beneath again: each write of the books built the shelf's whole content, unseen, at every page load and every place
/// saved (main run 47925560180: a reopen's page load built it under the turning iPad; run 47951272886's log: a build
/// 0.3 to 0.4 s after each open settled). The writes are kept and saved at once, and the shelf is told as it is
/// uncovered, before the reader goes.
@MainActor @Suite struct ShelfBeneathTheReaderTests {
    private func shelfWithABook() async throws -> (LibraryStore, LibraryBook) {
        let root = URL.temporaryDirectory.appending(path: "shelf-beneath-\(UUID().uuidString)")
        let store = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero), root: root)
        await store.refresh()
        let book = try #require(store.books.first, "the shelf has a book")
        return (store, book)
    }

    /// Whether a change to the books is told to a view that read them, as SwiftUI's would be.
    private final class Told: @unchecked Sendable { var told = false }
    private func watch(_ store: LibraryStore) -> Told {
        let told = Told()
        withObservationTracking { _ = store.books; _ = store.readingNow } onChange: { told.told = true }
        return told
    }

    @Test func hisPlaceAndSessionWrittenUnderTheReaderBuildNoShelfUntilItIsUncovered() async throws {
        let (store, book) = try await shelfWithABook()
        store.coverShelf()
        let told = watch(store)
        let place = #"{"href":"beneath.html","locations":{"progression":0.25}}"#
        store.noteSession(book.id)
        store.recordPlace(bookID: book.id, locatorJSON: place, totalProgression: 0.25, progression: 0.25)
        let toldWhileCovered = told.told
        #expect(!toldWhileCovered, "the shelf beneath the reader was told of his own writes")
        // Kept and saved at once, whatever the shelf is told.
        let kept = store.book(book.id)
        #expect(kept?.locatorJSON == place)
        #expect(kept?.sessions == 1)
        IndexWrites.waitForWrites()
        let relaunched = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero), root: store.root)
        let saved = relaunched.book(book.id)
        #expect(saved?.locatorJSON == place, "his place was saved while the shelf was covered")
        #expect(saved?.sessions == 1, "the session was saved while the shelf was covered")

        store.uncoverShelf()
        let toldOnUncover = told.told
        #expect(toldOnUncover, "the shelf is told of the writes as it is uncovered")
    }

    @Test func theShelfInFrontIsToldAtOnce() async throws {
        let (store, book) = try await shelfWithABook()
        let told = watch(store)
        store.noteSession(book.id)
        let toldAtOnce = told.told
        #expect(toldAtOnce, "with nothing over the shelf, a write is told at once")
    }

    @Test func anUncoverWithNothingWrittenTellsNothing() async throws {
        let (store, _) = try await shelfWithABook()
        store.coverShelf()
        let told = watch(store)
        store.uncoverShelf()
        let toldForNothing = told.told
        #expect(!toldForNothing, "uncovering with nothing written built the shelf for nothing")
    }
}

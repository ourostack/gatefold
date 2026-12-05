import Foundation
import Testing
@testable import Gatefold

/// The shelf's index holds his reading place, and is written off main (`IndexWrites`). A place written as he leaves
/// must reach the disk before the app can be ended: on CI the leave's write was made, the app was quit about 3 s later,
/// and the relaunch opened on the page he turned from (main run 47534039965, QuickLeaveUITests:130, gatefold#1050).
@MainActor @Suite struct IndexWritesTests {
    private func makeStore(root: URL) -> LibraryStore {
        LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero), root: root)
    }

    /// His place, written as he leaves with the write queue given no time, is the place the relaunch opens on.
    @Test func aPlaceWrittenAsHeLeavesIsTheRelaunchsPlace() async throws {
        let root = URL.temporaryDirectory.appending(path: "index-writes-\(UUID().uuidString)")
        let store = makeStore(root: root)
        await store.refresh()
        IndexWrites.waitForWrites()
        let book = try #require(store.books.first, "the shelf has a book")
        let place = #"{"href":"left-here.html","locations":{"progression":0.5}}"#

        store.indexWrites.hold()
        store.recordPlace(bookID: book.id, locatorJSON: place, totalProgression: 0.5, progression: 0.5)
        IndexWrites.appLeft()
        store.indexWrites.dropHeld()

        let relaunched = makeStore(root: root)
        #expect(relaunched.book(book.id)?.locatorJSON == place,
                "the relaunch opens on \(relaunched.book(book.id)?.locatorJSON ?? "no place"), not the place written as he left")
    }

    /// His place is written at `.userInitiated`, so a loaded system can't leave it waiting for seconds behind other work.
    @Test func hisPlaceIsWrittenAtUserInitiated() async throws {
        let root = URL.temporaryDirectory.appending(path: "index-writes-\(UUID().uuidString)")
        let store = makeStore(root: root)
        await store.refresh()
        IndexWrites.waitForWrites()
        let book = try #require(store.books.first, "the shelf has a book")
        let before = store.indexWrites.wroteAt.count
        store.recordPlace(bookID: book.id, locatorJSON: #"{"href":"a.html"}"#, totalProgression: 0.1, progression: 0.1)
        IndexWrites.waitForWrites()
        let qos = store.indexWrites.wroteAt.dropFirst(before)
        #expect(qos.count == 1, "one write for the place: \(qos)")
        #expect(qos.allSatisfy { $0 == .userInitiated }, "his place was written at \(qos)")
    }
}

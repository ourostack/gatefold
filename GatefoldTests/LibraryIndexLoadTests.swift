import Foundation
import Testing
@testable import Gatefold

/// The shelf's index is decoded off the main thread. Its first decode in a launch was the largest part of our own work
/// before a reopen's first frame: 14 to 17 ms of main's CPU for 8 books on CI's loaded iPad, where the same bytes
/// decoded again took 0 to 1 ms, so the cost is the launch's first use of the types, not the bytes (probe run
/// 47897037247, ipad-reviewer-rest, "app init: model > library > index decode"). A reopen needs only his book's file
/// and place before its first frame, read without waiting for the decode; everything else waits for it.
@MainActor @Suite struct LibraryIndexLoadTests {
    private func makeStore(root: URL) -> LibraryStore {
        LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero), root: root)
    }

    @Test func theIndexIsDecodedOffMainAndHisBooksRecordIsReadWithoutIt() async throws {
        let root = URL.temporaryDirectory.appending(path: "index-load-\(UUID().uuidString)")
        let store = makeStore(root: root)
        await store.refresh()
        let book = try #require(store.books.first, "the shelf has a book")
        let place = #"{"href":"left-here.html","locations":{"progression":0.5}}"#
        store.recordPlace(bookID: book.id, locatorJSON: place, totalProgression: 0.5, progression: 0.5)
        IndexWrites.waitForWrites()

        // The decode held back until his record is read, as on a library large enough that the reopen reads it first.
        let decode = DispatchSemaphore(value: 0)
        IndexLoad.holdForTest = { decode.wait() }
        let relaunched = makeStore(root: root)
        IndexLoad.holdForTest = nil
        var held = true
        defer { if held { decode.signal() } }
        let record = try #require(relaunched.record(book.id), "his book's record, read from the index")
        let other = relaunched.record("not-on-the-shelf")
        let joinedEarly = relaunched.indexJoined
        held = false
        decode.signal()
        #expect(other == nil, "only his book's record answers for his book")
        #expect(record.place == place)
        #expect(record.fileURL == nil, "a book in the Cloud has no file on the device")
        #expect(!joinedEarly, "his record was read without waiting for the whole index")
        let saved = relaunched.book(book.id)?.locatorJSON
        #expect(saved == place, "the whole index, once decoded, has his place")
        let onMain = relaunched.indexDecodedOnMain
        #expect(onMain == false, "the index was decoded off the main thread: \(String(describing: onMain))")
        let empty = relaunched.loadedEmpty
        #expect(!empty, "a shelf saved with books was not empty at launch")
    }

    @Test func aShelfWithNoIndexStartedEmpty() {
        let root = URL.temporaryDirectory.appending(path: "index-load-\(UUID().uuidString)")
        let store = makeStore(root: root)
        let empty = store.loadedEmpty
        #expect(empty)
        #expect(store.record("anything") == nil)
    }
}

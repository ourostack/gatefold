import Foundation
import GatefoldCore
import Observation
import Testing
@testable import Gatefold

@Suite struct FakeSyncServiceTests {
    @Test func signInRejectsWrongPasswordAndUnknownEmail() async throws {
        let sync = FakeSyncService(latency: .zero)
        let store = FakeSyncService.stores[0]
        await #expect(throws: CloudError.invalidCredentials) {
            _ = try await sync.signIn(email: "a@b.c", password: "wrong", store: store)
        }
        await #expect(throws: CloudError.noAccount) {
            _ = try await sync.stores(forEmail: "nobody")
        }
        let account = try await sync.signIn(email: "a@b.c", password: "hunter2", store: store)
        #expect(account.store == store)
        #expect(await sync.account == account)
    }

    @Test func libraryListsSeedsWithCoversAndDownloadsEPUBs() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let books = try await sync.library()
        #expect(books.count == FakeSyncService.seeds.count)
        let moby = try #require(books.first { $0.title == "Moby-Dick" })
        #expect(moby.coverURL != nil)
        let file = try await sync.download(moby)
        let data = try Data(contentsOf: file)
        #expect(data.prefix(2) == Data("PK".utf8))
    }

    @Test func remotePositionsAreTheInkPads() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let moby = try #require(try await sync.library().first { $0.title == "Moby-Dick" })
        let position = try #require(try await sync.remotePosition(for: moby))
        #expect(position.totalProgression == 0.42)
        #expect(position.source == .pocketBookNative)
    }

    @Test func pushedPositionsAreBroadcast() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let stream = sync.changes()
        await sync.simulateRemoteRead(bookID: "gutenberg-emma", totalProgression: 0.5)
        var it = stream.makeAsyncIterator()
        let change = await it.next()
        guard case let .remotePosition(id, p)? = change else {
            Issue.record("expected a position change, got \(String(describing: change))")
            return
        }
        #expect(id == "gutenberg-emma")
        #expect(p.totalProgression == 0.5)
    }
}

@MainActor @Suite struct LibraryStoreTests {
    private func makeStore(signedIn: Bool = true) -> (LibraryStore, URL) {
        let root = URL.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)")
        return (LibraryStore(sync: FakeSyncService(signedIn: signedIn, latency: .zero), root: root), root)
    }

    @Test func refreshMergesCloudBooksAndRemotePositions() async {
        let (store, _) = makeStore()
        await store.refresh()
        #expect(store.books.count == FakeSyncService.seeds.count)
        let moby = store.books.first { $0.title == "Moby-Dick" }
        #expect(moby?.remote?.totalProgression == 0.42)
        #expect(moby?.displayProgression == 0.42)
        #expect(store.state(of: moby!) == .cloudOnly)
    }

    /// The reader fetches the Cloud's place as a book opens. The same place again changes nothing on the shelf, so it
    /// writes nothing there: each write of `books` builds the shelf's content again, beneath the open book
    /// (ReopenPictureTurnUITests: main run 47623888326 counted 3 builds as the iPad turned, against a bar of 2).
    @Test func theCloudsPlaceFetchedAgainUnchangedWritesNothing() async throws {
        let (store, _) = makeStore()
        await store.refresh()
        let moby = try #require(store.books.first { $0.title == "Moby-Dick" })
        _ = await store.remotePosition(for: moby)
        let fetched = try #require(store.book(moby.id))
        let wrote = WroteFlag()
        withObservationTracking { _ = store.books } onChange: { wrote.value = true }
        let again = await store.remotePosition(for: fetched)
        #expect(again != nil)
        let wroteBooks = wrote.value
        #expect(!wroteBooks, "the Cloud's place fetched again, unchanged, wrote the shelf's books")
    }

    @Test func aSuccessfulRefreshStampsTheSyncAndRemembersTheInkPad() async throws {
        let (store, _) = makeStore()
        #expect(store.lastSynced == nil || store.lastSynced! <= .now)
        let before = Date.now
        await store.refresh()
        #expect(try #require(store.lastSynced) >= before)
        #expect(!store.cloudIsEmpty)
        let frankenstein = try #require(store.books.first { $0.title == "Frankenstein" })
        #expect(frankenstein.otherDevice == "e-reader")
        #expect(try #require(frankenstein.otherSince) < before, "the InkPad's own date, not the fetch time")
    }

    /// The shelf's index is written off main. After a Cloud merge, its write's fsync held main 1.0 and 1.3 s as books
    /// opened on CI (main run 47495340665, ipad-place-justify-more and ipad-taps-portrait; desk evidence jank-rank,
    /// top-2026-12-05.md).
    @Test func theShelfsIndexIsWrittenOffMain() async {
        let (store, _) = makeStore()
        await store.refresh()
        IndexWrites.waitForWrites()
        let writes = store.indexWrites.wroteOnMain
        #expect(!writes.isEmpty, "the merge saved the shelf's index")
        #expect(!writes.contains(true), "the shelf's index was written on main: \(writes)")
    }

    @Test func theShelfComesBackFromDiskBeforeAnyFetch() async throws {
        let (store, root) = makeStore()
        await store.refresh()
        let count = store.books.count
        let reopened = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .seconds(60)), root: root)
        #expect(reopened.books.count == count, "the cached shelf is there at launch, no fetch needed")
    }

    /// The covers saved by one launch come back to the next decoded, read off main, so the shelf's first draw has no
    /// JPEG to decode on main (`LibraryStore.readCovers`; `UIImage(contentsOfFile:)` read them undecoded). Until
    /// they arrive each shows its placeholder, never the typeset cover.
    @Test func coversOnDiskComeBackDecoded() async throws {
        let (store, root) = makeStore()
        await store.refresh()
        let withCovers = store.books.filter { store.cover(for: $0) != nil }
        try #require(!withCovers.isEmpty, "the fake Cloud's books have covers")
        let reopened = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .seconds(60)), root: root)
        for book in withCovers {
            #expect(!reopened.isCoverless(book), "\(book.title): its placeholder while its cover is read")
        }
        await reopened.coversRead?.value
        for book in withCovers {
            let cover = try #require(reopened.cover(for: book)?.cgImage, "\(book.title)'s cover came back")
            #expect(CoverDecode.isDisplayReady(cover), "\(book.title)'s cover is decoded, ready to draw")
            #expect(max(cover.width, cover.height) <= LibraryStore.coverPixels)
        }
    }

    @Test func downloadPutsTheBookOnDeviceAndSurvivesReload() async throws {
        let (store, root) = makeStore()
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        await store.download(emma)
        let after = try #require(store.book(emma.id))
        #expect(store.state(of: after) == .onDevice)
        #expect(FileManager.default.fileExists(atPath: store.fileURL(of: after)!.path))

        let reopened = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero), root: root)
        #expect(reopened.book(emma.id)?.isOnDevice == true)
    }

    /// gatefold#432: a launch asked for Emma, the last of the fake Cloud's books to download, and the shelf's change
    /// handler never fired for her landing, so she never opened. The root view now hears each landing from this stream.
    @Test func everyBookThatLandsIsAnnouncedTheLastOneToo() async throws {
        let (store, _) = makeStore()
        await store.refresh()
        let landings = store.landings()
        let waiting = store.books.filter { !$0.isOnDevice }
        #expect(waiting.count == FakeSyncService.seeds.count)
        for book in waiting { await store.download(book) }
        var heard: [String] = []
        for await id in landings {
            heard.append(id)
            if heard.count == waiting.count { break }
        }
        #expect(heard == waiting.map(\.id))
        #expect(heard.last == "gutenberg-emma")
    }

    // Each of these downloads a book of its own: tests run side by side, and the fake Cloud copies a book to one place.

    /// One tap on a book in the Cloud reads it (Ari, 2026-11-27): it downloads, telling the shelf how far it has
    /// got, and asks to open as it lands while the shelf is in front.
    @Test func oneTapDownloadsWithProgressAndAsksToOpen() async throws {
        let root = URL.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)")
        let store = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero, downloadTime: .milliseconds(500)), root: root)
        store.shelfInFront = { true }
        await store.refresh()
        let book = try #require(store.book("gutenberg-alice-in-wonderland"))
        store.tapToRead(book)
        #expect(store.state(of: book) == .downloading)
        var fractions: [Double] = []
        for _ in 0..<200 {
            if store.openRequest != nil { break }
            if let f = store.downloadProgress[book.id], fractions.last != f { fractions.append(f) }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.openRequest == book.id)
        #expect(fractions.contains { $0 > 0 && $0 < 1 }, "a fraction on the way: \(fractions)")
        #expect(store.downloadProgress[book.id] == nil, "nothing left over once it landed")
        #expect(!store.isReady(book))
    }

    /// Something over the shelf as it lands (the reader, a sheet): it doesn't open over it, it waits Ready.
    @Test func aBookThatLandsWhileHeIsElsewhereWaitsReady() async throws {
        let (store, _) = makeStore()
        store.shelfInFront = { true }
        await store.refresh()
        let book = try #require(store.book("gutenberg-sherlock-holmes"))
        store.tapToRead(book)
        store.leftShelf()
        // The shelf's own copy: the one in hand was taken before the download.
        func now() -> DownloadState { store.state(of: store.book(book.id) ?? book) }
        for _ in 0..<200 {
            if now() == .onDevice { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(now() == .onDevice, "landed: \(now())")
        #expect(store.openRequest == nil)
        #expect(store.isReady(book))
        store.noteOpened(try #require(store.book(book.id)))
        #expect(!store.isReady(book))
    }

    /// Stopping a download puts the book back in the Cloud at once, with no error, and nothing opens.
    @Test func stoppingADownloadPutsItBackInTheCloud() async throws {
        let root = URL.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)")
        let store = LibraryStore(sync: FakeSyncService(signedIn: true, latency: .zero, downloadTime: .seconds(30)), root: root)
        store.shelfInFront = { true }
        await store.refresh()
        let book = try #require(store.book("gutenberg-the-great-gatsby"))
        store.tapToRead(book)
        try await Task.sleep(for: .milliseconds(50))
        store.stopDownload(book)
        #expect(store.state(of: book) == .cloudOnly)
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.state(of: book) == .cloudOnly, "no failure arrives after the stop")
        #expect(store.openRequest == nil)
        #expect(store.book(book.id)?.isOnDevice == false)
        // A tap after the stop downloads it again.
        store.tapToRead(book)
        #expect(store.state(of: book) == .downloading)
        store.stopDownload(book)
    }

    @Test func recordingAPlaceMovesTheBookToReadingNow() async throws {
        let (store, _) = makeStore()
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.3, progression: 0.1)
        #expect(store.readingNow.first?.id == emma.id)
        #expect(store.book(emma.id)?.totalProgression == 0.3)
    }

    /// The InkPad left the book at 36 %; Readium counts the same words as 25 %. Landing there and
    /// reading three pages on must never shrink the shelf's bar or the Cloud's percent.
    @Test func landingOnACloudPlaceAndReadingOnNeverLowersThePercent() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let store = LibraryStore(sync: sync, root: URL.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)"))
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        let cloud = try #require(emma.cloud)
        store.landedOnCloudPlace(bookID: emma.id, cloud: 0.36, landed: 0.25)
        store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.25, progression: 0.5)
        #expect(store.book(emma.id)?.displayPercent == 36)
        var last = 36
        for page in 1...3 {
            store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.25 + Double(page) * 0.002, progression: 0.5)
            let shown = try #require(store.book(emma.id)?.displayPercent)
            #expect(shown >= last, "page \(page): the shelf went from \(last) % to \(shown) %")
            last = shown
        }
        store.flushPushes()
        try await Task.sleep(for: .milliseconds(80))
        let pushed = try #require(try await sync.remotePosition(for: cloud)?.totalProgression)
        #expect(pushed >= 0.36, "the Cloud was sent \(pushed)")
        // The scale outlives a relaunch.
        let reopened = LibraryStore(sync: sync, root: store.root)
        #expect(reopened.book(emma.id)?.cloudScale == store.book(emma.id)?.cloudScale)
    }

    @Test func afterALandingTheReadersOwnPlaceStaysOnItsOwnScale() async throws {
        // The place this reader compares (for "your InkPad read on") stays Readium's: a later InkPad
        // place at Readium 30 % is ahead of our 26 %, even though the shelf shows 37 %.
        let (store, _) = makeStore()
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        store.landedOnCloudPlace(bookID: emma.id, cloud: 0.36, landed: 0.25)
        store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.26, progression: 0.5)
        let book = try #require(store.book(emma.id))
        #expect(book.localSnapshot?.totalProgression == 0.26)
        #expect(book.displayPercent >= 36)
        #expect(JumpSuggestion.isAhead(remote: 0.30, percentOnly: false, local: book.localSnapshot?.totalProgression ?? 1))
    }

    @Test func landJumpBackLandAgainReadOnNeverInflatesThePercent() async throws {
        // The build-7 live film: land on the InkPad's 48 % (Readium 38 %), jump back to chapter 1
        // (Readium 7 %), then a fresh landing on that place and two pages of reading. What reaches the
        // Cloud must stay an early-book percent, never the landed 48 % or more.
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let store = LibraryStore(sync: sync, root: URL.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)"))
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        let cloud = try #require(emma.cloud)
        store.landedOnCloudPlace(bookID: emma.id, cloud: 0.48, landed: 0.38)

        store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.07, progression: 0.1)
        try await Task.sleep(for: .milliseconds(700))
        let jumpedBack = try #require(try await sync.remotePosition(for: cloud)?.totalProgression)
        #expect(abs(jumpedBack - 0.48 * 0.07 / 0.38) < 0.001)
        #expect(ReadingPercent.whole(jumpedBack) < 10)

        // A fresh install lands on that chapter-1 place: its scale comes from an honest pair.
        store.landedOnCloudPlace(bookID: emma.id, cloud: jumpedBack, landed: 0.07)
        var last = jumpedBack
        for page in 1...2 {
            store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.07 + Double(page) * 0.002, progression: 0.1)
            try await Task.sleep(for: .milliseconds(700))
            let pushed = try #require(try await sync.remotePosition(for: cloud)?.totalProgression)
            #expect(pushed >= last)
            #expect(ReadingPercent.whole(pushed) < 12)
            last = pushed
        }
        #expect(ReadingPercent.whole(store.book(emma.id)?.displayProgression ?? 1) < 12)
    }

    @Test func aLandingWhoseCloudPercentIsBehindOursNeedsNoScale() async throws {
        let (store, _) = makeStore()
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        store.landedOnCloudPlace(bookID: emma.id, cloud: 0.20, landed: 0.25)
        store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.25, progression: 0.5)
        #expect(store.book(emma.id)?.cloudScale == nil)
        #expect(store.book(emma.id)?.displayPercent == 25)
    }

    @Test func rapidPlacesLandInOrderLatestWins() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let store = LibraryStore(sync: sync, root: URL.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)"))
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        let cloud = try #require(emma.cloud)
        for p in [0.31, 0.32, 0.33, 0.32] {
            store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: p, progression: p)
        }
        try await Task.sleep(for: .milliseconds(900))
        #expect(try await sync.remotePosition(for: cloud)?.totalProgression == 0.32)
    }

    @Test func backgroundingSendsTheWaitingPlaceAtOnce() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let store = LibraryStore(sync: sync, root: URL.temporaryDirectory.appending(path: "library-tests-\(UUID().uuidString)"))
        await store.refresh()
        let emma = try #require(store.books.first { $0.title == "Emma" })
        store.recordPlace(bookID: emma.id, locatorJSON: "{}", totalProgression: 0.44, progression: 0.44)
        store.flushPushes()
        try await Task.sleep(for: .milliseconds(80))
        #expect(try await sync.remotePosition(for: try #require(emma.cloud))?.totalProgression == 0.44)
    }

    @Test func importAddsALocalEPUB() async throws {
        let (store, _) = makeStore(signedIn: false)
        let source = try #require(Bundle.main.url(forResource: "frankenstein", withExtension: "epub"))
        let copy = URL.temporaryDirectory.appending(path: "import-\(UUID().uuidString).epub")
        try FileManager.default.copyItem(at: source, to: copy)
        let added = await store.importBooks(from: [copy]).added
        #expect(added.count == 1)
        #expect(added.first?.title.contains("Frankenstein") == true)
        #expect(added.first?.origin == .imported)
    }
}

/// How the app answers the sync service's change stream. The real `PocketBookCloud` announces
/// `.library` after every fetch, so answering a change with another fetch would never stop.
@MainActor @Suite struct SyncChangeTests {
    private func makeModel(_ sync: FakeSyncService) -> AppModel {
        AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "changes-\(UUID().uuidString)"))
    }

    @Test func libraryAnnouncementsDoNotFetchAgain() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let model = makeModel(sync)
        await model.start()
        try await Task.sleep(for: .milliseconds(600))
        #expect(await sync.libraryFetches == 1)
        #expect(model.library.books.count == FakeSyncService.seeds.count)
    }

    @Test func aRemovedCloudBookLeavesTheShelfUnlessItIsOnDevice() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let model = makeModel(sync)
        await model.library.refresh()
        let emma = try #require(model.library.books.first { $0.title == "Emma" })
        let moby = try #require(model.library.books.first { $0.title == "Moby-Dick" })
        await model.library.download(emma)
        await model.apply(.bookRemoved(fastHash: moby.id))
        await model.apply(.bookRemoved(fastHash: emma.id))
        #expect(model.library.book(moby.id) == nil)
        #expect(model.library.book(emma.id)?.isOnDevice == true)
        #expect(model.library.book(emma.id)?.cloud == nil)
    }

    @Test func anAddedBookArrivesWithoutAFetch() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let model = makeModel(sync)
        let book = CloudBook(fastHash: "new-book", title: "New Book", authors: "Someone", position: ReadingPosition(cfi: nil, totalProgression: 0.2, updated: Date(), source: .pocketBookNative))
        await model.apply(.signedIn(CloudAccount(email: "reader@example.com", store: FakeSyncService.stores[0])))
        await model.apply(.bookAdded(book))
        #expect(model.library.book("new-book")?.remote?.totalProgression == 0.2)
        #expect(await sync.libraryFetches == 0)
    }

    @Test func aLateLibraryAfterSignOutDoesNotRefillTheShelf() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let model = makeModel(sync)
        await model.start()
        let books = await sync.cachedLibrary()
        await model.apply(.signedOut)
        await model.apply(.library(books))
        await model.apply(.bookAdded(books[0]))
        #expect(model.library.books.isEmpty)
    }

    @Test func expiredSignInAsksToConnectAgainAndKeepsBooks() async throws {
        let sync = FakeSyncService(signedIn: true, latency: .zero)
        let model = makeModel(sync)
        await model.start()
        let count = model.library.books.count
        await model.apply(.authenticationRequired)
        // The shelf and the account's name stay; the library offers to sign in again as that account.
        #expect(model.account?.email == "reader@example.com")
        #expect(model.needsReconnect == "reader@example.com")
        #expect(model.library.books.count == count)
    }
}

/// Set from an observation's change handler.
private final class WroteFlag: @unchecked Sendable {
    var value = false
}

import Foundation
import GatefoldCore
import Observation
import SwiftUI

/// App-wide state: the sync service, the shelf, reading preferences and where the user is.
@MainActor @Observable
final class AppModel {
    let sync: any SyncService
    let library: LibraryStore
    /// The OPDS catalogs to browse for books.
    let catalogs: CatalogShelf
    /// The folder the reader asked Gatefold to watch, if any: its books join the shelf at every look.
    let folder: WatchedFolder
    private(set) var account: CloudAccount? {
        didSet {
            guard hasStarted || account != nil else { return }
            accountInitial = account.flatMap { $0.email.first.map { String($0).uppercased() } }
        }
    }
    /// The account's initial from the last launch, so the avatar is right from the first frame instead
    /// of flipping from a silhouette once the sign-in has been read.
    private(set) var accountInitial: String? {
        didSet { settings.set(accountInitial, forKey: Keys.accountInitial) }
    }
    /// The saved sign-in has been read, so a missing account means signed out, not "not yet known".
    private(set) var hasStarted = false
    /// The Cloud turned the saved sign-in away (expired or revoked). Downloaded books and places stay;
    /// the library offers to reconnect with this email.
    private(set) var needsReconnect: String?
    /// The open reader, so coming back to the app can ask the Cloud where the other device is.
    weak var activeReader: ReaderModel?
    /// A book is on screen over the shelf (the root's reader is up), as against one only asked for.
    var readerShowing = false
    /// UI tests: the size the shelf is laid out at, "WxH" in points, so a test with a book over it can read it.
    var shelfSizeProbe = ""
    /// The covers the shelf shows now, most of each in view, by book: a book can show twice (Reading Now and All
    /// Books). A reader opened for one of them zooms from it; any other comes up without the zoom, which with no
    /// cover in view grew out of the middle of the shelf. Not observed: only an open reads it.
    @ObservationIgnored private var coversInView: [String: Int] = [:]
    /// A cover on the shelf came into view (most of it) or went out of it.
    func coverInView(_ id: String, _ shown: Bool) {
        let count = coversInView[id, default: 0] + (shown ? 1 : -1)
        coversInView[id] = count > 0 ? count : nil
    }
    /// Whether every cover in view on the shelf shows its jacket, or its typeset cover when the book has none
    /// (`LaunchHold.coversDrawn`): for the launch's telemetry (`LaunchHoldWatch`).
    var coversDrawn: Bool {
        LaunchHold.coversDrawn(inView: coversInView.keys) { id in
            library.cover(id: id) != nil || library.book(id).map(library.isCoverless) ?? true
        }
    }
    /// Whether a reader opened now for this book zooms from its cover.
    func zoomsFromCover(_ id: String) -> Bool { coversInView[id, default: 0] > 0 }
    @ObservationIgnored private var lastForegroundRefresh = Date.distantPast
    var preferences: PreferencesStore {
        didSet { savePreferences() }
    }

    /// Whether the welcome has been seen (signed in, or chose to read without an account).
    var hasOnboarded: Bool {
        didSet { settings.set(hasOnboarded, forKey: Keys.onboarded) }
    }

    /// The open book, if any. Remembered across launches, so that if iOS ends Gatefold while he is
    /// reading (or he relaunches it), it reopens at his page instead of the shelf.
    var openBookID: String? {
        didSet {
            guard LaunchOptions.allowsReopen else { return }
            settings.set(openBookID, forKey: Keys.reopenBook)
        }
    }
    /// The book being reopened at launch, until its reader is up.
    var reopenBookID: String?

    /// Books just taken in from outside the Cloud, for the shelf to say so. A new value each time, so the
    /// same book handed over twice is still answered.
    struct Arrival: Equatable {
        let id = UUID()
        let result: LibraryStore.ImportResult
        /// The folder just watched, when this is the first look in it.
        var watching: String?
    }
    private(set) var lastArrival: Arrival?

    /// One book handed over (chosen in Files, opened in Gatefold, dropped), waiting for the shelf to open it.
    struct HandOff: Equatable {
        let bookID: String
        let arrival: Arrival
    }
    private(set) var handedOver: HandOff?

    /// The shelf has opened the handed-over book, or couldn't: then it gets the note that offers Read.
    func handOffDone(opened: Bool, telemetry: GatefoldTelemetry? = .shared) {
        guard let handedOver else { return }
        self.handedOver = nil
        if !opened { lastArrival = handedOver.arrival }
        // Counts only: whether a book handed over ended open or as a note.
        telemetry?.capture("gatefold_hand_off", properties: ["outcome": .string(opened ? "opened" : "note")])
    }

    /// The book the shelf takes up when asked to open `request`, and whether it was handed over.
    struct Asked: Equatable { let id: String; let handOff: Bool }
    /// A book handed over and not yet taken up is the one asked for, even when a Cloud book landed in the same moment.
    func asked(_ request: String) -> Asked {
        if let handedOver { return Asked(id: handedOver.bookID, handOff: true) }
        return Asked(id: request, handOff: false)
    }

    /// What the shelf does when asked to open a book (`LibraryStore.openRequest`): open it, close the open book and
    /// open this one, keep the book already open, wait for the open underway, give the note, or nothing.
    enum OpenStep: Equatable { case open, replace, keep, wait, note, skip }

    /// A Cloud book that lands opens only onto a bare shelf, as #639 has it. A book handed over always ends open or
    /// with its note: in place of the open book, after the open underway, and with the note when a sheet is up.
    nonisolated static func openStep(id: String, handOff: Bool, known: Bool, opening: Bool, reading: String?, sheetUp: Bool) -> OpenStep {
        guard handOff else { return reading == nil && !opening && known ? .open : .skip }
        if opening { return .wait }
        guard known else { return .note }
        if let reading { return reading == id ? .keep : .replace }
        return sheetUp ? .note : .open
    }

    /// Books handed to Gatefold: chosen in Files, opened in it from another app, or dropped on the shelf.
    /// Opening a book in Gatefold before the welcome means reading without an account: the welcome steps aside.
    @discardableResult
    func receive(_ urls: [URL], source: LibraryBook.Source) async -> LibraryStore.ImportResult {
        guard !urls.isEmpty else { return .init() }
        if !hasOnboarded { hasOnboarded = true }
        // One book asked for, not a folder (a folder is books for the shelf, even when it holds one). A folder chosen in
        // Files is outside the app's sandbox until its access is started.
        var oneBookAsked = false
        if let url = urls.first, urls.count == 1 {
            let scoped = url.startAccessingSecurityScopedResource()
            oneBookAsked = await LibraryStore.expand(url) == urls
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let result = await library.importBooks(from: urls, source: source)
        // A shared file arrives in Documents/Inbox, and a drop in tmp: once taken, those copies go.
        for url in urls where Self.isHandOffCopy(url) {
            let dropFolder = url.deletingLastPathComponent()
            try? FileManager.default.removeItem(at: url)
            if dropFolder.deletingLastPathComponent().lastPathComponent == "Incoming" { try? FileManager.default.removeItem(at: dropFolder) }
        }
        if result == LibraryStore.ImportResult(), library.lastError == nil {
            // A folder with no books in it: say so, rather than nothing happening.
            library.lastError = "No books came aboard. Gatefold found no EPUB books there."
        }
        // What a person handed over finishes as asked: one book opens (the shelf takes it up through `openRequest`, as it
        // does a Cloud book that lands, and in place of a book already open); several land on the shelf with the note.
        // A catalog's Get offers its own Read on the catalog's page, so its book stays on the shelf.
        if source != .catalog {
            // Another app sharing several files may hand them over one by one: one still waiting for the shelf makes
            // them several, and they land together.
            // The same book again, or nothing that's a book, leaves the waiting one to open.
            if let waiting = handedOver {
                let joined = waiting.arrival.result.joined(with: result)
                guard joined.added.count + joined.alreadyHere.count > 1 else { return result }
                handedOver = nil
                if library.openRequest == waiting.bookID { library.openRequest = nil }
                lastArrival = Arrival(result: joined)
                return result
            }
            if oneBookAsked, let book = result.single {
                handedOver = HandOff(bookID: book.id, arrival: Arrival(result: result))
                library.openRequest = book.id
                return result
            }
        }
        lastArrival = Arrival(result: result)
        return result
    }

    /// Starts watching the folder the reader picked in Files, and brings its books aboard.
    func watchFolder(_ url: URL) async {
        if !hasOnboarded { hasOnboarded = true }
        do {
            let result = try await folder.watch(url)
            lastArrival = Arrival(result: result, watching: folder.name ?? url.lastPathComponent)
        } catch {
            library.lastError = "Gatefold couldn't keep hold of “\(WatchedFolder.displayName(of: url))”. Try choosing it again."
        }
    }

    /// Looks in the watched folder for books new since the last look, and says so when any came.
    func lookInFolder() async {
        let result = await folder.look()
        if !result.added.isEmpty { lastArrival = Arrival(result: result) }
    }

    /// Files opened in Gatefold from another app, gathered while `onOpenURL` hands them over one by one.
    private var sharedBatch: [URL] = []

    /// A file opened in Gatefold from another app (`onOpenURL`). Several shared at once come one call each in the same
    /// turn, so they're gathered and received together: several land on the shelf, one alone opens.
    func handOver(_ url: URL) {
        sharedBatch.append(url)
        guard sharedBatch.count == 1 else { return }
        Task {
            await Task.yield()
            let urls = sharedBatch
            sharedBatch = []
            await receive(urls, source: .shared)
        }
    }

    /// The copy iOS made for Gatefold (Documents/Inbox) or a drop kept under tmp, never the person's own file.
    nonisolated static func isHandOffCopy(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        let inbox = URL.documentsDirectory.appending(path: "Inbox").resolvingSymlinksInPath().path
        let incoming = URL.temporaryDirectory.appending(path: "Incoming").resolvingSymlinksInPath().path
        return path.hasPrefix(inbox + "/") || path.hasPrefix(incoming + "/")
    }
    /// The first turn asked for on the reopen picture (true is forward), played when the live page lands.
    var reopenQueuedTurn: Bool?

    /// The reopen picture's leaf, lifted at the tap and landed on the live page.
    let reopenCurl = CurlModel()

    @discardableResult
    func queueReopenTurn(forward: Bool) -> Bool {
        guard reopenQueuedTurn == nil else { return false }
        reopenQueuedTurn = forward
        readerLog.notice("reopen: a \(forward ? "forward" : "back", privacy: .public) turn asked of the picture at \(LaunchClock.sinceLaunch, privacy: .public) s after launch; kept for the live page")
        return true
    }

    static var keychainRetryDelay: Duration = .seconds(1)

    private enum Keys {
        static let onboarded = "onboarded"
        static let preferences = "readerPreferences"
        static let accountInitial = "accountInitial"
        static let reopenBook = "reopenBook"
    }

    /// The settings kept across launches: the app's own store for the real library, a store of its own for a library
    /// elsewhere, as each test makes (`LibraryStore.settings(for:)`, gatefold#989).
    let settings: UserDefaults

    init(sync: (any SyncService)? = nil, libraryRoot: URL = LibraryStore.defaultRoot) {
        let settings = LibraryStore.settings(for: libraryRoot)
        self.settings = settings
        if LaunchOptions.resetState {
            settings.removeObject(forKey: Keys.onboarded)
            settings.removeObject(forKey: Keys.preferences)
            settings.removeObject(forKey: Keys.accountInitial)
            settings.removeObject(forKey: Keys.reopenBook)
            PageTop.forgetEverything()
            StatusColumn.forgetEverything()
        }
        self.accountInitial = settings.string(forKey: Keys.accountInitial)
        // Made on its first use, off the main thread (`DeferredSyncService`): nothing before the first frame needs it.
        let service = sync ?? DeferredSyncService { Self.makeSyncService() }
        self.sync = service
        self.library = OwnLaunchWork.measure("library") { LibraryStore(sync: service, root: libraryRoot) }
        self.catalogs = OwnLaunchWork.measure("catalogs") { CatalogShelf(root: libraryRoot) }
        let library = self.library
        self.folder = OwnLaunchWork.measure("folder") { WatchedFolder(library: library, root: libraryRoot) }
        if LaunchOptions.resetState { library.wipe(); catalogs.forgetAll(); folder.stopWatching() }
        // Asked when the shelf is first built: the index's decode isn't waited for before a reopen's first frame.
        LibraryView.startedEmptyRead = { [weak library] in library?.loadedEmpty ?? true }

        var prefs = settings.data(forKey: Keys.preferences)
            .flatMap { try? JSONDecoder().decode(PreferencesStore.self, from: $0) }
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        if prefs == nil {
            // First launch: the book's type size follows Dynamic Type, then it's the reader's own.
            var first = ReaderPreferences()
            // A regular-width screen (iPad) starts a step larger, as a printed page would be read there.
            first.fontScale = ReaderPreferences.initialFontScale(forContentSizeRank: Self.contentSizeRank, regularWidth: pad)
            #if DEBUG
            if let scale = LaunchOptions.fontScale { first.fontScale = scale }
            #endif
            prefs = PreferencesStore(defaults: first)
        } else if prefs?.densityVersion != PreferencesStore.currentDensity {
            // Saved before build 15: a size never changed moves to the new, larger first size.
            prefs?.adoptCurrentDensity(
                untouched: ReaderPreferences.legacyInitialFontScale(forContentSizeRank: Self.contentSizeRank, regularWidth: pad),
                now: ReaderPreferences.initialFontScale(forContentSizeRank: Self.contentSizeRank, regularWidth: pad)
            )
            if let moved = prefs, let data = try? JSONEncoder().encode(moved) { settings.set(data, forKey: Keys.preferences) }
        }
        if prefs?.furnitureVersion != PreferencesStore.currentFurniture {
            // Saved by build 17, when page furniture was kept per book: it's his, for every book now.
            prefs?.adoptGlobalFurniture()
            if let moved = prefs, let data = try? JSONEncoder().encode(moved) { settings.set(data, forKey: Keys.preferences) }
        }
        if prefs?.alignVersion != PreferencesStore.currentAlign {
            // Saved while Justify Off left the book's own (justified) alignment: it reads On, as the page looked.
            prefs?.adoptTruthfulJustify()
            if let moved = prefs, let data = try? JSONEncoder().encode(moved) { settings.set(data, forKey: Keys.preferences) }
        }
        self.preferences = prefs!
        self.hasOnboarded = LaunchOptions.skipWelcome || settings.bool(forKey: Keys.onboarded)
        if LaunchOptions.pageFurniture {
            var shown = preferences.defaults
            shown.showsPageNumbers = true
            shown.showsPositionLabel = true
            shown.showsPagesLeft = true
            preferences = PreferencesStore(defaults: shown)
        }
        if let theme = LaunchOptions.theme {
            // A screenshot switch: every book wears this theme, whatever a book was given before.
            var forced = preferences.defaults
            forced.theme = theme
            forced.matchSystemAppearance = false
            preferences = PreferencesStore(defaults: forced)
        }
        if let turn = LaunchOptions.pageTurn {
            var forced = preferences.defaults
            forced.pageTurn = turn
            preferences = PreferencesStore(defaults: forced)
        }
        if LaunchOptions.openBook == nil, LaunchOptions.allowsReopen, hasOnboarded,
           let id = settings.string(forKey: Keys.reopenBook) {
            reopenBookID = id
            // His book is what the first frames are for: start reading it in before the shelf.
            // His book's record alone: the rest of the shelf isn't needed before the first frame (`LibraryStore.record`).
            if let url = library.record(id)?.fileURL {
                OwnLaunchWork.measure("early open") { BookOpener.shared.openEarly(url) }
            }
        }
        self.openBookID = LaunchOptions.openBook ?? reopenBookID
        folder.openBookID = { [weak self] in self?.openBookID }
        library.onPlaceRecorded = { [weak folder] id in folder?.placeChanged(id) }
    }

    /// PocketBook Cloud, unless a launch argument asks for the fake (previews, UI tests, screenshots).
    nonisolated static func makeSyncService() -> any SyncService {
        if LaunchOptions.fakeCloud {
            return FakeSyncService(
                signedIn: LaunchOptions.signedIn,
                scenario: LaunchOptions.fakeScenario,
                latency: LaunchOptions.noLatency || LaunchOptions.isUITest ? .zero : .milliseconds(450),
                downloadTime: LaunchOptions.downloadSeconds.map { .seconds($0) }
            )
        }
        let storage = URL.applicationSupportDirectory.appending(path: "GatefoldCloud", directoryHint: .isDirectory)
        return PocketBookCloud(configuration: .init(storageDirectory: storage))
    }

    /// Every window runs `start()` (the Duo can show more than one scene); only the first one starts.
    @ObservationIgnored private var startCalled = false

    func start() async {
        guard !startCalled else { return }
        startCalled = true
        // A clean start forgets the Cloud sign-in too (its tokens live in the Keychain, which survives reinstalls).
        // The fake Cloud's sign-in comes from its own launch argument, so a reset leaves it alone.
        if LaunchOptions.resetState, !LaunchOptions.fakeCloud, await sync.account != nil { await sync.signOut() }
        var saved = await sync.account
        if saved == nil, accountInitial != nil {
            // Signed in last time, yet nothing reads back: the Keychain can read empty for a moment (a
            // prewarmed launch, data protection). Look again before calling it signed out.
            for _ in 0..<3 where saved == nil {
                try? await Task.sleep(for: Self.keychainRetryDelay)
                saved = await sync.account
            }
            // The window that started us closed mid-wait: leave the account alone for the next one to read.
            if saved == nil, Task.isCancelled { startCalled = false; return }
        }
        hasStarted = true
        account = saved
        if saved == nil { accountInitial = nil }
        // Listen before the first fetch, so its announcement lands too.
        let changes = sync.changes()
        Task { [weak self] in
            for await change in changes {
                guard let self else { return }
                await self.apply(change)
            }
        }
        // Stamp first, so the launch's own `.active` doesn't fetch the library a second time.
        lastForegroundRefresh = Date()
        await refresh()
        if LaunchOptions.downloadAll {
            for book in library.books where !book.isOnDevice {
                await library.download(book)
            }
        }
        #if DEBUG
        // UI tests: sample books arrive as if chosen in Files (copies, since an import may take its files away).
        if let names = LaunchOptions.arrive {
            try? await Task.sleep(for: .seconds(LaunchOptions.arriveAfter))
            let fm = FileManager.default
            let dir = URL.temporaryDirectory.appending(path: "GatefoldArrive", directoryHint: .isDirectory)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let urls = names.compactMap { name -> URL? in
                guard let from = Bundle.main.url(forResource: name, withExtension: "epub") else { return nil }
                let to = dir.appending(path: "\(name).epub")
                try? fm.removeItem(at: to)
                return (try? fm.copyItem(at: from, to: to)) == nil ? nil : to
            }
            await receive(urls, source: .files)
        }
        // Screenshots and UI tests: the InkPad reads on while the book is open here.
        let defaults = UserDefaults.standard
        if let fake = await underlyingSync() as? FakeSyncService, let id = LaunchOptions.openBook, defaults.object(forKey: "GatefoldRemoteAheadAfter") != nil {
            let after = defaults.double(forKey: "GatefoldRemoteAheadAfter")
            let to = defaults.object(forKey: "GatefoldRemoteAheadTo") == nil ? 0.3 : defaults.double(forKey: "GatefoldRemoteAheadTo")
            Task {
                try? await Task.sleep(for: .seconds(after))
                await fake.simulateRemoteRead(bookID: id, totalProgression: to)
                readerLog.notice("debug: InkPad read on to \(to, privacy: .public), reader open: \(self.activeReader != nil, privacy: .public)")
                try? await Task.sleep(for: .milliseconds(200))
                await activeReader?.checkRemote()
            }
        }
        #endif
    }

    /// Applies one change from the sync service. Never fetches: the real service announces
    /// `.library` after every fetch, so fetching here would loop.
    func apply(_ change: CloudChange) async {
        switch change {
        case .library, .bookAdded, .bookUpdated:
            // A fetch that finished after sign-out; its books no longer belong on the shelf.
            guard account != nil else { return }
        default:
            break
        }
        switch change {
        case let .library(books):
            await library.merge(books)
        case let .bookAdded(book), let .bookUpdated(book):
            await library.merge([book])
        case let .bookRemoved(fastHash):
            library.cloudBookRemoved(fastHash)
        case let .remotePosition(fastHash, position), let .positionSuperseded(fastHash, position):
            library.update(fastHash) {
                $0.remote = position
                $0.noteOtherDevice(position)
            }
        case let .signedIn(account):
            self.account = account
            needsReconnect = nil
        case .signedOut:
            account = nil
            needsReconnect = nil
            library.forgetCloudOnlyBooks()
        case .authenticationRequired:
            // Keep the shelf and the account's name; the library offers to sign in again.
            needsReconnect = account?.email ?? needsReconnect ?? ""
        case let .positionRefused(fastHash):
            library.placeRefused(fastHash)
        case let .positionSent(fastHash):
            library.placeSent(fastHash)
        case .annotations, .annotationSaved, .outbox:
            break
        }
    }

    func didSignIn(_ account: CloudAccount) async {
        self.account = account
        needsReconnect = nil
        hasOnboarded = true
        await library.refresh()
    }

    func signOut() async {
        await sync.signOut()
        account = nil
        needsReconnect = nil
        library.forgetCloudOnlyBooks()
    }

    /// Fetching the shelf can also discover that the sign-in has expired.
    func refresh() async {
        await library.refresh()
        if library.syncProblem == .signInExpired { needsReconnect = account?.email ?? needsReconnect ?? "" }
    }

    /// Back in the foreground: refresh the shelf (at most every half minute) and ask where the other
    /// device is for the open book.
    func didBecomeActive() async {
        // The watched folder needs no account: books put in it elsewhere join the shelf on coming back.
        Task { await lookInFolder() }
        guard account != nil else { return }
        if Date().timeIntervalSince(lastForegroundRefresh) > 30 {
            lastForegroundRefresh = Date()
            await refresh()
        }
        await activeReader?.checkRemote()
        await activeReader?.highlights.refresh()
    }

    /// Sign-in first needs PocketBook's web-app client pair, which takes a while to fetch; start it
    /// while the reader is still admiring the welcome screen or typing their email.
    func prepareSignIn() async {
        await (underlyingSync() as? PocketBookCloud)?.prepareSignIn()
    }

    /// The sync service itself, made now (off the main thread) if its first use hasn't come yet.
    func underlyingSync() async -> any SyncService {
        guard let deferred = sync as? DeferredSyncService else { return sync }
        return await deferred.underlying()
    }

    /// Leaving the app or closing a book: send the place now rather than after the debounce.
    func sendPlaceNow(trigger: PlaceReport.Trigger = .other) async {
        await library.sendPendingPushes(trigger: trigger)
    }

    private func savePreferences() {
        if let data = try? JSONEncoder().encode(preferences) {
            settings.set(data, forKey: Keys.preferences)
        }
    }

    private static var contentSizeRank: Int {
        let order: [UIContentSizeCategory] = [
            .extraSmall, .small, .medium, .large, .extraLarge, .extraExtraLarge, .extraExtraExtraLarge,
            .accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge, .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge,
        ]
        return order.firstIndex(of: UIApplication.shared.preferredContentSizeCategory) ?? 3
    }
}

extension LibraryStore.ImportResult {
    /// Two arrivals told as one.
    func joined(with other: Self) -> Self {
        Self(added: added + other.added.filter { book in !added.contains { $0.id == book.id } },
             alreadyHere: alreadyHere + other.alreadyHere.filter { book in !alreadyHere.contains { $0.id == book.id } && !added.contains { $0.id == book.id } },
             linkedToCloud: linkedToCloud + other.linkedToCloud, refused: refused + other.refused)
    }
}

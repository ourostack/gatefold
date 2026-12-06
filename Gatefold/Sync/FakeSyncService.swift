import CryptoKit
import Foundation
import os

/// An in-memory PocketBook Cloud, seeded with public-domain books from Project Gutenberg that ship
/// in the app bundle. It drives previews, tests and the prototype; `PocketBookCloud` is the real one.
/// Any email signs in; the password `wrong` fails; an email without `@` has no account.
public actor FakeSyncService: SyncService {
    public struct Seed: Sendable {
        public var resource: String
        public var title: String
        public var authors: [String]
        /// Where "the InkPad" left off, if it has read this book.
        public var remoteProgression: Double?
        public var remoteAge: TimeInterval
    }

    /// The shelf: every seed, or only those named in the launch argument `-GatefoldFakeShelf moby-dick,dracula,...`
    /// (the listing screenshots show only books in the public domain everywhere).
    public static var seeds: [Seed] {
        guard let only = UserDefaults.standard.string(forKey: "GatefoldFakeShelf") else { return allSeeds }
        let names = only.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return names.compactMap { name in allSeeds.first { $0.resource == name } }
    }

    public static let allSeeds: [Seed] = [
        Seed(resource: "moby-dick", title: "Moby-Dick", authors: ["Herman Melville"], remoteProgression: 0.42, remoteAge: 2 * 3600),
        Seed(resource: "pride-and-prejudice", title: "Pride and Prejudice", authors: ["Jane Austen"], remoteProgression: 0.18, remoteAge: 26 * 3600),
        Seed(resource: "frankenstein", title: "Frankenstein", authors: ["Mary Wollstonecraft Shelley"], remoteProgression: 0.66, remoteAge: 5 * 86400),
        Seed(resource: "the-great-gatsby", title: "The Great Gatsby", authors: ["F. Scott Fitzgerald"], remoteProgression: nil, remoteAge: 0),
        Seed(resource: "alice-in-wonderland", title: "Alice’s Adventures in Wonderland", authors: ["Lewis Carroll"], remoteProgression: nil, remoteAge: 0),
        Seed(resource: "dracula", title: "Dracula", authors: ["Bram Stoker"], remoteProgression: 0.07, remoteAge: 9 * 86400),
        Seed(resource: "sherlock-holmes", title: "The Adventures of Sherlock Holmes", authors: ["Arthur Conan Doyle"], remoteProgression: nil, remoteAge: 0),
        Seed(resource: "emma", title: "Emma", authors: ["Jane Austen"], remoteProgression: nil, remoteAge: 0),
        // Probe only (gatefold#1093): a synthetic chapter of 40 pictures of 3000 x 4000.
        Seed(resource: "picture-book", title: "A Book of Pictures", authors: ["Synthetic"], remoteProgression: nil, remoteAge: 0),
    ]

    public static let stores = [
        CloudStore(alias: "pbookde", name: "PocketBook.de", shopID: "1", iconURL: nil, loggedBy: nil),
        CloudStore(alias: "pbookint", name: "PocketBook International", shopID: "2", iconURL: nil, loggedBy: nil),
    ]

    /// Screenshot and test states: a healthy Cloud, an empty shelf, no network, or a sign-in that expired.
    /// The `…OnRefresh` ones answer the first fetch and then misbehave, as pull-to-refresh met them on
    /// a phone (build 13): the refresh is called off, the Cloud has server trouble, or it lists nothing.
    /// `expiresWhileReading`: the shelf comes over, then the Cloud turns his places away (fetched or sent) until he
    /// signs in again, as Ari's did on build 53. Like the real Cloud, each refusal announces `.authenticationRequired`.
    public enum Scenario: String, Sendable { case normal, empty, offline, expired, cancelledOnRefresh, serverTroubleOnRefresh, emptyOnRefresh, expiresWhileReading }

    private var signedIn: CloudAccount?
    /// `expiresWhileReading`: the Cloud is turning places away. It happens once; a sign-in clears it.
    private var expired = false
    private var hasExpired = false
    private func turnsAway() -> Bool {
        if scenario == .expiresWhileReading, !hasExpired { hasExpired = true; expired = true }
        if expired { broadcast(.authenticationRequired) }
        return expired
    }
    private let scenario: Scenario
    private var positions: [String: ReadingPosition] = [:]
    private var annotationsByBook: [String: [CloudAnnotation]] = [:]
    /// How many times the whole library was fetched (tests watch for refresh loops).
    public private(set) var libraryFetches = 0
    /// Subscribers register synchronously, so no change sent after `changes()` returns is missed.
    private let subscribers = OSAllocatedUnfairLock<[UUID: AsyncStream<CloudChange>.Continuation]>(initialState: [:])
    private let latency: Duration
    /// How long a download takes, when not three latencies (screenshots and UI tests of a download under way).
    private let downloadTime: Duration?
    private let bundle: Bundle
    private let now: @Sendable () -> Date

    public init(signedIn: Bool = false, scenario: Scenario = .normal, latency: Duration = .milliseconds(450), downloadTime: Duration? = nil,
                bundle: Bundle = .main, now: @escaping @Sendable () -> Date = { Date() }) {
        self.scenario = scenario
        self.latency = latency
        self.downloadTime = downloadTime
        self.bundle = bundle
        self.now = now
        if signedIn {
            self.signedIn = CloudAccount(email: "reader@example.com", store: Self.stores[0])
        }
        let t = now()
        for seed in Self.seeds {
            if let p = seed.remoteProgression {
                positions[Self.id(for: seed)] = ReadingPosition(cfi: nil, progression: 0, totalProgression: p, updated: t.addingTimeInterval(-seed.remoteAge), source: .pocketBookNative)
            }
        }
        annotationsByBook = Self.seededAnnotations(now: t)
    }

    /// The book whose opening the InkPad has marked up, for demos and UI tests.
    public static let highlightedBook = "gutenberg-pride-and-prejudice"

    /// What "the InkPad" highlighted in Chapter I of Pride and Prejudice, in the InkPad's own anchor form.
    /// `HighlightSeedTests` checks each pair of CFIs still names its words in the bundled book.
    public static func seededAnnotations(now: Date) -> [String: [CloudAnnotation]] {
        func seed(_ uuid: String, _ begin: String, _ end: String, _ text: String, note: String?, color: AnnotationColor, age: TimeInterval) -> CloudAnnotation {
            var a = CloudAnnotation.highlight(begin: "pbr:/webkit?##epubcfi(/6/4[pg-header]!\(begin))", end: "pbr:/webkit?##epubcfi(/6/4[pg-header]!\(end))",
                                              text: text, color: color, note: note, at: now.addingTimeInterval(-age))
            a.uuid = uuid
            return a
        }
        return [highlightedBook: [
            seed("seed-truth", "/4/64/3:5", "/4/64/3:115",
                 "a truth universally acknowledged, that a single man in possession of a good fortune must be in want of a wife.",
                 note: nil, color: .yellow, age: 3 * 86400),
            seed("seed-netherfield", "/4/68/1:73", "/4/68/1:105", "Netherfield Park is let at last?",
                 note: "And so it begins. Mrs. Bennet has been waiting her whole life for this sentence.", color: .yellow, age: 5 * 3600),
        ]]
    }

    public static func id(for seed: Seed) -> String { "gutenberg-\(seed.resource)" }

    public var account: CloudAccount? { signedIn }

    public func stores(forEmail email: String) async throws -> [CloudStore] {
        try await pause()
        guard email.contains("@") else { throw CloudError.noAccount }
        return Self.stores
    }

    public func signIn(email: String, password: String, store: CloudStore) async throws -> CloudAccount {
        try await pause()
        guard email.contains("@") else { throw CloudError.noAccount }
        guard password != "wrong", !password.isEmpty else { throw CloudError.invalidCredentials }
        let account = CloudAccount(email: email, store: store)
        signedIn = account
        expired = false
        broadcast(.signedIn(account))
        return account
    }

    public func signOut() async {
        signedIn = nil
        broadcast(.signedOut)
    }

    public func cachedLibrary() async -> [CloudBook] {
        signedIn == nil || scenario == .empty ? [] : books()
    }

    public func library() async throws -> [CloudBook] {
        guard signedIn != nil else { return [] }
        try await pause()
        libraryFetches += 1
        switch scenario {
        case .normal: break
        case .empty: broadcast(.library([])); return []
        case .offline: throw CloudError.offline
        case .expired: throw CloudError.authenticationRequired
        case .cancelledOnRefresh where libraryFetches > 1: throw CancellationError()
        case .serverTroubleOnRefresh where libraryFetches > 1: throw CloudError.server(status: 503)
        case .emptyOnRefresh where libraryFetches == 2: return [] // once, and nothing announced: a listing that came back blank
        case .cancelledOnRefresh, .serverTroubleOnRefresh, .emptyOnRefresh, .expiresWhileReading: break
        }
        let all = books()
        // Like PocketBookCloud: every fetch announces the library it found.
        broadcast(.library(all))
        return all
    }

    private func books() -> [CloudBook] {
        Self.seeds.map { seed in
            let id = Self.id(for: seed)
            let position = positions[id]
            return CloudBook(
                fastHash: id,
                cloudID: id,
                path: "/Books/\(seed.resource).epub",
                name: "\(seed.resource).epub",
                title: seed.title,
                authors: seed.authors.joined(separator: ", "),
                format: "epub",
                mimeType: "application/epub+zip",
                bytes: Int64((try? bundleURL(seed.resource).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0),
                // Like the Cloud's own `md5_hash`, so a copy imported from Files is spotted as this book.
                md5Base64: (try? Data(contentsOf: bundleURL(seed.resource))).map { Data(Insecure.MD5.hash(data: $0)).base64EncodedString() },
                modifiedAt: position?.updated,
                readPercent: position.map(\.wholePercent),
                coverURL: bundle.url(forResource: seed.resource, withExtension: "jpg"),
                position: position
            )
        }
    }

    public func upload(fileAt url: URL) async throws -> CloudBook {
        try await pause()
        return CloudBook(fastHash: "upload-\(url.lastPathComponent)", name: url.lastPathComponent, title: url.deletingPathExtension().lastPathComponent)
    }

    public func delete(_ book: CloudBook) async throws {
        try await pause()
        broadcast(.bookRemoved(fastHash: book.fastHash))
    }

    public func download(_ book: CloudBook) async throws -> URL {
        try await download(book, progress: nil)
    }

    /// Arrives in ten steps, each told to `progress`, as a transfer that knows its length does.
    public func download(_ book: CloudBook, progress: DownloadProgress?) async throws -> URL {
        guard let seed = Self.seeds.first(where: { Self.id(for: $0) == book.id }) else { throw CloudError.notFound }
        let steps = 10
        for step in 1...steps {
            try await Task.sleep(for: (downloadTime ?? latency * 3) / steps)
            progress?(Double(step) / Double(steps))
        }
        let source = try bundleURL(seed.resource)
        let dir = FileManager.default.temporaryDirectory.appending(path: "fake-cloud", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appending(path: "\(book.id).epub")
        if !FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.copyItem(at: source, to: target)
        }
        return target
    }

    public func remotePosition(for book: CloudBook) async throws -> ReadingPosition? {
        try await pause()
        // Opening a book asks where the e-reader is: that is where Ari's build 53 first met the expired sign-in.
        if turnsAway() { throw CloudError.authenticationRequired }
        return positions[book.id]
    }

    public func push(_ position: ReadingPosition, for book: CloudBook) async {
        if turnsAway() { return }
        positions[book.id] = position
    }

    /// Books marked read (tests and the end leaf's demo).
    public private(set) var markedRead: Set<String> = []

    public func markRead(_ book: CloudBook) async {
        markedRead.insert(book.id)
    }

    public func annotations(for book: CloudBook) async throws -> [CloudAnnotation] {
        annotationsByBook[book.id] ?? []
    }

    /// Like the real Cloud: a new note gets a uuid, announced with `.annotationSaved`.
    public func save(_ annotation: CloudAnnotation, for book: CloudBook) async {
        var list = annotationsByBook[book.id] ?? []
        var saved = annotation
        if saved.uuid == nil { saved.uuid = list.first { $0.dedupeKey == annotation.dedupeKey }?.uuid ?? UUID().uuidString.lowercased() }
        list.removeAll { $0.uuid == saved.uuid }
        list.append(saved)
        annotationsByBook[book.id] = list
        if annotation.uuid == nil { broadcast(.annotationSaved(fastHash: book.id, saved)) }
    }

    public func deleteAnnotation(_ annotation: CloudAnnotation, for book: CloudBook) async {
        annotationsByBook[book.id]?.removeAll { a in
            annotation.uuid.map { $0 == a.uuid } ?? (a.dedupeKey == annotation.dedupeKey)
        }
    }

    public func pendingChanges() async -> Int { 0 }

    public func flushOutbox() async {}

    public nonisolated func changes() -> AsyncStream<CloudChange> {
        let (stream, continuation) = AsyncStream<CloudChange>.makeStream()
        let key = UUID()
        subscribers.withLock { $0[key] = continuation }
        continuation.onTermination = { [subscribers] _ in subscribers.withLock { $0[key] = nil } }
        return stream
    }

    /// Test hook: another device moved the place.
    public func simulateRemoteRead(bookID: String, totalProgression: Double, source: PositionSource = .pocketBookNative) {
        let p = ReadingPosition(cfi: nil, progression: 0, totalProgression: totalProgression, updated: now(), source: source)
        positions[bookID] = p
        broadcast(.remotePosition(fastHash: bookID, p))
    }

    private func broadcast(_ change: CloudChange) {
        subscribers.withLock { $0.values.forEach { $0.yield(change) } }
    }

    private func pause() async throws {
        if latency > .zero { try await Task.sleep(for: latency) }
    }

    private func bundleURL(_ resource: String) throws -> URL {
        guard let url = bundle.url(forResource: resource, withExtension: "epub") else { throw CloudError.notFound }
        return url
    }
}

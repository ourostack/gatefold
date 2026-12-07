import Foundation
import GatefoldCloud

/// The sync service, made on its first use instead of in the app's init. Making it (PocketBook Cloud, or the fake in
/// tests) and the first touch of GatefoldCloud's types was the largest part of our own work before the first frame: 20
/// to 50 ms of main's CPU on CI's loaded iPad runner, over the 50 ms bar (`LaunchWork.beforeBarMs`; main run
/// 47844143883, ipad-reviewer-rest, "app init: model > sync service"). Nothing before the first frame needs the Cloud:
/// the shelf reads its books from disk (`LibraryStore`) and the account's initial from the app's settings.
///
/// Each call is async and not on any actor, so in Swift 6 it runs off the main thread, and the first one makes the
/// service there. `changes()` alone is synchronous: it makes the service where it is called if no call has yet, which
/// `AppModel.start()` never lets happen, since it reads the account first.
final class DeferredSyncService: SyncService, @unchecked Sendable {
    private let make: @Sendable () -> any SyncService
    private let lock = NSLock()
    private var service: (any SyncService)?

    init(_ make: @escaping @Sendable () -> any SyncService) {
        self.make = make
    }

    /// Whether the service has been made yet.
    var isMade: Bool { lock.withLock { service != nil } }

    /// The service itself, made off the main thread if it hasn't been, for a caller that needs its own type
    /// (`PocketBookCloud.prepareSignIn`, the fake's test hooks).
    func underlying() async -> any SyncService { made() }

    private func made() -> any SyncService {
        lock.withLock {
            if let service { return service }
            let made = make()
            service = made
            return made
        }
    }

    // Accounts
    func stores(forEmail email: String) async throws -> [CloudStore] { try await made().stores(forEmail: email) }
    func signIn(email: String, password: String, store: CloudStore) async throws -> CloudAccount {
        try await made().signIn(email: email, password: password, store: store)
    }
    func signOut() async { await made().signOut() }
    var account: CloudAccount? { get async { await made().account } }

    // Library
    func cachedLibrary() async -> [CloudBook] { await made().cachedLibrary() }
    func library() async throws -> [CloudBook] { try await made().library() }
    func download(_ book: CloudBook) async throws -> URL { try await made().download(book) }
    func download(_ book: CloudBook, progress: DownloadProgress?) async throws -> URL {
        try await made().download(book, progress: progress)
    }
    func upload(fileAt url: URL) async throws -> CloudBook { try await made().upload(fileAt: url) }
    func delete(_ book: CloudBook) async throws { try await made().delete(book) }

    // Reading position
    func remotePosition(for book: CloudBook) async throws -> ReadingPosition? { try await made().remotePosition(for: book) }
    func push(_ position: ReadingPosition, for book: CloudBook) async { await made().push(position, for: book) }
    func markRead(_ book: CloudBook) async { await made().markRead(book) }

    // Annotations
    func annotations(for book: CloudBook) async throws -> [CloudAnnotation] { try await made().annotations(for: book) }
    func save(_ annotation: CloudAnnotation, for book: CloudBook) async { await made().save(annotation, for: book) }
    func deleteAnnotation(_ annotation: CloudAnnotation, for book: CloudBook) async {
        await made().deleteAnnotation(annotation, for: book)
    }

    // Outbox
    func pendingChanges() async -> Int { await made().pendingChanges() }
    func flushOutbox() async { await made().flushOutbox() }
    func flushOutbox(trigger: PlaceReport.Trigger) async { await made().flushOutbox(trigger: trigger) }
    func reSignIn() async -> ReSignInNote? { await made().reSignIn() }

    func changes() -> AsyncStream<CloudChange> { made().changes() }
}

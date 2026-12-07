import Foundation
import GatefoldCloud
import Testing
@testable import Gatefold

/// The sync service is made on its first use, off the main thread, never in the app's init before the first frame:
/// making it was the largest part of our own work before the first frame, 20 to 50 ms of main's CPU on CI's loaded iPad
/// runner ("app init: model > sync service", main run 47844143883, ipad-reviewer-rest), over the 50 ms bar there.
@MainActor
struct DeferredSyncServiceTests {
    @Test func theAppsInitMakesNoSyncService() throws {
        let root = URL.temporaryDirectory.appending(path: "deferred-sync-\(UUID().uuidString)")
        let app = AppModel(libraryRoot: root)
        let deferred = try #require(app.sync as? DeferredSyncService, "the app's sync service is made on its first use")
        #expect(!deferred.isMade)
    }

    @Test func itsFirstUseMakesItOnceOffTheMainThread() async {
        let makes = Makes()
        let deferred = DeferredSyncService {
            makes.note(onMain: Thread.isMainThread)
            return FakeSyncService(signedIn: true, latency: .zero)
        }
        #expect(!deferred.isMade)
        let first = await deferred.account
        let second = await deferred.account
        #expect(first?.email == "reader@example.com")
        #expect(second?.email == "reader@example.com")
        #expect(deferred.isMade)
        let made = makes.all
        #expect(made == [false], "made once, off the main thread: \(made)")
    }

    @Test func aSubscriberHearsTheMadeServicesChanges() async throws {
        let deferred = DeferredSyncService { FakeSyncService(signedIn: true, latency: .zero) }
        _ = await deferred.account
        let changes = deferred.changes()
        _ = try await deferred.library()
        var heard = false
        for await _ in changes {
            heard = true
            break
        }
        #expect(heard, "the first fetch's announcement reached a subscriber that listened before it")
    }
}

private final class Makes: @unchecked Sendable {
    private let lock = NSLock()
    private var onMain: [Bool] = []
    func note(onMain: Bool) { lock.withLock { self.onMain.append(onMain) } }
    var all: [Bool] { lock.withLock { onMain } }
}

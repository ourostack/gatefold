import Foundation
import Testing
@testable import Gatefold

/// Each test keeps its settings to itself (gatefold#989): suites run in parallel, so a setting one test saves in the
/// shared store reaches every other suite's fixtures while it runs.
@MainActor @Suite struct OwnSettingsTests {
    @Test func theGuardIsOnAndSeesAWriteToTheSharedStore() async throws {
        #expect(SharedSettingsGuard.installed, "the test bundle's principal class installs the guard before any test")
        let before = SharedSettingsGuard.probesSeen
        UserDefaults.standard.set(UUID().uuidString, forKey: SharedSettingsGuard.probeKey)
        UserDefaults.standard.removeObject(forKey: SharedSettingsGuard.probeKey)
        for _ in 0..<100 where SharedSettingsGuard.probesSeen == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect(SharedSettingsGuard.probesSeen > before, "the guard saw the probe's write")
    }

    /// Every fixture opens the same book (Frankenstein), so a page turn saved for it in a shared store would be every
    /// fixture's: `PlaceInvariantTests`' scroll case sent another suite's contents jumps down scroll's path.
    @Test func aPageTurnOneFixtureSavesIsNotAnothersEvenForTheSameBook() async throws {
        let first = try await ReaderSyncTests.make(remote: { _, _ in nil }, startAt: 0.05)
        first.model.setPreferences { $0.pageTurn = .scroll }
        #expect(first.model.preferences.pageTurn == .scroll)
        let second = try await ReaderSyncTests.make(remote: { _, _ in nil }, startAt: 0.05)
        #expect(second.model.preferences.pageTurn != .scroll, "the second fixture took the first one's scroll")
    }
}

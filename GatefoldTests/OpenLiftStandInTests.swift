import Foundation
import Testing
@testable import Gatefold

/// An open whose cover lifts with no restore under it, the open having put the page on its place itself, checks
/// Readium's place against the page shown, as a restore's lift does (#860). Main's iPad reopened on the place a quick
/// leave kept, h-5 at 0.154, while Readium, which never heard the load's move, named the file's start: the running head,
/// the page number and the Cloud's "here" named 0.0 (App run 46762668411, ipad-place-late, QuickLeaveUITests:130).
@MainActor @Suite(.serialized) struct OpenLiftStandInTests {
    @Test func anOpensCoverLiftWithNoRestoreChecksReadiumAgainstThePage() async throws {
        let f = try await ReaderSyncTests.make(remote: { _, _ in nil })
        await f.model.load()
        for _ in 0..<200 where !f.model.pageReady { try await Task.sleep(for: .milliseconds(25)) }
        try #require(f.model.pageReady, "the page never came up")
        for _ in 0..<40 where f.page.openLiftChecks == 0 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.page.openLiftChecks == 1, "the open's cover lifted and nothing checked Readium's place against the page shown")
        f.model.close()
    }
}

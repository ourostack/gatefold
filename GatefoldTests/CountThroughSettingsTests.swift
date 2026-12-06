import Foundation
import Testing
import UIKit
@testable import Gatefold

/// A setting that doesn't move a word on the page (the turn's style, the theme's colours) leaves the page count
/// behind the page counting: its pages are the same pages. Every new setting stopped the count, and only a reflow asked
/// for it again, so a change of turn style mid-count left the page number saying it was counting until the next
/// reflow or open.
@MainActor @Suite(.serialized) struct CountThroughSettingsTests {
    @Test(.timeLimit(.minutes(5))) func aTurnStyleChangedMidCountLetsTheCountFinish() async throws {
        let rig = try await LastResortHostTests.rig("count-through-settings")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let model = rig.model
        let began = ContinuousClock.now + .seconds(30)
        while !host.countingForTest, ContinuousClock.now < began { try await Task.sleep(for: .milliseconds(100)) }
        try #require(host.countingForTest, "the count began within 30 s of the open")
        let left = model.screenPages?.uncounted.count ?? -1
        model.setPreferences { $0.pageTurn = model.preferences.pageTurn == .slide ? .curl : .slide }
        #expect(host.countingForTest, "changing the turn style stopped the count, with \(left) chapters left to count")
        let finished = ContinuousClock.now + .seconds(120)
        while model.screenPages?.uncounted.isEmpty != true, ContinuousClock.now < finished {
            try await Task.sleep(for: .milliseconds(250))
        }
        let after = model.screenPages?.uncounted.count ?? -1
        print("COUNTSETTINGS \(left) chapters left at the change; \(after) left after, counting \(host.countingForTest), number \(model.screenNumbers.map { "\($0)" } ?? "none")")
        #expect(after == 0, "the count never finished after the turn style changed: \(after) of \(left) chapters still uncounted")
    }
}

import Testing
@testable import GatefoldCore

/// A UI test fails when its app held XCTest's idle wait: a UIKit animation open 10 s or more makes every tap after it
/// wait 60 s (main run 46285674021, job 141417793047: 27 taps, each waiting out its 60 s on the shelf's hidden
/// navigation bar). The app writes each hold it logs to a file; the test reads the file as it ends.
@Suite struct IdleHoldsTests {
    private let bar = "1 open 10 s or more: position 0.30 s from NSPoint: {0, 32} to NSPoint: {0, 0} additive started 2 "
        + "times, stopped 1 open 75.2 s on UIKitNavigationBar (UIKit's), key position, no longer on it, off any "
        + "superlayer, hidden, frame 0,-86 1032x54"
    private let two = "2 open 10 s or more: opacity 0.20 s from 1 to 0 open 12.0 s on UITransitionView<UIWindow (UIKit's) "
        + "at 0,0 1x1; uiFractionalProgress 0.20 s from 0 to 100 open 12.0 s on no layer"

    private func file(_ holds: String...) -> String {
        ([IdleHolds.started] + holds.map { IdleHolds.prefix + $0 }).joined(separator: "\n") + "\n"
    }

    @Test func aHeldAnimationFailsTheTestAndSaysWhichLayer() {
        let verdict = IdleHolds.verdict(file: file(bar), allowed: [:])
        #expect(!verdict.passes, "a hold of 75 s passed: \(verdict.report)")
        #expect(verdict.report.contains("UIKitNavigationBar"), "the report doesn't name the layer: \(verdict.report)")
    }

    @Test func anAppThatHeldNothingPasses() {
        let verdict = IdleHolds.verdict(file: file(), allowed: [:])
        #expect(verdict.passes, "\(verdict.report)")
    }

    /// A guard that never heard from the app proves nothing, so it says so and fails.
    @Test func anAppThatNeverWroteFails() {
        #expect(!IdleHolds.verdict(file: nil, allowed: [:]).passes)
        #expect(!IdleHolds.verdict(file: "", allowed: [:]).passes)
    }

    @Test func eachAnimationInALineIsJudgedOnItsOwn() {
        #expect(IdleHolds.holds(in: file(two)).map(\.owner) == ["UITransitionView", "no layer"])
        let one = IdleHolds.verdict(file: file(two), allowed: ["UITransitionView": "a test's reason"])
        #expect(!one.passes, "the hold on no layer passed: \(one.report)")
    }

    /// A UIKit block animation whose layer was freed before it ever stopped names no view of the app's. The report says
    /// it is UIKit's, on a removed layer, so the next reader looks at what the test did as it began rather than for a
    /// view of Gatefold's (gatefold#856).
    @Test func aHoldOnARemovedLayerSaysItIsUIKitsOnARemovedLayer() {
        let gone = "1 open 10 s or more: position 0.38 s from NSPoint: {0, 172.5} to NSPoint: {0, 0} additive open 14.2 s "
            + "on no layer (its layer, key position, is gone)"
        let verdict = IdleHolds.verdict(file: file(gone), allowed: [:])
        #expect(!verdict.passes, "\(verdict.report)")
        #expect(verdict.report.contains("UIKit's own animation on a layer since removed"), "\(verdict.report)")
        // One merely on no layer of a window's tree is not called removed.
        let other = IdleHolds.verdict(file: file(two), allowed: [:])
        #expect(!other.report.contains("since removed"), "\(other.report)")
    }

    /// A count UIKit stranded and the app put back (main runs 46643836298 and 46676547102, gatefold#856) is no hold:
    /// the verdict passes and still names it, once for each line.
    @Test func aCountPutBackPassesAndIsNamed() {
        let balanced = IdleHolds.balancedPrefix + "effect.keyAmount 0.38 s from 0.5 to nil started 2 times, stopped 1, "
            + "open 11.1 s, its layer (key effect.keyAmount) gone: told XCTest of the 1 stop(s) it was owed"
        let verdict = IdleHolds.verdict(file: IdleHolds.started + "\n" + balanced + "\n", allowed: [:])
        #expect(verdict.passes, "\(verdict.report)")
        #expect(verdict.report == "UIKit stranded XCTest's count and the app put it back: effect.keyAmount 0.38 s from 0.5 "
            + "to nil started 2 times, stopped 1, open 11.1 s, its layer (key effect.keyAmount) gone: told XCTest of the 1 "
            + "stop(s) it was owed", "\(verdict.report)")
        // A hold beside it still fails.
        let both = IdleHolds.verdict(file: IdleHolds.started + "\n" + balanced + "\n" + IdleHolds.prefix + bar + "\n",
                                     allowed: [:])
        #expect(!both.passes, "\(both.report)")
        #expect(both.report.contains("put it back") && both.report.contains("held XCTest's idle wait"), "\(both.report)")
    }

    /// A stop the ledger paired to another copy of its animation (main run 47800162626) is no hold: the verdict passes
    /// and names it. A hold beside it still fails.
    @Test func aLedgerNotePassesAndIsNamed() {
        let note = IdleHolds.notePrefix + "started one copy and stopped another: position 0.20 s from NSPoint: {0, -32} "
            + "to NSPoint: {0, 0} additive open 0.2 s, its block added opacity on UIView<LedgerProbeBar; paired and closed"
        let verdict = IdleHolds.verdict(file: IdleHolds.started + "\n" + note + "\n", allowed: [:])
        #expect(verdict.passes, "\(verdict.report)")
        #expect(verdict.report == "the app's ledger noted: " + note.dropFirst(IdleHolds.notePrefix.count), "\(verdict.report)")
        let both = IdleHolds.verdict(file: IdleHolds.started + "\n" + note + "\n" + IdleHolds.prefix + bar + "\n", allowed: [:])
        #expect(!both.passes, "\(both.report)")
        #expect(both.report.contains("ledger noted") && both.report.contains("held XCTest's idle wait"), "\(both.report)")
    }

    /// An allowed one passes, and is still printed with its reason.
    @Test func anAllowedHoldPassesAndIsPrinted() {
        let verdict = IdleHolds.verdict(file: file(bar), allowed: ["UIKitNavigationBar": "a test's reason"])
        #expect(verdict.passes, "\(verdict.report)")
        #expect(verdict.report.contains("UIKitNavigationBar") && verdict.report.contains("a test's reason"), "\(verdict.report)")
    }

    /// Nothing is allowed today: a UIKit animation open 10 s holds every tap 60 s, whatever it is for. A spinner is
    /// Core Animation's own and never reaches the ledger.
    @Test func nothingIsAllowedToday() {
        #expect(IdleHolds.allowed.isEmpty)
    }
}

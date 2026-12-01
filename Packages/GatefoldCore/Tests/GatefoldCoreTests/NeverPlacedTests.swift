import Testing
@testable import GatefoldCore

/// A jump's chapter that loads but never places its page leaves the page blank: on CI's Duo (run 46322979529) its
/// spread sat hidden at the file's start with its spinner stopped, and nothing more came. The judge calls it after a
/// few seconds with nothing changing, and waits on a page that is still changing however slow.
@Suite struct NeverPlacedTests {
    private let start = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .milliseconds(Int(seconds * 1000)) }

    /// The page as the blank run left it: the jump's file, hidden, no spinner, loaded, at its start.
    private func blank(_ change: (inout NeverPlaced.Look) -> Void = { _ in }) -> NeverPlaced.Look {
        var look = NeverPlaced.Look(file: "h-9.htm.html", hidden: true, spinner: false, loading: false, progress: 1,
                                    width: 4660, height: 543, x: 0, y: 0, webView: 2, place: "h-9.htm.html @0")
        change(&look)
        return look
    }

    @Test func theJumpsChapterShownIsPlaced() {
        var judge = NeverPlaced(file: "h-9.htm.html")
        #expect(judge.note(blank { $0.hidden = false }, at: at(0)) == .placed)
    }

    @Test func aBlankPageThatNeverChangesIsCalledAfterTheBlankLimit() {
        var judge = NeverPlaced(file: "h-9.htm.html")
        #expect(judge.note(blank(), at: at(0)) == .waiting)
        #expect(judge.note(blank(), at: at(2.9)) == .waiting, "called before the blank limit")
        #expect(judge.note(blank(), at: at(3)) == .neverPlaced, "a blank page left blank")
    }

    @Test func anyChangeStartsTheClockAgain() {
        let changes: [(String, (inout NeverPlaced.Look) -> Void)] = [
            ("progress", { $0.progress = 0.5 }), ("loading", { $0.loading = true }), ("size", { $0.width = 932 }),
            ("height", { $0.height = 600 }), ("scroll", { $0.x = 466 }), ("scroll down", { $0.y = 10 }),
            ("web view", { $0.webView = 3 }), ("place", { $0.place = "h-9.htm.html @0.14" }),
            ("file", { $0.file = "h-10.htm.html" }),
        ]
        for (what, change) in changes {
            var judge = NeverPlaced(file: "h-9.htm.html")
            _ = judge.note(blank(), at: at(0))
            _ = judge.note(blank(change), at: at(2))
            #expect(judge.note(blank(change), at: at(4.9)) == .waiting, "a change of \(what) didn't start the clock again")
            #expect(judge.note(blank(change), at: at(5)) == .neverPlaced, "after a change of \(what)")
        }
    }

    @Test func aSpinnerUpIsGivenTheLongerLimit() {
        var judge = NeverPlaced(file: "h-9.htm.html")
        let turning = blank { $0.spinner = true }
        _ = judge.note(turning, at: at(0))
        #expect(judge.note(turning, at: at(59.9)) == .waiting, "a spread loading under its spinner called early")
        #expect(judge.note(turning, at: at(60)) == .neverPlaced)
    }

    @Test func aColdPageProcessStuckAtATenthIsWaitedFor() {
        // A new web view's page process launching on a busy simulator (run 46342268336): the spread hidden under the
        // spinner Readium starts with it, the load at 1/10, nothing changing for up to 5 s, then the page in 100 ms.
        var judge = NeverPlaced(file: "h-9.htm.html")
        let launching = blank { $0.spinner = true; $0.loading = true; $0.progress = 0.1; $0.width = 0; $0.height = 0; $0.place = nil }
        _ = judge.note(launching, at: at(0))
        for second in stride(from: 0.25, through: 7, by: 0.25) {
            #expect(judge.note(launching, at: at(second)) == .waiting, "a page process still launching called never placed at \(second) s")
        }
        _ = judge.note(blank { $0.spinner = true; $0.loading = true; $0.progress = 0.9 }, at: at(7.1))
        #expect(judge.note(blank { $0.hidden = false }, at: at(7.2)) == .placed)
    }

    @Test func theFirstWebViewAfterASimulatorBootIsWaitedFor() {
        // ourostack/swift-toolkit run 46360160297: the first web view after the simulator booted had its page process
        // at 10 s and its load at 1/10, then nothing changed until the page committed at 49.6 s (55.7 s for the same
        // test in that run's full suite). Under its spinner, that is a slow load, not a lost one.
        var judge = NeverPlaced(file: "h-9.htm.html")
        let cold = blank { $0.spinner = true; $0.loading = true; $0.progress = 0.1; $0.width = 0; $0.height = 0; $0.place = nil }
        _ = judge.note(cold, at: at(10))
        for second in stride(from: 10.25, through: 56, by: 0.25) {
            #expect(judge.note(cold, at: at(second)) == .waiting, "a cold first page load called never placed at \(second) s")
        }
        #expect(judge.note(blank { $0.hidden = false }, at: at(56.1)) == .placed)
    }

    @Test func aPageHiddenForAReflowIsWaitedFor() {
        // gatefold probe run 46377326103: a launch on the Duo reflowed for a resize before its page had loaded, and
        // started the reflow again. The page sat hidden and unchanged for 7 s while it did, and was called never placed
        // 3 s in. A reflow hides the page on purpose and shows it when it has laid it out.
        var judge = NeverPlaced(file: "h-5.htm.html")
        let reflowing = blank { $0.file = nil; $0.reflowing = true }
        _ = judge.note(reflowing, at: at(0))
        for second in stride(from: 0.25, through: 10, by: 0.25) {
            #expect(judge.note(reflowing, at: at(second)) == .waiting, "a page hidden for a reflow called never placed at \(second) s")
        }
        // The reflow over and the page still hidden: the clock starts then.
        let after = blank { $0.file = "h-5.htm.html" }
        #expect(judge.note(after, at: at(10.25)) == .waiting)
        #expect(judge.note(after, at: at(13.2)) == .waiting, "called before the blank limit from the reflow's end")
        #expect(judge.note(after, at: at(13.25)) == .neverPlaced)
    }

    @Test func theOldPageStillShownIsNeverCalled() {
        // The jump hasn't taken the page yet: the old chapter is on screen, so nothing is blank.
        var judge = NeverPlaced(file: "h-9.htm.html")
        let old = blank { $0.file = "h-5.htm.html"; $0.hidden = false }
        _ = judge.note(old, at: at(0))
        #expect(judge.note(old, at: at(60)) == .waiting)
    }

    /// gatefold#94 review S4: a reload of the stalled spread (StalledLoads) changes its loading and progress, which is
    /// not the page coming: the clock runs on from when the page first stood still.
    @Test func aStalledSpreadsReloadIsNotProgress() {
        var judge = NeverPlaced(file: "h-9.htm.html")
        let turning = blank { $0.spinner = true; $0.loading = true; $0.progress = 0.1 }
        _ = judge.note(turning, at: at(0))
        #expect(judge.note(turning, at: at(15)) == .waiting)
        // Reloaded: loading again from the start, its progress moving for a moment, then still again.
        _ = judge.note(blank { $0.spinner = true; $0.loading = true; $0.progress = 0; $0.reloads = 1 }, at: at(15.5))
        let reloaded = blank { $0.spinner = true; $0.loading = true; $0.progress = 0.1; $0.reloads = 1 }
        _ = judge.note(reloaded, at: at(16.5))
        #expect(judge.note(reloaded, at: at(59.9)) == .waiting)
        #expect(judge.note(reloaded, at: at(60)) == .neverPlaced, "60 s from when the page first stood still")
    }

    /// A change once the reload has settled is the page moving: the clock starts again.
    @Test func aChangeAfterAReloadSettlesIsProgress() {
        var judge = NeverPlaced(file: "h-9.htm.html")
        let turning = blank { $0.spinner = true; $0.loading = true; $0.progress = 0.1 }
        _ = judge.note(turning, at: at(0))
        _ = judge.note(blank { $0.spinner = true; $0.loading = true; $0.progress = 0; $0.reloads = 1 }, at: at(15))
        let moving = blank { $0.spinner = true; $0.loading = true; $0.progress = 0.6; $0.reloads = 1 }
        _ = judge.note(moving, at: at(30))
        #expect(judge.note(moving, at: at(89.9)) == .waiting)
        #expect(judge.note(moving, at: at(90)) == .neverPlaced)
    }
}

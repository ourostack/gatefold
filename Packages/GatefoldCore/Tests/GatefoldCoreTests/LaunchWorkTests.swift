import Testing
@testable import GatefoldCore

/// The launch's bar: none of Gatefold's own work holds the main thread more than 100 ms in the 5 s after the first
/// frame, when he may already be scrolling the shelf. On CI, the cover decodes, the web warm-up and the curl primer's
/// preferences read were the holds whose stacks were ours (gatefold probe run 46546704347: 10 of 64 samples taken in
/// holds of 1 s or more, beside Metal's shader compiles and the system's own work).
struct LaunchWorkTests {
    @Test func workAfterTheFirstFrameCountsInFull() {
        var work = LaunchWork()
        work.firstFrame(at: 10.0)
        work.did("covers", from: 10.5, to: 10.65)
        #expect(work.longest == .init(name: "covers", atMs: 500, ms: 150))
        #expect(!work.isWithinBar)
    }

    /// Before the first frame is the launch's own time (measured as the time to the first frame), not a hold of the
    /// shelf; work that runs across it counts from the first frame.
    @Test func onlyThePartAfterTheFirstFrameCounts() {
        var work = LaunchWork()
        work.did("before", from: 9.0, to: 9.9)
        work.did("across", from: 9.9, to: 10.08)
        work.firstFrame(at: 10.0)
        #expect(work.pieces == [.init(name: "across", atMs: 0, ms: 80)])
        #expect(work.isWithinBar)
    }

    /// Work starting 5 s or more after the first frame is outside the window; work running across its end counts to it.
    @Test func onlyTheFiveSecondsAfterTheFirstFrameCount() {
        var work = LaunchWork()
        work.firstFrame(at: 10.0)
        work.did("across the end", from: 14.95, to: 15.5)
        work.did("after", from: 15.1, to: 16.0)
        #expect(work.pieces == [.init(name: "across the end", atMs: 4_950, ms: 50)])
    }

    @Test func theLongestPieceIsTheHold() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("a", from: 0.1, to: 0.16)
        work.did("b", from: 0.2, to: 0.301)
        work.did("c", from: 0.4, to: 0.49)
        #expect(work.longest?.name == "b")
        #expect(work.longest?.ms == 101)
        #expect(!work.isWithinBar, "101 ms is over the bar")
    }

    @Test func exactly100msIsWithinTheBar() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("a", from: 1.0, to: 1.1)
        #expect(work.longest?.ms == 100)
        #expect(work.isWithinBar)
    }

    @Test func nothingDoneIsWithinTheBar() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        #expect(work.longest == nil)
        #expect(work.isWithinBar)
        #expect(work.text == "none")
    }

    /// The window closes 5 s after the first frame; before the first frame it hasn't opened.
    @Test func theWindowClosesFiveSecondsAfterTheFirstFrame() {
        var work = LaunchWork()
        #expect(!work.isClosed(at: 100))
        work.firstFrame(at: 10)
        #expect(!work.isClosed(at: 14.99))
        #expect(work.isClosed(at: 15))
    }

    /// The marker's text: the longest first, then the rest by length, each `name:ms@ms after the first frame`.
    @Test func textListsThePiecesLongestFirst() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("covers", from: 0.5, to: 0.6)
        work.did("web view", from: 0.7, to: 1.0)
        #expect(work.text == "web view:300@700, covers:100@500")
    }

    /// The bar is on the main thread's CPU time when the machine is short of CPUs: on a runner at load 44 on 3 CPUs,
    /// the warm-up's page load held main 137 ms of wall time, against 4 to 18 ms in the shard's other launches (main
    /// run 46580762257). Main waiting for a CPU there is the runner's, not ours: logged as starved, never over the bar.
    @Test func aPieceStarvedOfTheCPUIsNotOverTheBar() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("page", from: 0.5, to: 0.65, cpu: 0.002, load: 44, cpus: 3)
        #expect(work.isWithinBar, "150 ms of wall time with 2 ms on the CPU, at load 44 on 3 CPUs, is the runner's")
        #expect(work.starved.map(\.name) == ["page"])
        #expect(work.overBar.isEmpty)
        #expect(work.longest?.ms == 150, "the longest hold stays wall time: what he feels")
    }

    /// With CPUs to spare, main waiting is ours: a blocking read, a lock, a call into another process. He feels it all.
    @Test func aPieceWaitingWithCPUsToSpareIsOverTheBar() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("read", from: 0.5, to: 0.65, cpu: 0.002, load: 2.5, cpus: 10)
        #expect(!work.isWithinBar)
        #expect(work.overBar.map(\.name) == ["read"])
        #expect(work.starved.isEmpty)
    }

    @Test func aLoadAsHighAsTheCPUsIsShortOfThem() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("page", from: 0.5, to: 0.65, cpu: 0.01, load: 3, cpus: 3)
        #expect(work.starved.map(\.name) == ["page"])
        work.did("read", from: 0.7, to: 0.85, cpu: 0.01, load: 2.99, cpus: 3)
        #expect(work.overBar.map(\.name) == ["read"])
    }

    @Test func aPieceThatSpinsTheCPUIsOverTheBarHoweverShortTheCPUs() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("covers", from: 0.5, to: 0.65, cpu: 0.15, load: 44, cpus: 3)
        work.did("more covers", from: 0.7, to: 0.85, cpu: 0.15, load: 1, cpus: 3)
        #expect(!work.isWithinBar)
        #expect(work.overBar.map(\.name) == ["covers", "more covers"])
        #expect(work.starved.isEmpty)
    }

    /// Clipped to the window, a piece keeps its share of its CPU time.
    @Test func aClippedPieceKeepsItsShareOfItsCPU() {
        var work = LaunchWork()
        work.did("across", from: 9.8, to: 10.2, cpu: 0.4, load: 1, cpus: 3)
        work.firstFrame(at: 10.0)
        #expect(work.pieces == [.init(name: "across", atMs: 0, ms: 200, cpuMs: 200, load: 1, cpus: 3)])
    }

    /// With its CPU time, each piece is `name:wall/cpu load L/N@at`: the evidence for any excuse.
    @Test func textGivesEachPiecesCPUTimeAndTheLoad() {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        work.did("page", from: 0.5, to: 0.65, cpu: 0.012, load: 44.06, cpus: 3)
        work.did("covers", from: 0.7, to: 0.75)
        #expect(work.text == "page:150/12 load 44.1/3@500, covers:50@700")
        #expect(work.starvedText == "page 150 ms, 12 ms of CPU, load 44.1 on 3 CPUs")
    }

    @Test func theFirstFrameIsTakenOnce() {
        var work = LaunchWork()
        work.firstFrame(at: 10)
        work.firstFrame(at: 20)
        work.did("a", from: 12, to: 12.05)
        #expect(work.pieces.map(\.atMs) == [2_000])
    }
}

/// Our own work before the first frame: from the app entering to the first frame, the launch's work that is ours, held
/// to 50 ms (`beforeBarMs`). The time to the first frame on CI is mostly the test harness's (XCUITest's accessibility
/// start, CI's log stream), so the bar is on our own pieces, not on the whole time.
struct LaunchWorkBeforeTheFirstFrameTests {
    @Test func workBeforeTheFirstFrameIsListedInTheOrderItRan() {
        var work = LaunchWork()
        work.did("model", from: 9.9, to: 9.93, cpu: 0.02, load: 1, cpus: 4)
        work.did("app init", from: 9.8, to: 9.81, cpu: 0.01, load: 1, cpus: 4)
        work.firstFrame(at: 10.0)
        #expect(work.beforeFirstFrame.map(\.name) == ["app init", "model"])
        #expect(work.beforeFirstFrame.map(\.atMs) == [-200, -100])
        #expect(work.ownMsBeforeFirstFrame == 40, "wall time with CPUs to spare")
    }

    /// Short of CPUs, as CI's runner is through a launch, a piece counts its CPU time: the rest is main waiting for one.
    @Test func shortOfCPUsAPieceCountsItsCPUTime() {
        var work = LaunchWork()
        work.did("model", from: 9.9, to: 9.99, cpu: 0.02, load: 40, cpus: 3)
        work.firstFrame(at: 10.0)
        #expect(work.ownMsBeforeFirstFrame == 20)
    }

    /// A piece run inside another is listed for its share, and counted once, in the one around it.
    @Test func aPieceInsideAnotherCountsOnce() {
        var work = LaunchWork()
        work.did("model > book opener", from: 9.91, to: 9.94, within: true)
        work.did("model", from: 9.9, to: 9.95)
        work.firstFrame(at: 10.0)
        #expect(work.ownMsBeforeFirstFrame == 50)
        #expect(work.beforeFirstFrame.map(\.name) == ["model", "model > book opener"])
    }

    /// Only the part before the first frame counts here; the part after counts against the shelf's bar.
    @Test func aPieceAcrossTheFirstFrameCountsItsPartBefore() {
        var work = LaunchWork()
        work.did("across", from: 9.96, to: 10.04, cpu: 0.08, load: 1, cpus: 4)
        work.firstFrame(at: 10.0)
        #expect(work.beforeFirstFrame == [.init(name: "across", atMs: -40, ms: 40, cpuMs: 40, load: 1, cpus: 4)])
        #expect(work.pieces.map(\.ms) == [40])
    }

    @Test func fiftyMillisecondsIsWithinTheBarAndFiftyOneIsNot() {
        var work = LaunchWork()
        work.did("model", from: 9.0, to: 9.05)
        work.firstFrame(at: 10.0)
        #expect(work.isWithinBarBeforeFirstFrame)
        work.did("more", from: 9.1, to: 9.101)
        #expect(work.ownMsBeforeFirstFrame == 51)
        #expect(!work.isWithinBarBeforeFirstFrame)
    }

    /// Before the first frame is known nothing is before it.
    @Test func nothingIsBeforeAFirstFrameNotYetShown() {
        var work = LaunchWork()
        work.did("model", from: 9.0, to: 9.05)
        #expect(work.beforeFirstFrame.isEmpty)
        #expect(work.ownMsBeforeFirstFrame == 0)
    }

    /// The marker's text: what counts, then each piece in the order it ran, `name:wall/cpu load L/N@-ms before`.
    @Test func beforeTextGivesTheCountThenEachPiece() {
        var work = LaunchWork()
        work.did("app init", from: 9.8, to: 9.81)
        work.did("model > library", from: 9.905, to: 9.91, cpu: 0.004, load: 40, cpus: 3, within: true)
        work.did("model", from: 9.9, to: 9.93, cpu: 0.02, load: 40, cpus: 3)
        work.firstFrame(at: 10.0)
        #expect(work.beforeText == "30|app init:10@-200, model:30/20 load 40.0/3@-100, model > library:5/4 load 40.0/3@-95")
        #expect(LaunchWork().beforeText == "0|none")
    }
}

/// The web warm-up waits for the shelf to go quiet after the first frame: main ran under 100 ms of the last 500 ms.
struct ShelfQuietTests {
    @Test func aShelfThatRanLittleIsQuietHalfASecondAfterTheFirstFrame() {
        var quiet = ShelfQuiet(firstFrameMs: 1_000)
        quiet.ran(from: 1_100, to: 1_120)
        #expect(!quiet.isQuiet(at: 1_400), "not half a second since the first frame")
        #expect(quiet.isQuiet(at: 1_500))
    }

    @Test func aBusyShelfIsNotQuiet() {
        var quiet = ShelfQuiet(firstFrameMs: 0)
        quiet.ran(from: 100, to: 300)
        #expect(!quiet.isQuiet(at: 500))
        #expect(!quiet.isQuiet(at: 700), "100 ms of the last 500 is not under 100")
        #expect(quiet.isQuiet(at: 800), "nothing ran from 300 to 800")
    }

    /// Main's short turns add up: 30 turns of 5 ms in half a second is 150 ms, not quiet.
    @Test func manyShortTurnsAddUp() {
        var quiet = ShelfQuiet(firstFrameMs: 0)
        for start in stride(from: 1_000, to: 1_500, by: 16) { quiet.ran(from: start, to: start + 5) }
        #expect(!quiet.isQuiet(at: 1_500))
    }

    /// A run across the window's start counts only its part inside.
    @Test func aRunAcrossTheWindowsStartCountsItsPartInside() {
        var quiet = ShelfQuiet(firstFrameMs: 0)
        quiet.ran(from: 0, to: 590)
        #expect(quiet.isQuiet(at: 1_000), "90 ms of 500 to 1000")
        #expect(!quiet.isQuiet(at: 900), "190 ms of 400 to 900")
    }

    /// However busy the shelf, the warm-up starts 2 s after the first frame: his first tap is usually later.
    @Test func aShelfNeverQuietGetsItsTurnTwoSecondsAfterTheFirstFrame() {
        var quiet = ShelfQuiet(firstFrameMs: 1_000)
        quiet.ran(from: 1_000, to: 9_000)
        #expect(!quiet.isQuiet(at: 2_999))
        #expect(quiet.isQuiet(at: 3_000))
    }
}

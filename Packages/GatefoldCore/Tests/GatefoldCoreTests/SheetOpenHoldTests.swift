import Testing
@testable import GatefoldCore

/// Counts-only telemetry for a sheet's open (gatefold#1122): the longest gap between frames in the 1.5 s after he asks
/// for a sheet, bucketed. On CI's simulator Search's first open in a launch held main 100 to 340 ms longer than its
/// repeats, nearly all of it Swift's runtime answering conformance questions about types it hadn't met, at about 1.4
/// ms each (probe runs 47763684711, 47768287691); only a device can say what he feels.
struct SheetOpenHoldTests {
    @Test func theBucketsAreFiftyMillisecondsWideUpToTwoHundred() {
        #expect(SheetOpenHold.bucket(ms: 0) == "lt50")
        #expect(SheetOpenHold.bucket(ms: 49) == "lt50")
        #expect(SheetOpenHold.bucket(ms: 50) == "50_100")
        #expect(SheetOpenHold.bucket(ms: 100) == "100_150")
        #expect(SheetOpenHold.bucket(ms: 150) == "150_200")
        #expect(SheetOpenHold.bucket(ms: 200) == "200_300")
        #expect(SheetOpenHold.bucket(ms: 300) == "300_500")
        #expect(SheetOpenHold.bucket(ms: 500) == "500_1000")
        #expect(SheetOpenHold.bucket(ms: 999) == "500_1000")
        #expect(SheetOpenHold.bucket(ms: 1_000) == "ge1000")
    }

    /// The window opens when he asks, so the wait before the first frame counts; the longest gap is kept.
    @Test func theLongestGapFromTheAskIsKept() {
        var hold = SheetOpenHold(asked: 10.0)
        hold.frame(at: 10.32)   // 320 ms: the first open's build
        hold.frame(at: 10.336)
        hold.frame(at: 10.45)   // 114 ms
        #expect(hold.longestMs == 320)
        #expect(!hold.isOver)
        #expect(hold.longestMsToSend == nil, "not sent before the window is over")
        for sixtieth in 1...70 { hold.frame(at: 10.45 + Double(sixtieth) / 60) }
        #expect(hold.isOver)
        #expect(hold.longestMsToSend == 320)
    }

    /// Frames after the window don't count.
    @Test func theFirstFrameAfterTheWindowEndsIt() {
        var hold = SheetOpenHold(asked: 0)
        hold.frame(at: 1.4)
        hold.frame(at: 1.6)
        #expect(hold.isOver)
        hold.frame(at: 5.0)
        #expect(hold.longestMsToSend == 1_400)
    }

    /// The app left the screen inside the window: its gap is the time away, so nothing is sent.
    @Test func leavingTheScreenSendsNothing() {
        var hold = SheetOpenHold(asked: 0)
        hold.frame(at: 0.1)
        hold.left()
        #expect(hold.isOver)
        #expect(hold.longestMsToSend == nil)
    }

    /// Which open of the launch it was: the first of its sheet, and the first sheet of any kind.
    @Test func theLaunchTallyTellsFirstOpensApart() {
        var tally = SheetOpenHold.Tally()
        #expect(tally.asked("search") == (firstOfSheet: true, firstSheet: true))
        #expect(tally.asked("search") == (firstOfSheet: false, firstSheet: false))
        #expect(tally.asked("contents") == (firstOfSheet: true, firstSheet: false))
        #expect(tally.asked("contents") == (firstOfSheet: false, firstSheet: false))
    }
}

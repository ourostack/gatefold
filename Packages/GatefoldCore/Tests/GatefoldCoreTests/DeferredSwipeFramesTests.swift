import GatefoldCore
import Testing

/// A swipe whose turn waits for Readium shows the page flat until the turn goes, then a leaf that runs to the far side.
@Suite struct DeferredSwipeFramesTests {
    private func record(forward: Bool = true, _ frames: [DeferredSwipeFrames.Frame]) -> DeferredSwipeFrames {
        var r = DeferredSwipeFrames(forward: forward)
        for f in frames { r.add(f) }
        return r
    }

    private func flats(_ n: Int) -> [DeferredSwipeFrames.Frame] { Array(repeating: .flat, count: n) }

    @Test func aFlatWaitThenAWholeTurnIsWhole() {
        let r = record(flats(30) + [.lift] + flats(20) + [.turn, .leaf(0.95), .leaf(0.7), .leaf(0.4), .leaf(0.1), .leaf(0.0)] + flats(2))
        #expect(r.leafBeforeTurn == 0)
        #expect(r.longestStand == 0)
        #expect(r.framesBack == 0)
        #expect(r.finished)
        #expect(r.whole)
        #expect(r.sequence == "flat 30, lift, flat 20, turn, leaf 0.95→0.00 5, flat 2")
    }

    @Test func aLeafLiftedWhileTheTurnWaitsIsNotWhole() {
        let r = record(flats(3) + [.leaf(0.9), .leaf(0.8), .lift, .leaf(0.8), .leaf(0.8), .turn, .leaf(0.5), .leaf(0.0)])
        #expect(r.leafBeforeTurn == 4)
        #expect(!r.whole)
    }

    @Test func aLeafThatStandsMidPageIsFrozen() {
        let stood = Array(repeating: DeferredSwipeFrames.Frame.leaf(0.5), count: DeferredSwipeFrames.standLimit + 2)
        let r = record([.lift, .turn, .leaf(0.9)] + stood + [.leaf(0.0)])
        #expect(r.longestStand == DeferredSwipeFrames.standLimit + 1)
        #expect(!r.whole)
    }

    /// A tap's turn lifts the corner up and in, then sweeps: the leaf may rest there a frame or two between.
    @Test func aLeafThatRestsAFrameOrTwoIsNotFrozen() {
        let r = record([.lift, .turn, .leaf(1.0), .leaf(0.8), .leaf(0.8), .leaf(0.8), .leaf(0.3), .leaf(-0.1)])
        #expect(r.longestStand == 2)
        #expect(r.whole)
    }

    @Test func aLeafThatGoesBackSnapsBack() {
        let r = record([.lift, .turn, .leaf(0.9), .leaf(0.6), .leaf(0.8), .leaf(1.0)] + flats(2))
        #expect(r.framesBack == 2)
        #expect(!r.finished)
        #expect(!r.whole)
    }

    @Test func aTurnBackRunsTheOtherWay() {
        let r = record(forward: false, [.lift, .turn, .leaf(0.05), .leaf(0.5), .leaf(1.0)])
        #expect(r.framesBack == 0)
        #expect(r.finished)
        #expect(r.whole)
    }

    @Test func aTurnThatNeverWentIsNotWhole() {
        let r = record(flats(10) + [.lift] + flats(10))
        #expect(!r.finished)
        #expect(!r.whole)
    }
}

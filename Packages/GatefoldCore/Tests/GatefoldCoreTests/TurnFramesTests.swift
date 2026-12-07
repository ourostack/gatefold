import Testing
@testable import GatefoldCore

/// Turns and leaves made up for the test: the counts a `gatefold_turn_frames` summary sends, by the names it sends them.
struct TurnFramesTests {
    /// Every field the event sends, and no other: a new one is a new thing sent about him, so it is added here on purpose.
    @Test func aSummarySendsOnlyTheseCounts() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 80)
        var keys: Set<String> = ["turns", "leaf_ready", "leaf_making", "leaf_absent",
                                 "leaf_ms_lt25", "leaf_ms_25_50", "leaf_ms_50_100", "leaf_ms_ge100",
                                 "drawn_metal", "drawn_swiftui", "drawn_fade"]
        for kind in ["first", "tap", "swipe"] {
            for bucket in ["lt50", "50_100", "100_200", "200_400", "ge400"] { keys.insert("\(kind)_\(bucket)") }
        }
        #expect(Set(frames.take().fields.keys) == keys)
    }

    /// Each turn counts its leaf as it began; each leaf pictured counts main's time for it, and leaves are not turns.
    @Test func turnsCountTheirLeafAsTheyBeganAndEachLeafsTime() {
        var frames = TurnFrames()
        frames.addLeaf(mainMs: 24)
        frames.addLeaf(mainMs: 40)
        frames.addLeaf(mainMs: 66)
        frames.addLeaf(mainMs: 642)
        #expect(frames.add(.tap, longestMs: 80, leaf: .ready) == nil)
        #expect(frames.add(.tap, longestMs: 90, leaf: .making) == nil)
        #expect(frames.add(.swipe, longestMs: 70, leaf: .absent) == nil)
        #expect(frames.add(.tap, longestMs: 60) == nil, "a turn told nothing had no leaf")
        let f = frames.take().fields
        #expect(f["leaf_ready"] == 1)
        #expect(f["leaf_making"] == 1)
        #expect(f["leaf_absent"] == 2)
        #expect(f["leaf_ms_lt25"] == 1)
        #expect(f["leaf_ms_25_50"] == 1)
        #expect(f["leaf_ms_50_100"] == 1)
        #expect(f["leaf_ms_ge100"] == 1)
        #expect(f["turns"] == 4, "leaves are not turns")
        #expect(f["first_50_100"] == 1)
        #expect(f["tap_50_100"] == 2, "the second and fourth: 90 and 60 ms")
        #expect(f["swipe_50_100"] == 1)
        #expect(f["tap_lt50"] == 0)
    }

    /// A leaf's bucket starts at its lower bound: 25 ms is 25-50, 50 is 50-100, 100 is 100 or more.
    @Test func aLeafsTimeFallsInTheBucketItStarts() {
        #expect(TurnFrames.leafBucket(ms: 0) == .under25)
        #expect(TurnFrames.leafBucket(ms: 24) == .under25)
        #expect(TurnFrames.leafBucket(ms: 25) == .to50)
        #expect(TurnFrames.leafBucket(ms: 50) == .to100)
        #expect(TurnFrames.leafBucket(ms: 99) == .to100)
        #expect(TurnFrames.leafBucket(ms: 100) == .over100)
    }

    /// A leaf alone never sends a summary, and is sent with the next one.
    @Test func leavesWaitForTheTurnsSummary() {
        var frames = TurnFrames()
        for _ in 0..<(TurnFrames.batch * 2) { frames.addLeaf(mainMs: 40) }
        for _ in 1..<TurnFrames.batch { #expect(frames.add(.tap, longestMs: 20) == nil) }
        let batch = frames.add(.tap, longestMs: 20)
        #expect(batch?.turns == TurnFrames.batch)
        #expect(batch?.fields["leaf_ms_25_50"] == TurnFrames.batch * 2)
        #expect(frames.take().fields["leaf_ms_25_50"] == 0, "sent with the batch: nothing left")
    }

    /// Turns are counted by what drew them (gatefold#1048): a curl drawn by SwiftUI is one that came before the Metal
    /// layer's pipeline. A turn that neither curled nor faded is a turn, and no drawer's.
    @Test func turnsAreCountedByWhatDrewThem() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 30, drawn: .swiftui)
        frames.add(.tap, longestMs: 30, drawn: .metal)
        frames.add(.swipe, longestMs: 30, drawn: .metal)
        frames.add(.tap, longestMs: 30, drawn: .fade)
        frames.add(.tap, longestMs: 30)
        let f = frames.take().fields
        #expect(f["drawn_metal"] == 2)
        #expect(f["drawn_swiftui"] == 1)
        #expect(f["drawn_fade"] == 1)
        #expect(f["turns"] == 5)
    }

    /// The install's first curl says whether SwiftUI drew it, before the Metal pipeline (gatefold#1048), in its summary
    /// alone. A fade or a turn that didn't curl says nothing, and no other summary carries it.
    @Test func theInstallsFirstCurlSaysWhetherSwiftUIDrewIt() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 30, drawn: .swiftui)
        #expect(frames.take().firstCurlFellBack == nil, "not the install's first curl")
        frames.add(.tap, longestMs: 30, drawn: .fade, firstCurlOfInstall: true)
        frames.add(.tap, longestMs: 30, firstCurlOfInstall: true)
        #expect(frames.take().firstCurlFellBack == nil, "neither curled")
        frames.add(.tap, longestMs: 900, drawn: .swiftui, firstCurlOfInstall: true)
        frames.add(.tap, longestMs: 30, drawn: .metal)
        #expect(frames.take().firstCurlFellBack == true)
        #expect(frames.take().firstCurlFellBack == nil, "sent once")
        frames.add(.swipe, longestMs: 60, drawn: .metal, firstCurlOfInstall: true)
        #expect(frames.take().firstCurlFellBack == false)
    }
}

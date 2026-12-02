import Foundation
import Testing
@testable import Gatefold

/// The turn's frame watch runs on every device now (`TurnFrames` telemetry): its display link must run only while a
/// turn is under way, never while he reads.
@MainActor @Suite(.serialized) struct FrameWatchTests {
    /// A turn that ends stops its watch, and the watch hands back the turn's longest frame.
    @Test func aWatchStopsWhenItsTurnEnds() async {
        let watch = FrameWatch()
        watch.start()
        #expect(watch.isRunning)
        try? await Task.sleep(for: .milliseconds(200))
        let longest = watch.stop(counting: false)
        #expect(!watch.isRunning)
        #expect(longest != nil, "frames came while it ran")
        #expect(watch.stop(counting: false) == nil, "stopped once: nothing more to hand back")
    }

    /// A turn that never ends (the book closed mid-turn and nothing set it down) doesn't leave the display link
    /// running: the watch stops itself at its cap, and the turn isn't counted.
    @Test func aWatchWhoseTurnNeverEndsStopsAtItsCap() async {
        let watch = FrameWatch(cap: 0.2)
        watch.start()
        try? await Task.sleep(for: .milliseconds(600))
        #expect(!watch.isRunning, "still running \(0.6) s into a watch capped at 0.2 s")
        #expect(watch.stop(counting: false) == nil)
    }
}

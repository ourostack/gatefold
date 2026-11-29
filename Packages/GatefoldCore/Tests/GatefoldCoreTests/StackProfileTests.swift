import Testing
@testable import GatefoldCore

/// Made-up stacks, innermost frame first, as the app's main-thread profiler symbolizes them.
struct StackProfileTests {
    let idle = ["mach_msg2_trap", "__CFRunLoopServiceMachPort", "__CFRunLoopRun", "UIApplicationMain"]
    let turn = ["memcpy", "ReaderHostController.renderedSnapshot", "ReaderHostController.prepareTurn", "UIApplicationMain"]
    let layout = ["CALayer.layoutSublayers", "ReaderHostController.prepareTurn", "UIApplicationMain"]

    @Test func idleSamplesAreCountedButNotRanked() {
        let p = StackProfile(samples: [idle, idle, turn], every: 0.002)
        #expect(p.samples == 3)
        #expect(p.busy == 1)
        #expect(p.inclusive.first { $0.name == "mach_msg2_trap" } == nil)
    }

    /// A function counts once a sample however often it recurs in the stack, and its time is samples times the gap.
    @Test func inclusiveCountsEachFunctionOncePerSample() {
        let recursive = ["f", "f", "f", "UIApplicationMain"]
        let p = StackProfile(samples: [turn, layout, recursive], every: 0.002)
        let prepare = p.inclusive.first { $0.name == "ReaderHostController.prepareTurn" }
        #expect(prepare?.samples == 2)
        #expect(prepare?.ms == 4)
        #expect(p.inclusive.first { $0.name == "f" }?.samples == 1)
        #expect(p.inclusive.first?.name == "UIApplicationMain")
    }

    @Test func selfIsTheInnermostFrame() {
        let p = StackProfile(samples: [turn, turn, layout], every: 0.002)
        #expect(p.selfTime.first?.name == "memcpy")
        #expect(p.selfTime.first?.samples == 2)
    }

    /// The text the app writes: a header, then the top inclusive and self rows.
    @Test func theTextLeadsWithItsCounts() {
        let text = StackProfile(samples: [idle, turn], every: 0.002).text(top: 2)
        let lines = text.split(separator: "\n").map(String.init)
        #expect(lines.first == "samples 2 busy 1 every 2.0 ms")
        #expect(lines.contains("inclusive"))
        #expect(lines.contains("self"))
        #expect(lines.contains("  1 2 ms memcpy"))
    }
}

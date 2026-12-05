import Testing
@testable import GatefoldCore

/// Made-up stacks, innermost frame first, as the app's main-thread profiler symbolizes them.
struct StackProfileTests {
    /// Main waiting in its run loop, as sampled: the trap, then mach_msg's own frames, then the run loop's wait.
    let idle = ["mach_msg2_trap", "mach_msg2_internal", "mach_msg_overwrite", "mach_msg", "__CFRunLoopServiceMachPort",
                "__CFRunLoopRun", "UIApplicationMain"]
    let turn = ["memcpy", "ReaderHostController.renderedSnapshot", "ReaderHostController.prepareTurn", "UIApplicationMain"]
    let layout = ["CALayer.layoutSublayers", "ReaderHostController.prepareTurn", "UIApplicationMain"]

    /// Main waiting on another process for an answer (the render server for a snapshot) is held, not idle: only a
    /// wait in the run loop is idle.
    @Test func aWaitOutsideTheRunLoopIsBusy() {
        let snapshot = ["mach_msg2_trap", "mach_msg2_internal", "mach_msg_overwrite", "mach_msg",
                        "CARenderServerCaptureDisplayLayerWithTransformTimeOffsetAndFlags_", "CARenderServerSnapshot",
                        "ReaderHostController.beginReflow", "UIApplicationMain"]
        let p = StackProfile(samples: [snapshot, idle], every: 0.002)
        #expect(p.busy == 1)
        #expect(p.inclusive.first { $0.name == "ReaderHostController.beginReflow" }?.samples == 1)
    }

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

    /// A list of our own functions alone, by inclusive time, so the app's work isn't lost under the system's frames.
    @Test func oursListsOnlyTheAppsFunctions() {
        let ours = ["memcpy (libsystem_platform.dylib)", "ReaderHostController.renderedSnapshot (Gatefold.debug.dylib)",
                    "ReaderHostController.prepareTurn (Gatefold.debug.dylib)", "UIApplicationMain (UIKitCore)"]
        let text = StackProfile(samples: [ours, ours, idle], every: 0.002).text(top: 5, ours: "(Gatefold")
        let lines = text.split(separator: "\n").map(String.init)
        let start = try! #require(lines.firstIndex(of: "ours"))
        let section = lines[(start + 1)...].prefix { $0.hasPrefix("  ") }
        #expect(section.count == 2)
        #expect(section.allSatisfy { $0.contains("(Gatefold") })
        #expect(section.first == "  2 4 ms ReaderHostController.prepareTurn (Gatefold.debug.dylib)")
    }

    /// The longest unbroken runs of busy samples (main held), longest first, each with where it starts and its own
    /// rows: what held main for the long frame, not the whole log's sum.
    @Test func holdsAreTheLongestBusyRuns() {
        let p = StackProfile(samples: [turn, idle, layout, layout, layout, idle, turn, turn], every: 0.002)
        #expect(p.holds.map(\.samples) == [3, 2, 1])
        #expect(p.holds.first?.start == 2)
        #expect(p.holds.first?.profile.inclusive.first { $0.name == "CALayer.layoutSublayers" }?.samples == 3)
        let text = p.text(top: 3, holds: 1)
        #expect(text.contains("hold 1: 6 ms from 4 ms"))
    }

    /// Who called a chosen function: the distinct stacks that hold it, most common first, each from it out to the
    /// stack's root, so a system function's cost leads back to our code.
    @Test func pathsLeadFromAFunctionToItsCallers() {
        let viaTap = ["keyboard", "becomeFirstResponder", "tapped", "UIApplicationMain"]
        let viaLand = ["keyboard", "becomeFirstResponder", "landed", "UIApplicationMain"]
        let p = StackProfile(samples: [viaTap, viaTap, viaLand, turn], every: 0.002)
        let paths = p.paths(through: "becomeFirstResponder")
        #expect(paths.map(\.samples) == [2, 1])
        #expect(paths.first?.frames == ["becomeFirstResponder", "tapped", "UIApplicationMain"])
        let text = p.text(top: 3, paths: ["becomeFirstResponder"])
        #expect(text.contains("paths through becomeFirstResponder"))
        #expect(text.contains("  2 4 ms becomeFirstResponder < tapped < UIApplicationMain"))
    }

    /// What a chosen function was doing: the frames inside its innermost call, commonest first, so a system
    /// function's cost (a layout pass) leads to the view or code it ran.
    @Test func beneathLeadsFromAFunctionToWhatItRan() {
        let reader = ["memcpy", "ReaderView.layoutSubviews", "layoutSublayersOfLayer", "Window.layoutSubviews",
                      "layoutSublayersOfLayer", "CATransaction.flush", "UIApplicationMain"]
        let shelf = ["ShelfView.layoutSubviews", "layoutSublayersOfLayer", "CATransaction.flush", "UIApplicationMain"]
        let p = StackProfile(samples: [reader, reader, shelf, turn], every: 0.002)
        let beneath = p.beneath("layoutSublayersOfLayer", depth: 2)
        #expect(beneath.map(\.samples) == [2, 1])
        #expect(beneath.first?.frames == ["layoutSublayersOfLayer", "ReaderView.layoutSubviews", "memcpy"])
        let text = p.text(top: 3, beneath: ["layoutSublayersOfLayer"])
        #expect(text.contains("beneath layoutSublayersOfLayer"))
        #expect(text.contains("  2 4 ms layoutSublayersOfLayer > ReaderView.layoutSubviews > memcpy"))
    }

    /// Where a hold's time went, in parts that add up to its clock time: each busy sample is named by the first phase
    /// whose mark one of its frames holds, the rest "other"; time the process wasn't run (the gap between two samples
    /// past one interval) is "not run". The hold is also laid out in time, a line for each 100 ms.
    @Test func aHoldsPartsAddUpToItsTime() {
        let jump = ["memcpy", "EPUBNavigatorViewController.go", "UIApplicationMain"]
        let render = ["RB.display", "ReaderScreenV4body", "ViewGraphRootValueUpdater.render", "UIApplicationMain"]
        let times = [0.000, 0.002, 0.004, 0.006, 0.106, 0.108, 0.110, 0.112]
        let p = StackProfile(samples: [idle, jump, jump, layout, render, render, turn, idle], every: 0.002, times: times)
        let phases = [StackProfile.Phase("Readium move", ["EPUBNavigatorViewController"]),
                      StackProfile.Phase("reader screen render", ["ReaderScreenV4body"])]
        let hold = try! #require(p.holds.first)
        #expect(hold.ms == 110)
        let parts = p.parts(of: hold, phases)
        #expect(parts == [.init(name: "not run", ms: 98), .init(name: "Readium move", ms: 4),
                          .init(name: "other", ms: 4), .init(name: "reader screen render", ms: 4)])
        #expect(parts.reduce(0) { $0 + $1.ms } == hold.ms)
        let text = p.text(top: 3, holds: 1, phases: phases)
        #expect(text.contains("  parts: not run 98, Readium move 4, other 4, reader screen render 4 (110 ms)"))
        #expect(text.contains("  at 2 ms: not run 98, Readium move 4, other 2"))
        #expect(text.contains("  at 102 ms: reader screen render 4, other 2"))
        #expect(text.contains("holds over 50 ms: 1, 110 ms: not run 98, Readium move 4, other 4, reader screen render 4"))
    }

    /// A phase can name frames that don't count for it: every sample runs through the app's own entry point, so
    /// "ours" that matched it would take every sample no earlier phase took (the census in run 46324053788).
    @Test func aPhasesExceptionsDontLabelASample() {
        let main = "$s8Gatefold0A3AppV5$mainyyFZ (Gatefold.debug.dylib)"
        let commit = ["memcpy", "_ZN2CA11Transaction6commitEv (QuartzCore)", main]
        let ours = ["memcpy", "$s8Gatefold11ReaderModelC2go (Gatefold.debug.dylib)", main]
        let p = StackProfile(samples: [idle, commit, commit, ours, idle], every: 0.002)
        let phases = [StackProfile.Phase("ours (other)", ["(Gatefold"], except: ["$main", "_entry_point"]),
                      StackProfile.Phase("Core Animation commit", ["CA11Transaction6commit"])]
        let hold = try! #require(p.holds.first)
        #expect(p.parts(of: hold, phases) == [.init(name: "Core Animation commit", ms: 4), .init(name: "ours (other)", ms: 2)])
    }

    /// With each sample's time, a hold is as long as the clock says: when the whole process isn't run (a loaded
    /// machine), the sampler isn't either, and the samples on either side of that stall are one hold, as long as it.
    @Test func aHoldWithTimesIsAsLongAsTheClockSays() {
        let times = [0.000, 0.002, 0.004, 0.504, 0.506, 0.508]
        let p = StackProfile(samples: [idle, layout, layout, layout, idle, turn], every: 0.002, times: times)
        #expect(p.holds.first?.samples == 3)
        #expect(p.holds.first?.ms == 504)
        #expect(p.holds.first?.startMs == 2)
        #expect(p.text(top: 3, holds: 1).contains("hold 1: 504 ms from 2 ms"))
    }

    /// Ranked by time, a stalled hold of few samples comes before a longer run of samples that took less time.
    @Test func holdsWithTimesAreRankedByTime() {
        let times = [0.000, 0.300, 0.302, 0.304, 0.306, 0.308, 0.310]
        let p = StackProfile(samples: [turn, turn, idle, layout, layout, layout, layout], every: 0.002, times: times)
        #expect(p.holds.map(\.samples) == [2, 4])
    }

    /// XCTest's own look at the app (its accessibility snapshot, which a tap or a query takes) is no work of his:
    /// each hold says how much of it is XCTest's, and so does the log.
    @Test func xcTestsSnapshotIsCountedApart() {
        let snapshot = ["AccessibilityNode.resolvedAttributedTexts (SwiftUI)",
                        "-[NSObject(UIAccessibilityAutomation) _accessibilityUserTestingSnapshotWithOptions:] (UIAccessibility)",
                        "-[XCTElementSnapshotRequest loadSnapshotAndReturnError:] (XCTAutomationSupport)", "UIApplicationMain"]
        let p = StackProfile(samples: [snapshot, snapshot, layout, idle, turn], every: 0.002)
        #expect(p.xcTest == 2)
        #expect(p.holds.first?.profile.xcTest == 2)
        let text = p.text(top: 3, holds: 1)
        #expect(text.contains("xctest 2 of 4 busy samples are XCTest's snapshot"))
        #expect(text.contains("hold 1: 6 ms from 0 ms, 2 samples XCTest's"))
    }

    /// A profile's text read back by a UI test: the ms of its listed paths through one function that pass through
    /// another (a picture's upload under the curl's shader), and none from another list or a path that doesn't.
    @Test func aTextsPathsThroughAFunctionAreReadBackByCaller() {
        let viaShader = ["upload", "imagePrepare", "shaderPrepare", "display", "UIApplicationMain"]
        let viaFill = ["upload", "imagePrepare", "addTexture", "display", "UIApplicationMain"]
        let text = StackProfile(samples: [viaShader, viaShader, viaShader, viaFill, turn], every: 0.002)
            .text(top: 3, paths: ["imagePrepare", "display"])
        #expect(StackProfile.ms(inText: text, through: "imagePrepare", via: "shaderPrepare") == 6)
        #expect(StackProfile.ms(inText: text, through: "imagePrepare", via: "addTexture") == 2)
        #expect(StackProfile.ms(inText: text, through: "imagePrepare", via: "nowhere") == 0)
        #expect(StackProfile.ms(inText: "samples 0 busy 0 every 2.0 ms\n", through: "imagePrepare", via: "shaderPrepare") == 0)
    }
}

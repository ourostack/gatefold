import Darwin
import Foundation
import Testing
import UIKit
@testable import Gatefold

/// The page count behind the page pauses for each turn and takes up again 1.5 s after turns go quiet. Each pause
/// retired its counters and each resume made new ones, each a web view with its own web content process: three
/// process launches 1.5 s after every turn, while chapters were left to count. On CI those launches kept the app
/// from running for 1086 ms just as the next edge tap came, and the tap was lost (main runs 47424842351 and
/// 47585383103). On a layout that hasn't changed the counters it had still fit: a turn keeps them.
@MainActor @Suite(.serialized) struct CountAcrossTurnsTests {
    /// Turns the page and waits for the turn to end and the count to take up again.
    private static func turnAndResume(_ host: ReaderHostController) async throws -> Bool {
        _ = host.turn(forward: true)
        let began = ContinuousClock.now + .seconds(5)
        while !host.isTurningForTest, ContinuousClock.now < began { try await Task.sleep(for: .milliseconds(20)) }
        let ended = ContinuousClock.now + .seconds(20)
        while host.isTurningForTest, ContinuousClock.now < ended { try await Task.sleep(for: .milliseconds(50)) }
        // The count takes up again 1.5 s after the turn ends.
        let resumed = ContinuousClock.now + .seconds(10)
        while !host.countingForTest, ContinuousClock.now < resumed { try await Task.sleep(for: .milliseconds(50)) }
        return !host.isTurningForTest && host.countingForTest
    }

    /// A process's physical footprint in MB, as the system counts its memory (`proc_pid_rusage`), or nil where the
    /// simulator won't say.
    private static func footprintMB(_ pid: Int32) -> Double? {
        typealias Rusage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage") else { return nil }
        let rusage = unsafeBitCast(symbol, to: Rusage.self)
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer($0)) }
        return ok == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : nil
    }

    /// The counters' web content processes, once each counter has one (within 10 s).
    private static func counterProcesses(_ host: ReaderHostController) async throws -> Set<Int32> {
        let until = ContinuousClock.now + .seconds(10)
        var seen = host.counterProcessesForTest
        while seen.count < 3, host.countingForTest, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(100))
            seen = host.counterProcessesForTest
        }
        return seen
    }

    private static func footprints(_ processes: Set<Int32>) -> String {
        "[" + processes.sorted().map { pid in footprintMB(pid).map { String(format: "%d: %.1f", pid, $0) } ?? "\(pid): unknown" }
            .joined(separator: ", ") + "]"
    }

    @Test(.timeLimit(.minutes(5))) func aTurnOnAnUnchangedLayoutLaunchesNoNewWebProcesses() async throws {
        let rig = try await LastResortHostTests.rig("count-across-turns")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        // Slide turns: a turn here is the same pause and resume of the count as a curl's, without the curl's pictures.
        // New preferences stop the count (`apply`); a change that doesn't reflow doesn't ask for it again, so the test does.
        rig.model.setPreferences { $0.pageTurn = .slide }
        await rig.model.refreshScreenNumbers(recount: true)
        let counting = ContinuousClock.now + .seconds(30)
        while !host.countingForTest, ContinuousClock.now < counting { try await Task.sleep(for: .milliseconds(100)) }
        try #require(host.countingForTest, "the count began within 30 s of the open")
        let made = host.countersMadeForTest
        // A counter's web view, and its process, comes as its first chapter loads.
        let processes = try await Self.counterProcesses(host)
        let counters = host.counterProcessesByCounterForTest
        let page = host.webOnScreenForTest.flatMap(ReaderHostController.webProcess)
        print("COUNTTURNS before the turns: \(made) counters made, processes \(processes.sorted()) (the page's \(page.map(String.init) ?? "unknown")), footprint \(Self.footprints(processes)) MB, the page's \(Self.footprints(Set(page.map { [$0] } ?? []))) MB")

        var turns = 0, launched = 0
        // Four turns: before the fix every turn made three new counters, 1.5 s after it ended (0eb1c046), so one would
        // do; each turn waits out that 1.5 s, and ten took 33 s of the unit run.
        for _ in 0..<4 {
            let before = host.countersMadeForTest
            let resumed = try await Self.turnAndResume(host)
            turns += 1
            launched += host.countersMadeForTest - before
            // A count that finished has nothing left to keep.
            if !resumed { break }
        }
        let after = host.countingForTest ? try await Self.counterProcesses(host) : []
        let countersAfter = host.counterProcessesByCounterForTest
        // A process in a counter that came since is a turn's cost; one in a kept counter is that counter's next
        // chapter, which the count loads in a web view of its own, turns or none (unit run 47612317013).
        let ofNewCounters = countersAfter.filter { counters[$0.key] == nil }.values.reduce(Set<Int32>()) { $0.union($1) }
        let ofKept = after.subtracting(processes).subtracting(ofNewCounters)
        print("COUNTTURNS after the turns: footprint \(Self.footprints(after)) MB")
        print("COUNTTURNS \(turns) turns: \(launched) counters made, each its own web process; processes now \(after.sorted()), kept \(after.intersection(processes).count) of \(processes.count); counters kept \(countersAfter.keys.filter { counters[$0] != nil }.count) of \(counters.count); new processes in new counters \(ofNewCounters.sorted()), in kept counters' chapter loads \(ofKept.sorted())")
        #expect(turns > 0)
        #expect(launched == 0, "\(turns) turns on an unchanged layout made \(launched) new counters, each a web content process launched")
        #expect(countersAfter.isEmpty || Set(countersAfter.keys) == Set(counters.keys),
                "the count's counters changed across the turns: \(counters.count) then \(countersAfter.count), \(countersAfter.keys.filter { counters[$0] == nil }.count) new")
        #expect(ofNewCounters.isEmpty, "turns launched web processes in new counters: \(ofNewCounters.sorted())")
    }
}

import Darwin
import Foundation
import Testing
import UIKit
@testable import Gatefold

/// A count's counters are web views behind the page, each with a web content process of its own. Each new counter was
/// opened at the book's start and loaded the book's first file before going on to its first chapter, which Readium
/// loads in a web view of its own: two processes per counter, six launches for a count of three, about 75 MB more
/// each time a count starts on a phone. A counter opens at the chapter it counts first.
@MainActor @Suite(.serialized) struct CountersStartAtTheirChapterTests {
    /// A process's physical footprint in MB (`proc_pid_rusage`), or nil where the simulator won't say.
    private static func footprintMB(_ pid: Int32) -> Double? {
        typealias Rusage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage") else { return nil }
        let rusage = unsafeBitCast(symbol, to: Rusage.self)
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer($0)) }
        return ok == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : nil
    }

    /// Whether a process still runs (`kill` with no signal).
    private static func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    @Test(.timeLimit(.minutes(5))) func aCountStartsOneWebProcessPerCounter() async throws {
        let rig = try await LastResortHostTests.rig("counters-at-chapter")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        // The open's count may already be under way: a count asked for now makes its counters afresh, watched from
        // their start. It counts every chapter again, not only those the open's count left: in an optimized build the
        // open's count had 14 of its 16 chapters before the test asked, and the test's count made 2 counters for the
        // last 2 (dispatch 47856900055: "the count made 2 counters and 2 counted a first chapter").
        host.stopCounting()
        rig.model.forgetCountedChaptersForTest()
        let madeBefore = host.countersMadeForTest
        let madeIDsBefore = host.countersMadeIDsForTest.count
        let countedBefore = host.chaptersCountedForTest
        try #require(host.counterProcessesForTest.isEmpty, "no counter is left from the open's count")
        await rig.model.refreshScreenNumbers(recount: true)
        // Every process a counter shows from its start until each counter has counted its first chapter, looked at
        // every 20 ms: a web view lives at least as long as its file's load, hundreds of ms. Waited on by what the count
        // recorded, which outlives its counters: a count of 3 chapters with 3 counters lets them go as its last chapter
        // is counted, and a wait on the counters it still held never saw them all at their first chapter (App run
        // 47715240032: "the count made 3 counters and 0 counted a first chapter (3 chapters counted)").
        var seen: Set<Int32> = []
        let until = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < until {
            seen.formUnion(host.counterProcessesForTest)
            let made = host.countersMadeIDsForTest.dropFirst(madeIDsBefore)
            if !made.isEmpty, made.allSatisfy({ host.firstChapterProcessesForTest[$0] != nil }) { break }
            if !host.countingForTest, host.chaptersCountedForTest > countedBefore { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let made = host.countersMadeForTest - madeBefore
        let counters = Set(host.countersMadeIDsForTest.dropFirst(madeIDsBefore))
        let atFirstChapter = host.firstChapterProcessesForTest.filter { counters.contains($0.key) }
        try #require(made == 3 && atFirstChapter.count == 3,
                     "the count made \(made) counters and \(atFirstChapter.count) counted a first chapter (\(host.chaptersCountedForTest - countedBefore) chapters counted)")
        let atFirst = atFirstChapter.values.reduce(Set<Int32>()) { $0.union($1) }
        let gone = seen.subtracting(atFirst)
        let footprints = seen.sorted().map { pid in
            Self.footprintMB(pid).map { String(format: "%d: %.1f", pid, $0) } ?? "\(pid): \(Self.alive(pid) ? "unknown" : "ended")"
        }
        let combined = seen.compactMap(Self.footprintMB).reduce(0, +)
        print("COUNTSTART \(made) counters, \(seen.count) web processes seen from their start to each one's first chapter: \(seen.sorted()); at their first chapters \(atFirstChapter.values.map { $0.sorted() }); footprint [\(footprints.joined(separator: ", "))] MB, combined \(String(format: "%.1f", combined)) MB")
        print("COUNTSTART processes no longer in a counter at its first chapter: \(gone.sorted()), still running \(gone.filter(Self.alive).sorted())")
        #expect(seen.count == 3, "a count of 3 counters started \(seen.count) web processes: \(seen.sorted()), \(gone.count) of them gone by the first chapters (\(gone.filter(Self.alive).count) still running)")
        #expect(atFirstChapter.values.allSatisfy { $0.count == 1 }, "a counter held more than one web process at its first chapter: \(atFirstChapter.values.map { $0.sorted() })")
    }
}

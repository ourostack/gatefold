import Foundation
import Testing
import UIKit
@testable import Gatefold

/// An open from the shelf, with no tap on a warm book, launched the chapter kept beside his page and the count's three
/// counters within 0.2 s of each other, each a web content process: the kept chapter's took 2.4 s to launch against 1.2
/// s for each counter's, and it was ready to turn into 6.1 to 7.7 s after his page showed (verify run 48042246070, red
/// run 48055000888; gatefold#94). Here the open's launches come one at a time, as after a tap: the kept chapter's first,
/// then each counter's once the one before it has asked for its page.
@MainActor @Suite(.serialized) struct OpenLaunchesAtRestTests {
    @Test(.timeLimit(.minutes(5))) func anOpenLaunchesTheKeptChapterFirstThenOneAtATime() async throws {
        let rig = try await LastResortHostTests.rig("open-launches")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        // The open asks for the chapter beside the page once the cover is off, and its count makes its counters.
        let rest = ContinuousClock.now + .seconds(20)
        while host.countersMadeForTest < 3 || host.launchUnderWayForTest, ContinuousClock.now < rest {
            try await Task.sleep(for: .milliseconds(100))
        }
        let ask = try #require(host.chapterAsksForTest.first, "the open asked for the chapter beside the page")
        let launches = host.launchesForTest
        let settles = host.launchSettlesForTest
        func s(_ at: ContinuousClock.Instant) -> String { String(format: "%.2f", Double((at - ask) / .milliseconds(1)) / 1000) }
        print("OPENLAUNCH counters made \(host.countersMadeForTest); launches behind the page at \(launches.map(s)) s after the chapter's ask; launches ended at \(settles.map(s)) s")
        // The kept chapter's launch is over before any counter's begins.
        let first = try #require(launches.first, "the open's count launched a counter")
        #expect(settles.contains { $0 >= ask && $0 <= first }, "a counter launched \(s(first)) s after the kept chapter's ask, before its launch was over")
        // One at a time: each launch starts once the one before it has ended.
        let together = zip(launches, launches.dropFirst()).filter { pair in !settles.contains { $0 >= pair.0 && $0 <= pair.1 } }.count
        #expect(together == 0, "\(together) of the open's launches began before the one before them had ended")
    }
}

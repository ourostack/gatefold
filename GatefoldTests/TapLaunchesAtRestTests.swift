import Foundation
import Testing
import UIKit
@testable import Gatefold

/// His tap on a book waiting open behind the shelf started its page count and its standby page at once: three to four
/// web views behind the page, each a web content process launched as the zoom brought the page up. On CI's iPad, with
/// accessibility off (no XCTest), main then went 1931 ms without running, with 20 ms of its own CPU, at a load of 38.6
/// on 3 CPUs, and the open's longest frame was 2436 ms (probe run 47985940163). A device shows smaller holds from the
/// same cause, so this counts the launches, not milliseconds: none from his tap until the zoom and his first turn are
/// over. The count still gets its counters once he is at rest, one launch at a time.
@MainActor @Suite(.serialized) struct TapLaunchesAtRestTests {
    @Test(.timeLimit(.minutes(5))) func aTappedBookLaunchesNoPageProcessInTheZoomOrItsFirstTurn() async throws {
        let rig = try await LastResortHostTests.rig("tap-launches")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        // Slide turns: the same pause of the count as a curl's, without the curl's pictures.
        rig.model.setPreferences { $0.pageTurn = .slide }
        let here = try #require(host.navigator.currentLocation)
        let madeBefore = host.countersMadeForTest

        // His tap: the count and the standby page are asked for as the zoom begins.
        let tap = ContinuousClock.now
        host.becameTheOpenBook()
        await rig.model.refreshScreenNumbers(recount: true)
        host.prepareStandby(at: here)

        // The zoom, then his first turn.
        try await Task.sleep(for: .seconds(1))
        _ = host.turn(forward: true)
        let began = ContinuousClock.now + .seconds(5)
        while !host.isTurningForTest, ContinuousClock.now < began { try await Task.sleep(for: .milliseconds(20)) }
        let ended = ContinuousClock.now + .seconds(20)
        while host.isTurningForTest, ContinuousClock.now < ended { try await Task.sleep(for: .milliseconds(50)) }
        let turnEnded = ContinuousClock.now
        let launches = host.launchesForTest.filter { $0 >= tap && $0 <= turnEnded }
        print("TAPLAUNCH zoom and first turn: \(launches.count) launches at \(launches.map { String(format: "%.2f", Double(($0 - tap) / .milliseconds(1)) / 1000) }) s after the tap; turn ended \(String(format: "%.2f", Double((turnEnded - tap) / .milliseconds(1)) / 1000)) s after it; counters made \(host.countersMadeForTest - madeBefore)")
        #expect(launches.isEmpty, "\(launches.count) page processes launched behind the page in the zoom or the first turn")

        // The zoom's bound and the turn's quiet pass on the host's deadline clock, not in real time: the launches after
        // them are the real ones, each waiting for the one before it.
        host.deadlines.skip(ReaderHostController.zoomBound)

        // At rest the count takes up again and gets its counters, one launch at a time: it ends, or has made its
        // three, within 20 s. The turn paused it: counting nothing just after the turn is the pause, not its end (this
        // read it as the end in unit run 48012756402, so the count's counters at rest went unchecked).
        let rest = ContinuousClock.now + .seconds(20)
        while host.countingForTest || host.countPausedForTest, host.countersMadeForTest - madeBefore < 3, ContinuousClock.now < rest {
            try await Task.sleep(for: .milliseconds(100))
        }
        let made = host.countersMadeForTest - madeBefore
        let after = host.launchesForTest.filter { $0 > turnEnded }
        let settles = host.launchSettlesForTest
        print("TAPLAUNCH at rest: counters made \(made), still counting \(host.countingForTest), paused \(host.countPausedForTest); launches at \(after.map { String(format: "%.2f", Double(($0 - tap) / .milliseconds(1)) / 1000) }) s after the tap; ended at \(settles.filter { $0 > turnEnded }.map { String(format: "%.2f", Double(($0 - tap) / .milliseconds(1)) / 1000) }) s")
        #expect(made >= 1, "the count made no counter at rest; the turn left chapters to count")
        #expect(!host.countingForTest || made >= 3, "at rest the count had made only \(made) counters in 20 s")
        // One at a time: each launch at rest starts once the one before it has ended.
        let together = zip(after, after.dropFirst()).filter { pair in !settles.contains { $0 >= pair.0 && $0 <= pair.1 } }.count
        #expect(together == 0, "\(together) launches at rest began before the one before them had ended")
    }

    /// His first turn paused the count (`pauseCounting`: no counter, and its turn among the books given up), and the
    /// chapter beside his page had its turn at rest before the count took up again. That read as no count, so his tap was
    /// let go, and the count took up again with its three counters made at once, beside the standby page's launch: 4
    /// launches 1.41 to 1.42 s after the tap, 1 of them ended (unit run 48078738997, `aTappedBook...` above).
    @Test(.timeLimit(.minutes(5))) func aCountHisTurnPausedStillHoldsHisTap() async throws {
        let rig = try await LastResortHostTests.rig("tap-paused-count")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        rig.model.setPreferences { $0.pageTurn = .slide }

        // His tap, and the count asked for in the zoom: it waits for rest to make its counters.
        host.becameTheOpenBook()
        await rig.model.refreshScreenNumbers(recount: true)
        let counting = ContinuousClock.now + .seconds(20)
        while !host.countingForTest, ContinuousClock.now < counting { try await Task.sleep(for: .milliseconds(20)) }
        try #require(host.countingForTest, "the count never started after his tap")

        // His first turn pauses it.
        _ = host.turn(forward: true)
        let began = ContinuousClock.now + .seconds(5)
        while !host.isTurningForTest, ContinuousClock.now < began { try await Task.sleep(for: .milliseconds(20)) }
        let ended = ContinuousClock.now + .seconds(20)
        while host.isTurningForTest, ContinuousClock.now < ended { try await Task.sleep(for: .milliseconds(50)) }
        let paused = host.countPausedForTest
        try #require(paused, "his turn didn't pause the count")

        // The chapter beside his page has its turn at rest now, before the count takes up again.
        host.keptChapterAtRest(nil)
        let held = host.tapHeldForTest
        #expect(held, "his tap was let go while his count was paused: it takes up again with its counters all at once")
    }

    /// A launch after his tap ended with its page loaded: a counter's took over 4 s on CI's iPad (5.6 to 6.5 s where
    /// seen), so every one ran to the 4 s bound set from the launches themselves (1.05 to 1.99 s), and the next launched
    /// on top of its page's layout (run 48030578568). A launch is its page process: it is over once the process asks
    /// for its page.
    @Test func aLaunchIsOverOnceItsPageProcessAsksForItsPage() {
        #expect(ReaderHostController.launchIsOver(.requested), "a page process that asked for its page has launched")
        #expect(ReaderHostController.launchIsOver(.answered))
        #expect(ReaderHostController.launchIsOver(.loaded))
        #expect(!ReaderHostController.launchIsOver(.began), "a spread only laid out has asked for nothing yet")
    }
}

import GatefoldCore
import UIKit
import XCTest
@testable import Gatefold

/// The launch's bar, on the main thread's CPU time (`LaunchWork`). On a CI runner at load 44 on 3 CPUs, the web
/// warm-up's page load held main 137 ms of wall time, against 4 to 18 ms in the shard's other launches (main run
/// 46580762257, LaunchHoldUITests:35): main was waiting for a CPU. A piece that only waits while the machine is short
/// of CPUs (its 1-minute load at or above its CPUs) is starved, never over the bar; one that waits with CPUs to spare
/// is over it (a blocking read, a lock), and so is one that spends the CPU.
@MainActor
final class LaunchHoldHostTests: XCTestCase {
    /// The warm-up's pieces that are WebKit's own start, kept over the bar (`LaunchHoldUITests`).
    private static let webKitsStart: Set<String> = ["web warm-up: web view", "web warm-up: window"]

    override func tearDown() {
        OwnLaunchWork.observe = nil
        OwnLaunchWork.standIn = [:]
        WebWarmup.tripOutAfter = .milliseconds(500)
    }

    /// The warm-up's trip out of the window takes this long in the tests that read it: longer than any fixed wait
    /// would allow on a loaded runner, so they pass only by waiting on the trip itself. #963's unit run
    /// (47059225658, job 144090742786) read 3 of the 4 names: its trip out was still to come 800 ms after the start.
    private static let slowTripOut: Duration = .milliseconds(1500)

    /// Waits for the newest warm-up's trip out of the window to be done: made, or called off. The deadline only bounds
    /// a trip that never ends, and fails the test there.
    private func tripOutIsDone(_ what: String, file: StaticString = #filePath, line: UInt = #line) async {
        guard let trip = WebWarmup.tripOutForTest else {
            return XCTFail("\(what): the warm-up set no trip out of the window", file: file, line: line)
        }
        let done = expectation(description: "\(what): the warm-up's trip out of the window is done")
        Task { await trip.value; done.fulfill() }
        await fulfillment(of: [done], timeout: 30)
    }

    /// Spends `seconds` of this thread's CPU time.
    private static func spin(_ seconds: Double) {
        let start = OwnLaunchWork.threadCPU()
        var x = 0.0
        while OwnLaunchWork.threadCPU() - start < seconds { x += sin(x) + 1 }
        XCTAssertGreaterThan(x, 0)
    }

    /// The pieces `body` measured, as the launch's bar reads them; `load`, when given, in place of the machine's.
    private static func work(load: Double? = nil, _ body: () async -> Void) async -> LaunchWork {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        var at = 0.1
        OwnLaunchWork.observe = { name, wall, cpu, measured, cpus in
            work.did(name, from: at, to: at + wall, cpu: cpu, load: load ?? measured, cpus: cpus)
            at += wall + 0.01
        }
        await body()
        OwnLaunchWork.observe = nil
        return work
    }

    private static var cpus: Double { Double(ProcessInfo.processInfo.activeProcessorCount) }

    func testEachPieceCarriesTheMachinesLoadAndCPUs() async {
        var seen: (load: Double, cpus: Int)?
        OwnLaunchWork.observe = { _, _, _, load, cpus in seen = (load, cpus) }
        OwnLaunchWork.measure("looks") {}
        XCTAssertEqual(seen?.cpus, ProcessInfo.processInfo.activeProcessorCount)
        XCTAssertGreaterThan(seen?.load ?? -1, 0, "the 1-minute load average")
    }

    func testAPieceThatWaits150msShortOfCPUsIsStarvedNotOverTheBar() async {
        let work = await Self.work(load: Self.cpus) {
            OwnLaunchWork.measure("waits") { Thread.sleep(forTimeInterval: 0.15) }
        }
        XCTAssertGreaterThanOrEqual(work.longest?.ms ?? 0, 150, "its wall time: \(work.text)")
        XCTAssertTrue(work.isWithinBar, "a piece that only waited for a CPU is over the bar: \(work.text)")
        XCTAssertEqual(work.starved.map(\.name), ["waits"], work.text)
    }

    func testAPieceThatWaits150msWithCPUsToSpareIsOverTheBar() async {
        let work = await Self.work(load: 0) {
            OwnLaunchWork.measure("waits") { Thread.sleep(forTimeInterval: 0.15) }
        }
        XCTAssertFalse(work.isWithinBar, "a piece that blocked main with CPUs to spare is within the bar: \(work.text)")
        XCTAssertEqual(work.overBar.map(\.name), ["waits"], work.text)
        XCTAssertTrue(work.starved.isEmpty, work.text)
    }

    func testAPieceThatSpends150msOfCPUIsOverTheBarHoweverShortTheCPUs() async {
        for load in [0, Self.cpus * 10] {
            let work = await Self.work(load: load) {
                OwnLaunchWork.measure("spins") { Self.spin(0.15) }
            }
            XCTAssertFalse(work.isWithinBar, "a piece that spent 150 ms of CPU is within the bar at load \(load): \(work.text)")
            XCTAssertEqual(work.overBar.map(\.name), ["spins"], work.text)
        }
    }

    /// The warm-up holds main over the bar only in WebKit's own start, even should a page load take 150 ms of CPU: it
    /// loads no page. Its pieces are exactly these; a book opening meanwhile (the host app's warm readers set
    /// `bookIsOpening`) would end it after its web view, so it is cleared first.
    func testTheWarmUpHoldsNoPieceOfOursOverTheBarWhenAPageLoadIsSlow() async throws {
        OwnLaunchWork.standIn = ["web warm-up: page": { Self.spin(0.15) }]
        WebWarmup.tripOutAfter = Self.slowTripOut
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        var names: [String] = []
        let work = await Self.work {
            let observe = OwnLaunchWork.observe
            OwnLaunchWork.observe = { name, wall, cpu, load, cpus in
                if name.hasPrefix("web warm-up") { names.append(name) }
                observe?(name, wall, cpu, load, cpus)
            }
            await WebWarmup.start()
            await self.tripOutIsDone("the warm-up with a slow page")
        }
        XCTAssertEqual(names, ["web warm-up: web view", "web warm-up: network", "web warm-up: window", "web warm-up: out of the window"])
        let over = work.overBar.filter { !Self.webKitsStart.contains($0.name) }
        XCTAssertTrue(over.isEmpty, "the warm-up held main over the bar in \(over.map(\.name)): \(work.text)")
    }

    /// A warm-up forgotten on its way measures no piece after, and its trip out of the window is called off, not left
    /// to fire: main run 46868503190 (b16f4f4a, Unit tests on the Duo) saw the host app's own launch warm-up take its web
    /// view out of the window inside the test above, 500 ms after its trip in, and the test read ["web view", "out of
    /// the window", "network", "window", "out of the window"]. Here the first warm-up stands in for the launch's,
    /// forgotten 50 ms in, after its trip into the window.
    func testAWarmUpForgottenOnItsWayMeasuresNoPieceInTheNextOne() async throws {
        WebWarmup.tripOutAfter = Self.slowTripOut
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        let firstsTripOut = WebWarmup.tripOutForTest
        XCTAssertNotNil(firstsTripOut, "the first run's trip out of the window waits its 500 ms")
        try? await Task.sleep(for: .milliseconds(50))
        WebWarmup.forgetForTest()
        XCTAssertTrue(firstsTripOut?.isCancelled ?? false, "the forgotten run's trip out of the window is called off")
        var names: [String] = []
        OwnLaunchWork.observe = { name, _, _, _, _ in
            if name.hasPrefix("web warm-up") { names.append(name) }
        }
        await WebWarmup.start()
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        XCTAssertTrue(WebWarmup.view?.window === window, "the second run's web view is in the window")
        await firstsTripOut?.value
        XCTAssertTrue(WebWarmup.view?.window === window, "the forgotten run's trip out left the second run's web view in the window")
        await tripOutIsDone("the second warm-up")
        OwnLaunchWork.observe = nil
        XCTAssertEqual(names, ["web warm-up: web view", "web warm-up: network", "web warm-up: window", "web warm-up: out of the window"])
    }
}

import GatefoldCore
import XCTest
@testable import Gatefold

/// The launch's bar, on the main thread's CPU time (`LaunchWork`). On a CI runner at load 44 on 3 CPUs, the web
/// warm-up's page load held main 137 ms of wall time, against 4 to 18 ms in the shard's other launches (main run
/// 46580762257, LaunchHoldUITests:35): main was waiting for a CPU. A piece that only waits is starved, never over the
/// bar; one that spends the CPU is.
@MainActor
final class LaunchHoldHostTests: XCTestCase {
    /// The warm-up's pieces that are WebKit's own start, kept over the bar (`LaunchHoldUITests`).
    private static let webKitsStart: Set<String> = ["web warm-up: web view", "web warm-up: window"]

    override func tearDown() {
        OwnLaunchWork.observe = nil
        OwnLaunchWork.standIn = [:]
    }

    /// Spends `seconds` of this thread's CPU time.
    private static func spin(_ seconds: Double) {
        let start = OwnLaunchWork.threadCPU()
        var x = 0.0
        while OwnLaunchWork.threadCPU() - start < seconds { x += sin(x) + 1 }
        XCTAssertGreaterThan(x, 0)
    }

    /// The pieces `body` measured, as the launch's bar reads them.
    private static func work(_ body: () async -> Void) async -> LaunchWork {
        var work = LaunchWork()
        work.firstFrame(at: 0)
        var at = 0.1
        OwnLaunchWork.observe = { name, wall, cpu in
            work.did(name, from: at, to: at + wall, cpu: cpu)
            at += wall + 0.01
        }
        await body()
        OwnLaunchWork.observe = nil
        return work
    }

    func testAPieceThatWaits150msWithNoCPUIsStarvedNotOverTheBar() async {
        let work = await Self.work {
            OwnLaunchWork.measure("waits") { Thread.sleep(forTimeInterval: 0.15) }
        }
        XCTAssertGreaterThanOrEqual(work.longest?.ms ?? 0, 150, "its wall time: \(work.text)")
        XCTAssertTrue(work.isWithinBar, "a piece that only waited is over the bar: \(work.text)")
        XCTAssertEqual(work.starved.map(\.name), ["waits"], work.text)
    }

    func testAPieceThatSpends150msOfCPUIsOverTheBar() async {
        let work = await Self.work {
            OwnLaunchWork.measure("spins") { Self.spin(0.15) }
        }
        XCTAssertFalse(work.isWithinBar, "a piece that spent 150 ms of CPU is within the bar: \(work.text)")
        XCTAssertEqual(work.overBar.map(\.name), ["spins"], work.text)
    }

    /// The warm-up holds main over the bar only in WebKit's own start, even should a page load take 150 ms of CPU: it
    /// loads no page. Its pieces are exactly these; a book opening meanwhile (the host app's warm readers set
    /// `bookIsOpening`) would end it after its web view, so it is cleared first.
    func testTheWarmUpHoldsNoPieceOfOursOverTheBarWhenAPageLoadIsSlow() async throws {
        OwnLaunchWork.standIn = ["web warm-up: page": { Self.spin(0.15) }]
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        var names: [String] = []
        let work = await Self.work {
            let observe = OwnLaunchWork.observe
            OwnLaunchWork.observe = { name, wall, cpu in
                if name.hasPrefix("web warm-up") { names.append(name) }
                observe?(name, wall, cpu)
            }
            await WebWarmup.start()
            try? await Task.sleep(for: .milliseconds(800))
        }
        XCTAssertEqual(names, ["web warm-up: web view", "web warm-up: network", "web warm-up: window", "web warm-up: out of the window"])
        let over = work.overBar.filter { !Self.webKitsStart.contains($0.name) }
        XCTAssertTrue(over.isEmpty, "the warm-up held main over the bar in \(over.map(\.name)): \(work.text)")
    }
}

import Foundation
import Testing

/// The unit job runs these tests at most 3 at a time (`app.yml`, `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`).
/// The setting is Swift Testing's own, and experimental: a toolchain that drops it says nothing and runs every test at
/// once, which failed 29 tests in probe run 48052836337, against 2 at a width of 3 in probe run 48077192077. These
/// tests are its canary: six that may run side by side, each counting how many of them are under way, fail if more of
/// them than the job's width ever were. Run with no width set (Xcode, a local run), they only run.
@Suite struct ParallelWidthTests {
    private actor InFlight {
        private(set) var most = 0
        private var now = 0
        func enter() { now += 1; most = max(most, now) }
        func leave() { now -= 1 }
    }

    private static let inFlight = InFlight()

    /// The width the job set, as the test process sees it: xcodebuild hands a `TEST_RUNNER_` setting on without its
    /// prefix.
    private static var width: Int? {
        ProcessInfo.processInfo.environment["SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH"].flatMap(Int.init)
    }

    /// Under way for long enough that any of the six run at the same time overlap.
    private func underWay() async throws {
        await Self.inFlight.enter()
        try await Task.sleep(for: .milliseconds(500))
        let most = await Self.inFlight.most
        await Self.inFlight.leave()
        if let width = Self.width {
            #expect(most <= width, "\(most) of these tests ran at once under a width of \(width): the toolchain no longer honours SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH")
        }
    }

    @Test func first() async throws { try await underWay() }
    @Test func second() async throws { try await underWay() }
    @Test func third() async throws { try await underWay() }
    @Test func fourth() async throws { try await underWay() }
    @Test func fifth() async throws { try await underWay() }
    @Test func sixth() async throws { try await underWay() }
}

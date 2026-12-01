import GatefoldCore
import Observation
import os
import QuartzCore

let launchSignposts = OSSignposter(subsystem: "bot.ouro.gatefold", category: .pointsOfInterest)

/// Gatefold's own main-thread work in the 5 s after the first frame (`LaunchWork`), each piece a signposted interval
/// (Instruments' Points of Interest), so a hold on the shelf after launch can be laid against what was ours. When the
/// window closes the pieces are logged, release-visible, and in a UI-test launch shown on `launch.ownWork` for the
/// launch's bar: none over 100 ms.
@MainActor
@Observable
final class OwnLaunchWork {
    static let shared = OwnLaunchWork()

    /// The window's pieces once it has closed (`LaunchWork.text`), with the longest's length first: `ms|text`.
    private(set) var told: String?
    @ObservationIgnored private var work = LaunchWork()
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var closed = false

    /// Runs `body`, Gatefold's own work on the main thread, as a piece of the launch's.
    static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let interval = launchSignposts.beginInterval(name)
        let start = CACurrentMediaTime()
        defer {
            if !shared.closed { shared.work.did("\(name)", from: start, to: CACurrentMediaTime()) }
            launchSignposts.endInterval(name, interval)
        }
        return try body()
    }

    /// The first frame is up: the window opens now and closes 5 s on.
    static func firstFrame() {
        shared.work.firstFrame(at: CACurrentMediaTime())
        guard !shared.closing else { return }
        shared.closing = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(LaunchWork.windowMs + 100))
            shared.close()
        }
    }

    private func close() {
        closed = true
        let longest = work.longest?.ms ?? 0
        told = "\(longest)|\(work.text)"
        readerLog.notice("launch: our own work in the 5 s after the first frame, longest \(longest, privacy: .public) ms (bar \(LaunchWork.barMs, privacy: .public) ms): \(self.work.text, privacy: .public)\(LaunchOptions.launchLabelSuffix, privacy: .public)")
    }
}

/// Waits for main to go quiet (`ShelfQuiet`), after the first frame or any later moment: a run-loop observer times each
/// of main's turns, from its wake to its next wait, and a look every 100 ms asks whether the last half second was quiet.
@MainActor
enum MainQuiet {
    private static func nowMs() -> Int { Int((CACurrentMediaTime() * 1_000).rounded()) }

    /// Waits for the shelf to go quiet, the half second counted from now, `after` naming now for the log.
    static func wait(after: String = "the first frame") async {
        let firstFrame = nowMs()
        var quiet = ShelfQuiet(firstFrameMs: firstFrame)
        var woke: Int?
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                          true, 0) { _, activity in
            let now = nowMs()
            if activity == .afterWaiting {
                woke = now
            } else if let began = woke {
                quiet.ran(from: began, to: now)
                woke = nil
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        while !quiet.isQuiet(at: nowMs()), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        readerLog.notice("launch: the shelf went quiet \(nowMs() - firstFrame, privacy: .public) ms after \(after, privacy: .public)")
    }
}

import GatefoldCore
import Observation
import os
import Darwin
import Foundation
import QuartzCore

let launchSignposts = OSSignposter(subsystem: "bot.ouro.gatefold", category: .pointsOfInterest)

/// Gatefold's own main-thread work in the 5 s after the first frame (`LaunchWork`), each piece a signposted interval
/// (Instruments' Points of Interest), so a hold on the shelf after launch can be laid against what was ours. When the
/// window closes the pieces are logged, release-visible, and in a UI-test launch shown on `launch.ownWork` for the
/// launch's bar: none over 100 ms (of main's CPU time where the machine was short of CPUs).
@MainActor
@Observable
final class OwnLaunchWork {
    static let shared = OwnLaunchWork()

    /// The window's pieces once it has closed (`LaunchWork.text`), with the longest's length first: `ms|text`.
    private(set) var told: String?
    /// Our own work before the first frame, once the window has closed (`LaunchWork.beforeText`): `ms|text`.
    private(set) var toldBefore: String?
    /// UI tests only (`LaunchOptions.launchProfile`): main's time decoding a JPEG from launch until the window closed,
    /// `ms|samples N|first <frames>`, the frames the first such sample's innermost, `<` between them.
    private(set) var mainDecode: String?
    /// UI tests only: what the first open did with the launch's early open (`BookOpener.openEarly`): `taken <file>`, or
    /// `passed over <file> for <file>`.
    var earlyOpen: String?
    @ObservationIgnored private var work = LaunchWork()
    /// Our own work before the first frame so far (`LaunchWork.ownMsBeforeFirstFrame`): whole once the first frame is
    /// in, as each of its pieces started before it. Sent with the launch's hold (`LaunchHoldWatch`).
    var ownMsBeforeFirstFrame: Int { work.ownMsBeforeFirstFrame }
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var closed = false
    /// The pieces running now, outermost first: a piece inside another is named for it and counted in it.
    @ObservationIgnored private var running: [String] = []

    /// Runs `body`, Gatefold's own work on the main thread, as a piece of the launch's: its wall time, the main
    /// thread's CPU time in it, and the machine's load and CPUs as it ends (`LaunchWork`'s bar is on the CPU time when
    /// the machine is short of CPUs, which stretch the wall time).
    ///
    /// A piece run inside another is named `outer > inner` and listed before the first frame, but counted in the outer.
    static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let interval = launchSignposts.beginInterval(name)
        let within = shared.running.last
        let named = within.map { "\($0) > \(name)" } ?? "\(name)"
        shared.running.append(named)
        let start = CACurrentMediaTime(), cpu = threadCPU()
        defer {
            let end = CACurrentMediaTime(), used = threadCPU() - cpu
            let load = loadAverage(), cpus = ProcessInfo.processInfo.activeProcessorCount
            shared.running.removeLast()
            if !shared.closed {
                shared.work.did(named, from: start, to: end, cpu: used, load: load, cpus: cpus, within: within != nil)
            }
            observe?(named, end - start, used, load, cpus)
            launchSignposts.endInterval(name, interval)
        }
        standIn["\(name)"]?()
        return try body()
    }

    /// This thread's CPU time so far, in seconds.
    static func threadCPU() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000 }

    /// The machine's 1-minute load average (a simulator's is its Mac's).
    static func loadAverage() -> Double {
        var loads = [0.0, 0.0, 0.0]
        return getloadavg(&loads, 3) > 0 ? loads[0] : 0
    }

    /// Tests: each piece as it ends, with its wall and CPU seconds, and the machine's load and CPUs.
    static var observe: ((_ name: String, _ wall: Double, _ cpu: Double, _ load: Double, _ cpus: Int) -> Void)?
    /// Tests: work run inside the piece of that name, before its own (a slow stand-in for WebKit's).
    static var standIn: [String: () -> Void] = [:]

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
        toldBefore = work.beforeText
        readerLog.notice("launch: our own work before the first frame, \(self.work.ownMsBeforeFirstFrame, privacy: .public) ms (bar \(LaunchWork.beforeBarMs, privacy: .public) ms; of main's CPU where the machine was short of CPUs; a piece inside another counted in it): \(self.work.beforeText, privacy: .public)\(LaunchOptions.launchLabelSuffix, privacy: .public)")
        let starved = work.starvedText
        readerLog.notice("launch: our own work in the 5 s after the first frame, longest \(longest, privacy: .public) ms (bar \(LaunchWork.barMs, privacy: .public) ms; of main's CPU where the machine was short of CPUs\(starved.isEmpty ? "" : "; starved of the CPU, not counted: " + starved, privacy: .public)): \(self.work.text, privacy: .public)\(LaunchOptions.launchLabelSuffix, privacy: .public)")
        #if DEBUG
        // A JPEG's decode on main runs in ImageIO's AppleJPEG plugin and AppleJPEG itself; a cover drawn from a
        // UIImage(contentsOfFile:) is decoded there by RenderBox as the shelf first draws it.
        if LaunchOptions.launchProfile {
            MainThreadWatch.profileStop(matching: ["AppleJPEG"]) { ms, samples, first in
                let frames = first.prefix(12).joined(separator: " < ")
                Task { @MainActor in
                    OwnLaunchWork.shared.mainDecode = "\(ms)|samples \(samples)|first \(frames)"
                    readerLog.notice("launch: main decoded JPEGs for \(ms, privacy: .public) ms from launch to 5 s after the first frame (\(samples, privacy: .public) samples, every 2 ms)\(frames.isEmpty ? "" : "; the first: " + frames, privacy: .public)")
                }
            }
        }
        #endif
    }
}

/// Waits for the shelf to go quiet after the first frame (`ShelfQuiet`): a run-loop observer times each of main's
/// turns, from its wake to its next wait, and a look every 100 ms asks whether the last half second was quiet.
@MainActor
enum MainQuiet {
    private static func nowMs() -> Int { Int((CACurrentMediaTime() * 1_000).rounded()) }

    static func wait() async {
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
        readerLog.notice("launch: the shelf went quiet \(nowMs() - firstFrame, privacy: .public) ms after the first frame")
    }
}

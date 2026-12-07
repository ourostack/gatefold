import Foundation

/// Hitches from the app's frame log (`FrameLog`, a display link's frame times): a frame that comes more than a quarter
/// of a refresh late is a hitch, and its lateness past one refresh is hitch time. The ratio is hitch milliseconds per
/// second, as Apple's (under 5 good, over 10 critical; WWDC20 "Eliminate animation hitches with XCTest") and Ouro
/// Feel's `FeelHitches`. On the simulator the figures are a proxy that depends on the Mac running it, so compare moves
/// measured on the same runner against each other, not against Apple's bar.
public struct FrameHitches: Equatable, Sendable {
    public var frames: Int
    public var seconds: Double
    /// The frames' own pace, their median gap, in ms: a log at 120 Hz is not judged against 60.
    public var refreshMs: Double
    public var hitches: Int
    public var hitchMs: Double
    /// Hitch milliseconds per second of frames.
    public var ratio: Double
    /// The longest gap between two frames, in ms, and when it ended, in seconds after the first frame.
    public var longestMs: Double
    public var longestAt: Double

    /// Two frames or more, so there was a gap to judge.
    public var measured: Bool { frames >= 2 }

    public static func analyze(times: [Double]) -> FrameHitches {
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }
        guard !gaps.isEmpty, let first = times.first, let last = times.last else {
            return FrameHitches(frames: times.count, seconds: 0, refreshMs: 0, hitches: 0, hitchMs: 0, ratio: 0,
                                longestMs: 0, longestAt: 0)
        }
        let refresh = gaps.sorted()[gaps.count / 2]
        var hitches = 0, hitch = 0.0, longest = 0.0, longestAt = 0.0
        for (i, gap) in gaps.enumerated() {
            let late = gap - refresh
            if late > refresh * 0.25 {
                hitches += 1
                hitch += late
            }
            if gap > longest {
                longest = gap
                longestAt = times[i + 1] - first
            }
        }
        let seconds = max(0.001, last - first)
        return FrameHitches(frames: times.count, seconds: seconds, refreshMs: refresh * 1000, hitches: hitches,
                            hitchMs: hitch * 1000, ratio: hitch * 1000 / seconds, longestMs: longest * 1000,
                            longestAt: longestAt)
    }

    /// The hitch time, per second, of the `window` seconds with the most of it (each late frame counted when it came),
    /// so a move whose log runs long (a fold waits seconds on the hinge) is judged on its roughest stretch.
    public static func peakRatio(times: [Double], window: Double) -> Double {
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }
        guard !gaps.isEmpty, window > 0 else { return 0 }
        let refresh = gaps.sorted()[gaps.count / 2]
        let late: [(at: Double, ms: Double)] = gaps.enumerated().compactMap { i, gap in
            gap - refresh > refresh * 0.25 ? (times[i + 1], (gap - refresh) * 1000) : nil
        }
        var best = 0.0, sum = 0.0, start = 0
        for (i, frame) in late.enumerated() {
            sum += frame.ms
            while frame.at - late[start].at > window { sum -= late[start].ms; start += 1 }
            if i >= start { best = max(best, sum) }
        }
        return best / window
    }

    /// A move measured several times: its hitch time over all the time measured, and the longest frame of any.
    public static func combined(_ all: [FrameHitches]) -> FrameHitches {
        let seconds = all.reduce(0) { $0 + $1.seconds }, hitchMs = all.reduce(0) { $0 + $1.hitchMs }
        let worst = all.max { $0.longestMs < $1.longestMs }
        let refreshes = all.map(\.refreshMs).sorted()
        return FrameHitches(frames: all.reduce(0) { $0 + $1.frames }, seconds: seconds,
                            refreshMs: refreshes.isEmpty ? 0 : refreshes[refreshes.count / 2],
                            hitches: all.reduce(0) { $0 + $1.hitches }, hitchMs: hitchMs,
                            ratio: seconds > 0 ? hitchMs / seconds : 0, longestMs: worst?.longestMs ?? 0,
                            longestAt: worst?.longestAt ?? 0)
    }

    /// The frames of a log that are its turns': from the last frame at or before the first turn's start to the first
    /// frame at or after the last turn's landing (`turn <began> <ended>` lines, which the app's frame log writes for
    /// each turn it saw, in the frames' own clock), so a frame that began before the turn landed and ended after it
    /// counts, and the log's tail past the landing doesn't. Nil when the log saw no turn.
    public static func turnFrames(_ text: String) -> [Double]? {
        let times = parse(text).times
        let spans = turns(text)
        guard let began = spans.map(\.lowerBound).min(), let ended = spans.map(\.upperBound).max() else { return nil }
        let from = times.lastIndex { $0 <= began } ?? times.startIndex
        let to = times.firstIndex { $0 >= ended } ?? (times.endIndex - 1)
        guard from <= to, !times.isEmpty else { return [] }
        return Array(times[from...to])
    }

    /// The turns a frame log marks, each from its start until it landed, in seconds of the frames' clock.
    public static func turns(_ text: String) -> [ClosedRange<Double>] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count == 3, parts[0] == "turn", let a = Double(parts[1]), let b = Double(parts[2]), a <= b else {
                return nil
            }
            return a...b
        }
    }

    /// The frame log's text: `refresh <seconds>` (what the display link reported), then a frame time a line, then a
    /// `turn <began> <ended>` line for each turn the log saw (`turns`), which this skips.
    public static func parse(_ text: String) -> (refresh: Double?, times: [Double]) {
        var refresh: Double?, times: [Double] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("refresh ") {
                refresh = Double(line.dropFirst("refresh ".count))
            } else if let t = Double(line) {
                times.append(t)
            }
        }
        return (refresh, times)
    }
}

/// What the app's frame log (`FrameLog`, Debug builds) and the test that reads it (`HitchUITests`) share.
public enum FrameLogNames {
    /// The directory the test can read, passed in the app's launch environment.
    public static let directoryVariable = "GATEFOLD_FRAME_LOG_DIR"
    /// Darwin notifications from the test: start a log, and stop it and write it.
    public static let startNotification = "bot.ouro.gatefold.frames.start"
    public static let stopNotification = "bot.ouro.gatefold.frames.stop"
    /// Written by the app once its display link runs, and once the log is written.
    public static let startedFile = "started"
    public static let framesFile = "frames.txt"
    /// Set to 1 in the launch environment: each log also profiles main (`StackProfile`), written as `profileFile`
    /// after the frames. A profiled log's frames are not a clean hitch reading: each sample suspends main briefly.
    public static let profileVariable = "GATEFOLD_FRAME_PROFILE"
    public static let profileFile = "profile.txt"
    /// The reader's sheets a test can open by notification, so that XCTest never reads the app while the open is
    /// timed: tapping a button, even by its point, has XCTest describe the app's screen on main first, which a profile
    /// of Contents' open counted as 343 to 457 ms of each open's holds (probe run 47674427561).
    public static let sheets = ["contents", "search", "appearance", "plain", "lookups"]
    /// The Darwin notification that opens `sheet`, as its button would.
    public static func openNotification(_ sheet: String) -> String { "bot.ouro.gatefold.frames.open.\(sheet)" }
}

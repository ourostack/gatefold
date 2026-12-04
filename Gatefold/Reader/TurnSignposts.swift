import GatefoldCore
import MetricKit
import os

/// Each tap's or swipe's turn as an animation interval on MetricKit's log, so the system measures the hitches in it: every
/// frame that came late while the turn animated, whether main, the render server or the GPU held it (`TurnFrames`, a
/// display link on main, sees only main). MetricKit reports the intervals about once a day (`TurnHitchReports`).
/// One begin and one end a turn: about 10 µs each on a Mac (the header asks to keep MetricKit's signposts to critical
/// sections, and the system caps how many it processes).
enum TurnSignposts {
    private static let log = MetricManager.logHandle(category: TurnHitches.category)

    /// Begins a turn's interval; its name is `TurnHitches.name`.
    static func begin() -> OSSignpostID {
        let id = OSSignpostID(log: log)
        mxSignpostAnimationIntervalBegin(log: log, name: "turn", signpostID: id)
        return id
    }

    static func end(_ id: OSSignpostID) {
        mxSignpost(.end, log: log, name: "turn", signpostID: id)
    }
}

/// MetricKit's reports, as they come (about once a day, at a launch or a return to the app): the turn intervals' totals
/// over the report's whole day, sent as counts (`gatefold_turn_hitches`).
final class TurnHitchReports: @unchecked Sendable {
    static let shared = TurnHitchReports()
    private let manager = MetricManager()
    private let lock = NSLock()
    private var listening: Task<Void, Never>?

    func start(send: @escaping @Sendable (TurnHitches) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard listening == nil else { return }
        let manager = manager
        listening = Task.detached(priority: .utility) {
            for await report in manager.metricReports {
                guard let hitches = Self.turnHitches(in: report) else { continue }
                readerLog.notice("turn hitches: MetricKit timed \(hitches.turns, privacy: .public) turns, \(hitches.hitchMs, privacy: .public) ms of hitches in \(hitches.animationMs, privacy: .public) ms of turning")
                send(hitches)
            }
        }
    }

    /// The turn intervals in the report's whole-day entry; nil when it has none MetricKit timed.
    static func turnHitches(in report: MetricReport) -> TurnHitches? {
        guard !report.intervalEntries.isEmpty else { return nil }
        let measured = report.intervalEntries.fullDayEntry.values.compactMap { value -> TurnHitches.Measured? in
            guard case .signpostInterval(let m) = value else { return nil }
            return TurnHitches.Measured(name: m.signpostName, category: m.signpostCategory, turns: m.totalCount,
                                        hitchMs: m.totalHitchTime?.converted(to: .milliseconds).value,
                                        animationMs: m.totalAnimationTime?.converted(to: .milliseconds).value)
        }
        return TurnHitches.sum(measured)
    }
}

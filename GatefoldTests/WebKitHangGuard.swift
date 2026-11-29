import Foundation
import GatefoldCore
import OSLog

/// A hang guard measured on the clock, not in loop turns. On a starved runner one turn of a wait (a render through
/// the render server, a page snapshot) can take seconds, so "1200 turns of 100 ms" ran for over ten minutes on main's
/// unit job in run 46300269134, until the step budget killed the test with no message of its own.
struct HangGuard {
    let end: ContinuousClock.Instant
    init(_ limit: Duration = .seconds(120)) { end = .now + limit }
    var hasPassed: Bool { ContinuousClock.now >= end }
}

/// This process's own log since `since`, which holds WebKit's lines about its helper processes, since the app (the
/// unit tests' host) is the one that launches them.
enum ProcessLog {
    static func messages(since: Date) -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(at: store.position(date: since))
        else { return [] }
        return entries.compactMap { ($0 as? OSLogEntryLog)?.composedMessage }
    }

    /// " (starved: ...)" when this process's log since `since` shows the machine starving WebKit, else "". A test
    /// that gives up waiting on a page appends it, so CI can tell a starved runner from a broken app.
    static func starvedNote(since: Date) -> String {
        WebKitStarvation.note(in: messages(since: since))
    }
}

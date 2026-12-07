import Foundation
import XCTest

/// A read loop's check that the app it reads is still there. Reads of an app that has died don't fail: each element
/// reads as missing, so a loop waiting on the reader read a dead app to its last read. On PR 2 of gatefold#1048 the
/// app crashed in a Metal assert and the test read it for 55 minutes before its shard ran out of time (run
/// 47644157215). Every long read loop asks `ended` once a read, and stops at the first read that finds the app gone,
/// failing with that and the app's crash report, so a crash costs seconds and the failure says what happened.
@MainActor
enum AppGone {
    /// When the app was last launched (`LogMirrorOff`'s launch swap): a crash report written before it is an earlier
    /// launch's.
    static var launched: Date?

    /// Seconds a found death waits for its crash report. The simulator's app dies at once and the host's ReportCrash
    /// writes its report a moment later.
    static let reportWait: TimeInterval = 10

    /// True once `app` is no longer running, after failing the test with `what` (the wait the loop is in), the read
    /// it died at and its crash report. False while it runs, which is every read of a healthy test.
    static func ended(_ app: XCUIApplication, _ what: String, read: Int? = nil,
                      file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard app.state == .notRunning else { return false }
        let at = read.map { " at read \($0)" } ?? ""
        XCTFail("the app died: \(what) found it no longer running\(at). \(crashReport())", file: file, line: line)
        return true
    }

    /// The host folder a simulator's crash reports land in, or nil off the simulator.
    static var reportsFolder: URL? {
        ProcessInfo.processInfo.environment["SIMULATOR_HOST_HOME"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("Library/Logs/DiagnosticReports") }
    }

    /// Names the app's crash report, waiting up to `reportWait` for it to be written, or says why there is none.
    static func crashReport() -> String {
        guard let folder = reportsFolder else { return "Not on a simulator, so its crash report isn't on this host." }
        let until = Date().addingTimeInterval(reportWait)
        while true {
            switch newestReport(in: folder, since: launched) {
            case .found(let name, let written):
                return "Its crash report: \(name), written \(written.formatted(.iso8601))."
            case .unreadable(let why):
                return "Its crash reports can't be read in \(folder.path): \(why)."
            case .none(let others):
                if Date() >= until {
                    return "No Gatefold crash report in \(folder.path) \(Int(reportWait)) s on (\(others) from earlier "
                        + "launches): it ended without crashing, or the system ended it."
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
    }

    enum Report: Equatable {
        /// The newest Gatefold report written since the launch, and when.
        case found(String, Date)
        /// None since the launch; `others` Gatefold reports are older.
        case none(others: Int)
        case unreadable(String)
    }

    /// The newest `Gatefold*.ips` in `folder` written at or after `since` (any, without it).
    nonisolated static func newestReport(in folder: URL, since: Date?) -> Report {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        } catch {
            return .unreadable(error.localizedDescription)
        }
        let reports = files.filter { $0.lastPathComponent.hasPrefix("Gatefold") && $0.pathExtension == "ips" }
            .compactMap { url in
                (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate).map { (url.lastPathComponent, $0) }
            }
        let fresh = reports.filter { report in since.map { report.1 >= $0 } ?? true }
        guard let newest = fresh.max(by: { $0.1 < $1.1 }) else { return .none(others: reports.count) }
        return .found(newest.0, newest.1)
    }
}

import Foundation
import ReadiumShared
import Testing
@testable import Gatefold

/// Readium's log lines reach the reader log: on #586's failing iPad run the end hold's stop went unrecorded.
@Suite(.serialized)
struct ReadiumLogTests {
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ line: String) { lock.withLock { all.append(line) } }
        var lines: [String] { lock.withLock { all } }
    }

    /// Logs as Readium's own types do.
    private struct SpreadView: Loggable {}

    @Test func anInfoLineFromReadiumReachesTheReaderLogNamingItsFileAndADebugLineDoesNot() {
        let lines = Lines()
        ReadiumEnableLog(withMinimumSeverityLevel: .info, customLogger: ReadiumLog(sink: { lines.add($0) }))
        defer { ReadiumLog.enable() }
        let file = "/x/EPUBReflowableSpreadView.swift"
        SpreadView().log(.info, "end hold: stopped by its limit of 4.0 s", defaultFile: file, defaultLine: 3)
        SpreadView().log(.debug, "a detail", defaultFile: file, defaultLine: 4)
        #expect(lines.lines == ["readium info EPUBReflowableSpreadView: end hold: stopped by its limit of 4.0 s"])
    }
}

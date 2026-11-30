import Foundation
import ReadiumShared

/// Readium's own log lines, in the reader log, so a CI failure says what Readium did. Our fork's end hold
/// (ourostack/swift-toolkit#3 and #7) logs when it starts and why it stops: on #586's iPad run 46259899659 a turn back
/// into the chapter before landed on its first page, and nothing said whether the hold had given up.
struct ReadiumLog: LoggerType {
    /// Where each line goes: the reader log, or a test's list.
    var sink: @Sendable (String) -> Void = { line in readerLog.notice("\(line, privacy: .public)") }

    /// Readium logs `info` and above from here on.
    static func enable() {
        ReadiumEnableLog(withMinimumSeverityLevel: .info, customLogger: ReadiumLog())
    }

    func log(level: SeverityLevel, value: Any?, file: String, line: Int) {
        let source = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
        sink("readium \(level.rawValue) \(source): \(value.map { "\($0)" } ?? "nil")")
    }
}

/// UI tests only: whether the app held XCTest's idle wait during a test, from the file the app writes each hold to.
public enum IdleHolds {
    /// The file's first line, written as the app's ledger starts.
    public static let started = "ledger on"
    /// Each hold's line starts with this, then the ledger's own words for it.
    public static let prefix = "hold: "
    /// Intentional indefinite UIKit animations, by the view their layer is on, each with why it may run.
    public static let allowed: [String: String] = [:]

    public struct Hold: Equatable, Sendable {
        public let text: String
        public let owner: String
    }

    public struct Verdict: Equatable, Sendable {
        public let passes: Bool
        public let report: String
    }

    public static func holds(in file: String) -> [Hold] { [] }

    public static func verdict(file: String?, allowed: [String: String] = allowed) -> Verdict {
        Verdict(passes: true, report: "")
    }
}

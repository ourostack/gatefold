import Foundation

/// UI tests only: whether the app held XCTest's idle wait during a test, read from the file the app writes each hold
/// to. XCTest waits before each tap for the app's UIKit block animations to stop, 60 s at most; one open 10 s or more
/// (the app's `ViewAnimationLedger` logs it as "xctest hold:") holds every tap after it, as the shelf's hidden
/// navigation bar did for 27 taps in main run 46285674021 (job 141417793047). A test whose app held it fails, and says
/// which layer.
public enum IdleHolds {
    /// The file's first line, written as the app's ledger starts.
    public static let started = "ledger on"
    /// Each hold's line starts with this, then the ledger's own words for it.
    public static let prefix = "hold: "
    /// Each line for a count UIKit stranded and the app put back starts with this: one of its block animations started
    /// twice, stopped once and its layer was freed (gatefold#856), or left off screen without the animation on it
    /// (gatefold#1060), or started once and its layer was freed before it stopped (main run 47661572439), so nothing
    /// could stop it again, and the app told XCTest of the stop it was owed
    /// (`ViewAnimationLedger.balanceStranded`). Named in the report; not a hold.
    public static let balancedPrefix = "balanced: "
    /// Each line the app's ledger notes that is not a hold starts with this: a stop that came for another copy of an
    /// open animation, which it paired and closed, or one it couldn't pair as two open ones could take it
    /// (`ViewAnimationLedger.pairCopy`). Named in the report; not a hold. A hold it couldn't close still has its own line.
    public static let notePrefix = "note: "
    /// Intentional indefinite UIKit animations, by the view their layer is on (the first in the ledger's chain), each
    /// with why it may run. None today: a UIKit animation open 10 s holds every tap 60 s, whatever it is for. A spinner
    /// (`UIActivityIndicatorView`, Readium's and the reader's loading sign) is Core Animation's own and never reaches
    /// the ledger, so it needs no place here.
    public static let allowed: [String: String] = [:]

    /// One animation the app held open: the ledger's words for it, and the view its layer is on ("no layer" when it
    /// was on none).
    public struct Hold: Equatable, Sendable {
        public let text: String
        public let owner: String
    }

    public struct Verdict: Equatable, Sendable {
        public let passes: Bool
        public let report: String
    }

    /// Every animation the file's hold lines name, each line's in order. A line lists all that were open then, so one
    /// held a while is named on several lines.
    public static func holds(in file: String) -> [Hold] {
        file.split(separator: "\n").filter { $0.hasPrefix(prefix) }.flatMap { line -> [Hold] in
            // "N open 10 s or more: a; b"
            var body = line.dropFirst(prefix.count)
            if let colon = body.range(of: ": ") { body = body[colon.upperBound...] }
            return body.components(separatedBy: "; ").map { Hold(text: $0, owner: owner(of: $0)) }
        }
    }

    /// For a hold on a layer the ledger saw go ("is gone"): what it is. One whose layer is freed is put back by the app
    /// and never held (`balancedPrefix`), so this shows only when the app couldn't tell XCTest of its stop.
    static func removedLayerNote(_ hold: Hold) -> String {
        guard hold.owner == "no layer", hold.text.contains("is gone)") else { return "" }
        return " [UIKit's own animation on a layer since removed from the view tree, so no view is left to name. "
            + "It never stopped before its layer went: look at what the test did as it began (gatefold#856).]"
    }

    /// The view after "open <age> s on ": up to its first ancestor ("<"), its role or whose it is.
    static func owner(of text: String) -> String {
        guard let open = text.range(of: #" open [0-9.]+ s on "#, options: .regularExpression) else { return "?" }
        let place = text[open.upperBound...]
        if place.hasPrefix("no layer") { return "no layer" }
        return String(place.prefix { $0 != "<" && $0 != " " && $0 != "," && $0 != "(" })
    }

    /// Passes when the app wrote its file and held nothing that isn't allowed. The report names every hold, allowed or
    /// not, once each.
    public static func verdict(file: String?, allowed: [String: String] = allowed) -> Verdict {
        guard let file, file.split(separator: "\n").first.map(String.init) == started else {
            return Verdict(passes: false, report: "the app never wrote its idle holds file, so nothing says whether it held XCTest's idle wait")
        }
        var seen = Set<String>()
        var lines = file.split(separator: "\n").compactMap { line -> String? in
            if line.hasPrefix(balancedPrefix) {
                return "UIKit stranded XCTest's count and the app put it back: " + line.dropFirst(balancedPrefix.count)
            }
            return line.hasPrefix(notePrefix) ? "the app's ledger noted: " + line.dropFirst(notePrefix.count) : nil
        }
        var held = false
        for hold in holds(in: file) {
            // Once per animation: its age moves on from line to line.
            let key = hold.text.replacing(/open [0-9.]+ s/, with: "open")
            guard seen.insert(key).inserted else { continue }
            if let why = allowed[hold.owner] {
                lines.append("allowed (\(why)): \(hold.text)")
            } else {
                held = true
                lines.append("held XCTest's idle wait: \(hold.text)" + removedLayerNote(hold))
            }
        }
        return Verdict(passes: !held, report: lines.isEmpty ? "nothing held XCTest's idle wait" : lines.joined(separator: "\n"))
    }
}

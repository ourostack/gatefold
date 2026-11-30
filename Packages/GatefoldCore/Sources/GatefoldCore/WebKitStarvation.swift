import Foundation

/// Signs in the app's own log that the machine starved WebKit: a WebContent process that took over 10 s to launch,
/// or the GPU process killed as unresponsive. On main's unit job in run 46300269134 both came before
/// NavigatorReleaseTests sat waiting for a page until the step budget killed it. A test that gives up on WebKit
/// appends `note(in:)` to its failure, so CI can tell a starved runner from a broken app by the word "starved".
public enum WebKitStarvation {
    /// Seconds to launch a WebContent process past which the machine counts as starved.
    public static let slowLaunch = 10.0

    /// What starved WebKit, one phrase per kind of sign; empty when the log shows none.
    public static func signs(in messages: some Sequence<String>) -> [String] {
        var slowest = 0.0
        var gpuKills = 0
        for message in messages {
            // Counted from the GPU process's own line: each page's web process logs the same exit again.
            if message.contains("GPUProcessProxy::gpuProcessExited: reason=Unresponsive") { gpuKills += 1 }
            if let seconds = launchSeconds(message) { slowest = max(slowest, seconds) }
        }
        var signs: [String] = []
        if slowest > slowLaunch {
            signs.append("a WebContent process took \((slowest * 10).rounded() / 10) s to launch")
        }
        if gpuKills > 0 {
            signs.append("the GPU process was killed as unresponsive \(gpuKills == 1 ? "once" : "\(gpuKills) times")")
        }
        return signs
    }

    /// " (starved: ...)" for a failure message, or "" when the log shows no starvation.
    public static func note(in messages: some Sequence<String>) -> String {
        let signs = signs(in: messages)
        return signs.isEmpty ? "" : " (starved: \(signs.joined(separator: "; ")))"
    }

    /// The seconds in "WebContent process (0x...) took N seconds to launch".
    private static func launchSeconds(_ message: String) -> Double? {
        guard message.contains("WebContent process"),
              let took = message.range(of: "took "),
              let unit = message.range(of: " seconds to launch", range: took.upperBound..<message.endIndex)
        else { return nil }
        return Double(message[took.upperBound..<unit.lowerBound])
    }
}

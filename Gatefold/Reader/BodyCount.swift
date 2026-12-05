import UIKit

/// Probe only (`-GatefoldCountBodies`): SwiftUI body evaluations by view, and changes to the page's frame and insets,
/// logged at each controls toggle as "CONTROLSGRAPH" lines.
@MainActor
enum BodyCount {
    static let on = LaunchOptions.isUITest && UserDefaults.standard.bool(forKey: "GatefoldCountBodies")
    private static var counts: [String: Int] = [:]

    static func tick(_ name: String) {
        guard on else { return }
        counts[name, default: 0] += 1
    }

    /// The counts since the last take, then cleared.
    static func take() -> String {
        defer { counts = [:] }
        return counts.isEmpty ? "none" : counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }
}

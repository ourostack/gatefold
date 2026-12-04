import XCTest

extension XCUIElement {
    /// The element's value as text, from one snapshot, which throws rather than fails when nothing matches. Reading
    /// `value` of an element that isn't there fails the test at once ("Failed to get matching snapshot"), and on a
    /// starved runner a probe can still be coming up when a test first reads it: main's App run 47383108833 failed a
    /// refused-jump arm that way, its reader opening 12 s after the read. One snapshot also leaves no gap between a check
    /// that the element is there and the read. `missing` stands for an element not there, `unset` for one with no text.
    /// Meant for probes and small controls: a snapshot takes the element's whole subtree.
    @MainActor
    func valueText(missing: String = "", unset: String = "") -> String {
        guard let shot = try? snapshot() else { return missing }
        return shot.value as? String ?? unset
    }
}

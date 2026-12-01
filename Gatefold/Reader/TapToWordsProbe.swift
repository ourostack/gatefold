import UIKit

/// PROBE only, never merged: the time from a search result's tap to its words on screen, and main's gaps meanwhile.
/// `veil: jump N … after it began` starts its clock when `go` first runs, and the search sheet's close (with its
/// keyboard) can hold main for 1.2 to 1.4 s before or after that (CI runs 46694846968, 46701994522), so the two are not
/// like for like. This clock starts at the tap. Lines start "PROBE tap".
@MainActor
enum TapToWordsProbe {
    private static var tappedAt: ContinuousClock.Instant?
    private static var taps = 0
    private static var scrolled = false
    private static var keyboardHeight = 0
    private static var observing = false

    /// UI tests only: end editing (the keyboard goes down) before the sheet is dismissed.
    static var resignFirst: Bool { LaunchOptions.isUITest && UserDefaults.standard.bool(forKey: "GatefoldProbeResignFirst") }

    /// The keyboard's height on screen, followed from the first search sheet on.
    static func watchKeyboard() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                               queue: .main) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            MainActor.assumeIsolated {
                let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds ?? .zero
                keyboardHeight = Int(max(0, screen.maxY - end.minY))
            }
        }
        NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { keyboardHeight = 0 }
        }
    }

    /// A search result was tapped: the clock starts, and main's gaps over 100 ms are noted for 4 s.
    static func tapped() {
        taps += 1
        let tap = taps
        let start = ContinuousClock.now
        tappedAt = start
        scrolled = false
        let resign = resignFirst
        readerLog.notice("PROBE tap \(tap, privacy: .public): a search result; keyboard \(keyboardHeight, privacy: .public) pt on screen; resign first \(resign, privacy: .public)")
        if resign {
            let ended = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            readerLog.notice("PROBE tap \(tap, privacy: .public): editing ended before the dismiss: \(ended, privacy: .public)")
        }
        Task { @MainActor in
            var last = start
            var gaps: [String] = []
            var longest = 0
            while ms(from: start, to: .now) < 4_000 {
                try? await Task.sleep(for: .milliseconds(5))
                let now = ContinuousClock.now
                let gap = ms(from: last, to: now)
                if gap >= 100 { gaps.append("\(gap) ms from \(ms(from: start, to: last)) ms") }
                longest = max(longest, gap)
                last = now
            }
            readerLog.notice("PROBE tap \(tap, privacy: .public): main's longest gap \(longest, privacy: .public) ms; gaps over 100 ms in the 4 s after the tap: \(gaps.isEmpty ? "none" : gaps.joined(separator: ", "), privacy: .public)")
        }
    }

    /// The page under the jump moved in its scroll view (the first time after the tap).
    static func pageScrolled() {
        guard let tappedAt, !scrolled else { return }
        scrolled = true
        readerLog.notice("PROBE tap \(taps, privacy: .public): the page scrolled \(ms(from: tappedAt, to: .now), privacy: .public) ms after the tap")
    }

    static func arrived(jump: Int) {
        guard let tappedAt else { return }
        readerLog.notice("PROBE tap \(taps, privacy: .public): jump \(jump, privacy: .public) arrived \(ms(from: tappedAt, to: .now), privacy: .public) ms after the tap")
    }

    /// His match's words are on screen: the veil lifted, or with no veil the page arrived. The clock stops.
    static func wordsOnScreen(jump: Int, _ how: String) {
        guard let tappedAt else { return }
        readerLog.notice("PROBE tap \(taps, privacy: .public): words on screen \(ms(from: tappedAt, to: .now), privacy: .public) ms after the tap (\(how, privacy: .public)), jump \(jump, privacy: .public)")
        self.tappedAt = nil
    }

    private static func ms(from a: ContinuousClock.Instant, to b: ContinuousClock.Instant) -> Int {
        let d = (b - a).components
        return Int(d.seconds * 1_000 + d.attoseconds / 1_000_000_000_000_000)
    }
}

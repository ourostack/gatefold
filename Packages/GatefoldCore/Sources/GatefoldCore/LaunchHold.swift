/// The launch's hold, for counts-only telemetry: the longest gap between the frames the app drew in the 5 s after the
/// first (each a turn of the main thread's display link), in the buckets `bucket(ms:)` names, whether the launch was
/// cold or warm, and how long after the first frame the shelf's covers were drawn (`coversDrawn(at:)`). CI's simulators held 1.7 to 3.4 s after the first frame even on quiet runners (gatefold probe run
/// 46546704347), so only devices can say whether he feels any of it. Nothing about the books or the shelf.
///
/// The app calls `frame(at:)` with each frame's time until `isOver`, or `left()` if it leaves the screen first, then
/// sends `report` if there is one.
public struct LaunchHold: Sendable {
    /// The window after the first frame, in seconds.
    public static let window = 5.0
    /// The app not run for longer than this, in seconds, its launch is cold.
    public static let warmFor = 3_600.0

    /// The app's last run, kept from one launch to the next.
    public struct Launch: Codable, Equatable, Sendable {
        /// When it last ran, in seconds since 1970.
        public var ranAt: Double
        /// Its build then.
        public var build: String
        public init(ranAt: Double, build: String) {
            self.ranAt = ranAt
            self.build = build
        }
    }

    /// Cold: the first launch of this build (installed or updated), or the first after the app hasn't run for an hour,
    /// when its code is unlikely to still be in memory. Warm: it ran this build within the hour. The device's boot time
    /// would say more, but Apple lets nothing derived from it leave the device (required reason 35F9.1).
    public enum Kind: String, Sendable { case cold, warm }

    /// What the launch opened to: the shelf, or a book reopened over it.
    public enum Opens: String, Sendable { case shelf, book }

    private let firstFrame: Double
    private var last: Double
    private var longest = 0.0
    private var leftTheScreen = false
    public private(set) var isOver = false

    public init(firstFrame: Double) {
        self.firstFrame = firstFrame
        last = firstFrame
    }

    /// The hold's bucket: <100ms, <250ms, <500ms, <1s, <2s or >=2s.
    public static func bucket(ms: Int) -> String {
        switch ms {
        case ..<100: "<100ms"
        case ..<250: "<250ms"
        case ..<500: "<500ms"
        case ..<1000: "<1s"
        case ..<2000: "<2s"
        default: ">=2s"
        }
    }

    /// A frame at `seconds`. A gap that began inside the window counts whole; the first frame after it ends the watch.
    public mutating func frame(at seconds: Double) {
        guard !isOver else { return }
        longest = max(longest, seconds - last)
        last = seconds
        if seconds >= firstFrame + Self.window { isOver = true }
    }

    /// The app left the screen: it draws no frames off it, and the gap would be the time away. The watch ends unsent.
    public mutating func left() {
        guard !isOver else { return }
        leftTheScreen = true
        isOver = true
    }

    /// How long after the first frame the shelf's covers were drawn, in milliseconds: nil until then, and if they
    /// weren't drawn inside the window.
    public private(set) var coversDrawnMs: Int?

    /// The shelf's covers were drawn on the frame at `seconds`. Only the first time counts, and only inside the window.
    public mutating func coversDrawn(at seconds: Double) {
        guard !isOver, coversDrawnMs == nil, seconds <= firstFrame + Self.window else { return }
        coversDrawnMs = Int((max(0, seconds - firstFrame) * 1_000).rounded())
    }

    /// The shelf's covers are drawn when every cover in view is `settled` (its jacket, or its typeset cover when the
    /// book has none). A shelf with no cover in view yet, before its first layout says which are, isn't.
    public static func coversDrawn(inView: some Collection<String>, settled: (String) -> Bool) -> Bool {
        !inView.isEmpty && inView.allSatisfy(settled)
    }

    /// The longest gap between frames so far, in milliseconds.
    public var longestMs: Int { Int((longest * 1_000).rounded()) }

    /// The hold to send, once the window is over on the screen; nil before, or if the app left the screen.
    public var report: Int? { isOver && !leftTheScreen ? longestMs : nil }

    /// This launch's kind, from its build and the time now (seconds since 1970) against the last run.
    public static func kind(build: String, now: Double, last: Launch?) -> Kind {
        guard let last, last.build == build else { return .cold }
        let away = now - last.ranAt
        return away >= 0 && away <= warmFor ? .warm : .cold
    }
}

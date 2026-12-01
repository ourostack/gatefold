/// The launch's hold, for counts-only telemetry: the longest the screen went without a new frame in the 5 s after the
/// first, in the buckets `bucket(ms:)` names, and whether the launch was cold or warm. CI's simulators held 1.7 to 3.4 s
/// after the first frame even on quiet runners (gatefold probe run 46546704347), mostly in Metal's shader compiles and
/// the system's own work, so only devices can say whether he feels any of it. Nothing about the books or the shelf.
///
/// The app calls `frame(at:)` with each frame's time (a display link) until `isOver`.
public struct LaunchHold: Sendable {
    /// The window after the first frame, in seconds.
    public static let window = 5.0

    /// What a launch is known by, kept from one launch to the next.
    public struct Launch: Codable, Equatable, Sendable {
        /// When the device last started, to the second.
        public var bootedAt: Int
        /// The app's build.
        public var build: String
        public init(bootedAt: Int, build: String) {
            self.bootedAt = bootedAt
            self.build = build
        }
    }

    /// Cold: the first launch since the device started or the app was updated, so none of its code is in memory or in
    /// the system's caches. Warm: launched before since.
    public enum Kind: String, Sendable { case cold, warm }

    private let firstFrame: Double
    private var last: Double
    private var longest = 0.0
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

    /// The longest gap between frames so far, in milliseconds.
    public var longestMs: Int { Int((longest * 1_000).rounded()) }

    public static func kind(_ now: Launch, last: Launch?) -> Kind {
        last == now ? .warm : .cold
    }
}

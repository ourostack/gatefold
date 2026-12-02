/// An open's main-thread holds, for counts-only telemetry (gatefold#832): in the 30 s after he asks for a book, each
/// gap of 100 ms or more between the frames the app drew (each a turn of the main thread's display link), counted by
/// bucket, and the longest. A quiet simulator held main 2.1 to 2.2 s before the first page in every open in a fresh
/// process, and up to 1.1 s more in some once the page count began; only devices can say whether he feels either.
/// Nothing about the book.
///
/// The app calls `frame(at:)` with each frame's time until `isOver`, or `left()` if it leaves the screen first, then
/// sends `report` if there is one.
public struct OpenHolds: Sendable {
    /// The window after he asks for the book, in seconds.
    public static let window = 30.0
    /// A gap this long or longer is a hold.
    public static let holdMs = 100

    /// A hold's range: 100-250, 250-500, 500-1000, 1000-2000 or >=2000 ms.
    public enum Bucket: String, CaseIterable, Sendable {
        case to250 = "100_250", to500 = "250_500", to1000 = "500_1000", to2000 = "1000_2000", over2000 = "ge2000"
    }

    /// One open's holds.
    public struct Report: Sendable, Equatable {
        public private(set) var counts: [Bucket: Int] = [:]
        public private(set) var longestMs = 0
        public var holds: Int { counts.values.reduce(0, +) }
        public func count(_ bucket: Bucket) -> Int { counts[bucket] ?? 0 }
        mutating func add(ms: Int) {
            longestMs = max(longestMs, ms)
            guard let bucket = OpenHolds.bucket(ms: ms) else { return }
            counts[bucket, default: 0] += 1
        }
    }

    /// The hold's bucket; nil under `holdMs`.
    public static func bucket(ms: Int) -> Bucket? {
        switch ms {
        case ..<holdMs: nil
        case ..<250: .to250
        case ..<500: .to500
        case ..<1000: .to1000
        case ..<2000: .to2000
        default: .over2000
        }
    }

    private let asked: Double
    private var last: Double
    private var counted = Report()
    private var leftTheScreen = false
    public private(set) var isOver = false

    /// He asked for the book at `asked` (seconds, the display link's clock).
    public init(asked: Double) {
        self.asked = asked
        last = asked
    }

    /// A frame at `seconds`. A gap that began inside the window counts whole; the first frame after it ends the watch.
    public mutating func frame(at seconds: Double) {
        guard !isOver else { return }
        counted.add(ms: Int(((seconds - last) * 1_000).rounded()))
        last = seconds
        if seconds >= asked + Self.window { isOver = true }
    }

    /// The app left the screen: it draws no frames off it, and the gap would be the time away. The watch ends unsent.
    public mutating func left() {
        guard !isOver else { return }
        leftTheScreen = true
        isOver = true
    }

    /// The longest gap between frames so far, in milliseconds.
    public var longestMs: Int { counted.longestMs }

    /// The holds to send, once the window is over on the screen; nil before, or if the app left the screen.
    public var report: Report? { isOver && !leftTheScreen ? counted : nil }
}

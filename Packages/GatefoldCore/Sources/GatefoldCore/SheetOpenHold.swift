/// A sheet's open as he saw it, for counts-only telemetry (gatefold#1122): the longest gap between the frames the app
/// drew in the 1.5 s after he asked for the sheet, which holds its build and its rise. On CI's simulator Search's first
/// open in a launch held main 100 to 340 ms longer than its repeats, nearly all of it Swift's runtime answering
/// conformance questions about types it hadn't met, at about 1.4 ms each (probe runs 47763684711, 47768287691), and the
/// launch's first sheet of any kind held 19 to 172 ms longer than its own repeats (probe run 47757689696). Only a device
/// can say whether he feels either. Nothing about the book or the sheet's words.
///
/// The app calls `frame(at:)` with each frame's time until `isOver`, or `left()` if it leaves the screen first, then
/// sends `longestMsToSend` if there is one.
public struct SheetOpenHold: Sendable {
    /// The window after he asks, in seconds: the sheet's rise takes about half a second.
    public static let window = 1.5

    /// The longest gap's range, 50 ms wide up to 200 ms, where a first open and its repeats differ.
    public static func bucket(ms: Int) -> String {
        switch ms {
        case ..<50: "lt50"
        case ..<100: "50_100"
        case ..<150: "100_150"
        case ..<200: "150_200"
        case ..<300: "200_300"
        case ..<500: "300_500"
        case ..<1000: "500_1000"
        default: "ge1000"
        }
    }

    /// Which open of the launch each ask is: the first of its sheet, and the first sheet of any kind.
    public struct Tally: Sendable {
        private var seen: Set<String> = []

        public init() {}

        public mutating func asked(_ sheet: String) -> (firstOfSheet: Bool, firstSheet: Bool) {
            let firstSheet = seen.isEmpty
            let firstOfSheet = seen.insert(sheet).inserted
            return (firstOfSheet, firstSheet)
        }
    }

    private let asked: Double
    private var last: Double
    private var leftTheScreen = false
    public private(set) var longestMs = 0
    public private(set) var isOver = false

    /// He asked for the sheet at `asked` (seconds, the display link's clock).
    public init(asked: Double) {
        self.asked = asked
        last = asked
    }

    /// A frame at `seconds`. A gap that began inside the window counts whole; the first frame after it ends the watch.
    public mutating func frame(at seconds: Double) {
        guard !isOver else { return }
        longestMs = max(longestMs, Int(((seconds - last) * 1_000).rounded()))
        last = seconds
        if seconds >= asked + Self.window { isOver = true }
    }

    /// The app left the screen: it draws no frames off it, and the gap would be the time away. The watch ends unsent.
    public mutating func left() {
        guard !isOver else { return }
        leftTheScreen = true
        isOver = true
    }

    /// The longest gap to send, once the window is over on the screen; nil before, or if the app left the screen.
    public var longestMsToSend: Int? { isOver && !leftTheScreen ? longestMs : nil }
}

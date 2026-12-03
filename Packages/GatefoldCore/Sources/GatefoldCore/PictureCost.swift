/// What the reader's pictures of the page cost the main thread (gatefold#850). A picture (`snapshot()`) asks each
/// visible web view for its own snapshot, and WebKit holds main while the render server draws it; then the parts are
/// drawn into one picture, which waits again for their surfaces. On four green main runs these pictures held main
/// 1.0 to 1.9 s, 24 times. The tally counts pictures, their web view snapshots and main's time in each part, so a
/// landing's log line can say what its wait for a settled page cost.
public struct PictureCost: Sendable, Equatable {
    /// A picture that held main this long or more is slow.
    public static let slowMs = 250.0

    public private(set) var pictures = 0
    public private(set) var webSnapshots = 0
    /// Main's time inside WebKit's snapshot calls, waiting on the render server.
    public private(set) var serverMs = 0.0
    /// Main's time drawing the parts into one picture.
    public private(set) var drawingMs = 0.0
    /// Pictures that held main `slowMs` or more.
    public private(set) var slow = 0

    public init() {}

    public var mainMs: Double { serverMs + drawingMs }

    /// One picture: main's time in each of its web view snapshot calls, and in drawing it.
    public mutating func add(serverMs snapshots: [Double], drawingMs drawing: Double) {
        let server = snapshots.reduce(0, +)
        pictures += 1
        webSnapshots += snapshots.count
        serverMs += server
        drawingMs += drawing
        if server + drawing >= Self.slowMs { slow += 1 }
    }

    /// The pictures taken since `earlier`, a copy of this tally.
    public func since(_ earlier: PictureCost) -> PictureCost {
        var cost = PictureCost()
        cost.pictures = pictures - earlier.pictures
        cost.webSnapshots = webSnapshots - earlier.webSnapshots
        cost.serverMs = serverMs - earlier.serverMs
        cost.drawingMs = drawingMs - earlier.drawingMs
        cost.slow = slow - earlier.slow
        return cost
    }

    public var line: String {
        guard pictures > 0 else { return "no pictures" }
        func ms(_ value: Double) -> Int { Int(value.rounded()) }
        return "\(pictures) picture\(pictures == 1 ? "" : "s") (\(webSnapshots) web view snapshot\(webSnapshots == 1 ? "" : "s")), "
            + "\(ms(mainMs)) ms on main: \(ms(serverMs)) waiting on the render server, \(ms(drawingMs)) drawing; "
            + "\(slow) of \(ms(Self.slowMs)) ms or more"
    }
}

/// What the reader's pictures of the page cost the main thread (gatefold#850). A picture (`snapshot()`) asks each
/// visible web view for its own snapshot, and WebKit holds main while the render server draws it; then the parts are
/// drawn into one picture, which waits again for their surfaces. On four green main runs these pictures held main
/// 1.0 to 1.9 s, 24 times. The tally counts pictures, their web view snapshots and main's time in each part, so a
/// landing's log line can say what its wait for a settled page cost. A picture counts as only judging the page (whether
/// it has painted and stopped changing) until `markUsed` says its pixels were kept: the veil, the curl's pages, the
/// unfold's held page. That split says whether the looks or the kept pictures cost main.
public struct PictureCost: Sendable, Equatable {
    /// A picture that held main this long or more is slow.
    public static let slowMs = 250.0

    public private(set) var pictures = 0
    public private(set) var webSnapshots = 0
    /// Main's time inside WebKit's snapshot calls, waiting on the render server.
    public private(set) var serverMs = 0.0
    /// Main's time drawing the parts into one picture.
    public private(set) var drawingMs = 0.0
    /// Pictures whose parts were drawn again into a new one on main, rather than kept as a web view snapshot gave them
    /// (gatefold#991): the drawing waits for the snapshot's surface and copies every pixel.
    public private(set) var redrawn = 0
    /// Pictures that held main `slowMs` or more.
    public private(set) var slow = 0
    /// Pictures whose pixels were kept, and main's time in them.
    public private(set) var used = 0
    public private(set) var usedMs = 0.0

    public init() {}

    public var mainMs: Double { serverMs + drawingMs }
    /// Pictures taken only to judge the page, and main's time in them.
    public var judging: Int { pictures - used }
    public var judgingMs: Double { mainMs - usedMs }

    /// One picture: main's time in each of its web view snapshot calls, and in drawing it, and whether its parts were
    /// drawn again into a new picture. Returns its main time, for `markUsed` if its pixels are kept.
    @discardableResult
    public mutating func add(serverMs snapshots: [Double], drawingMs drawing: Double, redrawn: Bool = true) -> Double {
        let server = snapshots.reduce(0, +)
        pictures += 1
        if redrawn { self.redrawn += 1 }
        webSnapshots += snapshots.count
        serverMs += server
        drawingMs += drawing
        if server + drawing >= Self.slowMs { slow += 1 }
        return server + drawing
    }

    /// A picture taken for `mainMs` had its pixels kept.
    public mutating func markUsed(_ mainMs: Double) {
        used += 1
        usedMs += mainMs
    }

    /// The pictures taken since `earlier`, a copy of this tally.
    public func since(_ earlier: PictureCost) -> PictureCost {
        var cost = PictureCost()
        cost.pictures = pictures - earlier.pictures
        cost.webSnapshots = webSnapshots - earlier.webSnapshots
        cost.serverMs = serverMs - earlier.serverMs
        cost.drawingMs = drawingMs - earlier.drawingMs
        cost.redrawn = redrawn - earlier.redrawn
        cost.slow = slow - earlier.slow
        cost.used = used - earlier.used
        cost.usedMs = usedMs - earlier.usedMs
        return cost
    }

    public var line: String {
        guard pictures > 0 else { return "no pictures" }
        func ms(_ value: Double) -> Int { Int(value.rounded()) }
        return "\(pictures) picture\(pictures == 1 ? "" : "s"), \(used) used and \(judging) only judging the page "
            + "(\(webSnapshots) web view snapshot\(webSnapshots == 1 ? "" : "s")), "
            + "\(ms(mainMs)) ms on main: \(ms(usedMs)) used, \(ms(judgingMs)) judging; "
            + "\(ms(serverMs)) waiting on the render server, \(ms(drawingMs)) drawing; "
            + "\(slow) of \(ms(Self.slowMs)) ms or more"
    }
}

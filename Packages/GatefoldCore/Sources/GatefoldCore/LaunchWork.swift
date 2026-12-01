public struct LaunchWork: Sendable {
    public struct Piece: Equatable, Sendable {
        public var name: String
        public var atMs: Int
        public var ms: Int
        public init(name: String, atMs: Int, ms: Int) { self.name = name; self.atMs = atMs; self.ms = ms }
    }
    public init() {}
    public mutating func firstFrame(at seconds: Double) {}
    public mutating func did(_ name: String, from start: Double, to end: Double) {}
    public var pieces: [Piece] { [] }
    public var longest: Piece? { nil }
    public var isWithinBar: Bool { false }
    public func isClosed(at seconds: Double) -> Bool { false }
    public var text: String { "" }
}

public struct ShelfQuiet: Sendable {
    public init(firstFrameMs: Int) {}
    public mutating func ran(from start: Int, to end: Int) {}
    public func isQuiet(at ms: Int) -> Bool { false }
}

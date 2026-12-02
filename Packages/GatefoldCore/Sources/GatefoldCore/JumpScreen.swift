/// What the screen showed through a jump that put up no veil, frame by frame (gatefold#870). The veil was there to
/// hide a blank page, a page half laid out, or the old page flashing past on its way to the new one. With no veil,
/// each frame must show the old page or the new one, in words, with one move between them. UI tests read it.
public struct JumpScreen: Equatable, Sendable {
    /// One frame of the page.
    public struct Frame: Equatable, Sendable {
        /// What the page showed (`PageShows`).
        public var shows: PageShows
        /// The page the document stood on ("web view:page"), or nil while it was between two (mid-scroll).
        public var page: String?
        /// The document's laid-out width, 0 with no web view in view.
        public var width: Int
        public init(shows: PageShows, page: String?, width: Int) {
            self.shows = shows
            self.page = page
            self.width = width
        }
    }

    public var frames = 0
    /// Frames that showed a spinner or a bare page instead of words.
    public var notWords = 0
    /// Frames between two pages (mid-scroll).
    public var between = 0
    /// Frames whose document had another laid-out width than the frame before: the page laid out again.
    public var relaid = 0
    /// The pages it stood on, in order, once for each stay.
    public var pages: [String] = []
    /// Pictures of the page taken through the jump, and how many came back blank (bare paper or black).
    public var shots = 0
    public var blankShots = 0

    /// Moves from one page to another.
    public var moves: Int { max(0, pages.count - 1) }
    /// Pages stood on besides the old one and the new one.
    public var flashes: Int { max(0, pages.count - 2) }

    /// Words in every frame, never laid out again, no picture blank, and at most the one move from the old page to the
    /// new. A watch that saw no page or took no picture judged nothing, so it is not clean either.
    public var clean: Bool {
        !pages.isEmpty && shots > 0 && notWords == 0 && relaid == 0 && blankShots == 0 && flashes == 0
    }

    public static func judge(_ frames: [Frame], blankShots: [Bool]) -> JumpScreen {
        var screen = JumpScreen()
        screen.frames = frames.count
        var width: Int?
        for frame in frames {
            if frame.shows != .words { screen.notWords += 1 }
            if let page = frame.page {
                if screen.pages.last != page { screen.pages.append(page) }
            } else if frame.shows == .words {
                screen.between += 1
            }
            if frame.width > 0 {
                if let width, width != frame.width { screen.relaid += 1 }
                width = frame.width
            }
        }
        screen.shots = blankShots.count
        screen.blankShots = blankShots.filter { $0 }.count
        return screen
    }

    public var summary: String {
        let route = pages.isEmpty ? "none" : pages.joined(separator: " > ")
        return "clean \(clean ? "yes" : "no"); frames \(frames), not words \(notWords), between pages \(between), "
            + "laid out again \(relaid), pages \(route) (\(moves) move\(moves == 1 ? "" : "s")), pictures \(shots), blank \(blankShots)"
    }
}

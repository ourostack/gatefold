import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The fold of a foldable display, as `GeometryProxy.reservedRegions(kind: .division, options: .includeInactive)`
/// reports it, in the reader container's coordinates. When the device is flat the region is inactive and may
/// have zero width.
public struct FoldRegion: Equatable, Sendable {
    public var frame: CGRect
    public var isActive: Bool

    public init(frame: CGRect, isActive: Bool) {
        self.frame = frame
        self.isActive = isActive
    }

    /// A fold that runs top to bottom, like a book's spine.
    var isVertical: Bool { frame.height > frame.width }
}

/// The hinge, as `onHingeChange` reports it. It drives the spine shadow, and one layout decision: a bent
/// device whose fold runs across this screen stands as a tabletop (the division region alone can't say so; the
/// Duo reports its fold inactive whether flat or half open). Bent with the fold upright, it is a book's spread.
public enum HingeState: Equatable, Sendable {
    case none
    case closed
    case partiallyOpen(angleDegrees: Double)
    case fullyOpen
}

/// How the reader presents the book.
public enum Posture: String, CaseIterable, Sendable {
    /// One page.
    case single
    /// Two facing pages with the gutter on the fold.
    case spread
    /// Half open, stood on a table: the page fills the screen, and its controls float over the lower half as one
    /// deck of glass while they are up.
    case tabletop
}

/// How many columns Readium should lay out.
public enum ColumnCount: String, Sendable {
    case one
    case two
}

public struct LayoutInput: Equatable, Sendable {
    public var containerSize: CGSize
    public var division: FoldRegion?
    public var hinge: HingeState
    /// Overrides the posture, for UI tests and screenshots.
    public var forced: Posture?
    /// The posture on screen now. A shut inner screen keeps it until the app moves to the cover.
    public var shown: Posture?

    public init(containerSize: CGSize, division: FoldRegion? = nil, hinge: HingeState = .none, forced: Posture? = nil,
                shown: Posture? = nil) {
        self.containerSize = containerSize
        self.division = division
        self.hinge = hinge
        self.forced = forced
        self.shown = shown
    }
}

public struct ReaderLayout: Equatable, Sendable {
    public var posture: Posture
    /// Where the page (the navigator) goes.
    public var pageFrame: CGRect
    /// The spine between facing pages; nothing tappable may sit here.
    public var gutter: CGRect?
    public var columns: ColumnCount
    /// 0...1, a shadow at the spine that deepens as the device bends. Effect only.
    public var spineShadow: Double
    /// Room a scrolling page keeps clear above its first line inside itself (`PageSafeArea.placing`), on top of
    /// `PageSafeArea.textTopInset`: a scrolling page stays at the screen's top so its text runs there.
    public var textTopClearance: CGFloat = 0
}

public enum ReaderLayoutResolver {
    /// The narrowest gutter that still reads as a spine.
    public static let minimumGutter: CGFloat = 44
    /// Below this width a spread's pages get too narrow to read (Split View, narrow windows).
    public static let minimumSpreadWidth: CGFloat = 700
    /// Clear space either side of an active fold.
    static let foldMargin: CGFloat = 12

    public static func resolve(_ input: LayoutInput) -> ReaderLayout {
        let bounds = CGRect(origin: .zero, size: input.containerSize)
        let fold = input.division.flatMap { region -> FoldRegion? in
            // A fold must lie inside the container (it can be reported for another window or screen).
            let probe = region.frame.width == 0 || region.frame.height == 0
                ? region.frame.insetBy(dx: -0.5, dy: -0.5)
                : region.frame
            return bounds.intersects(probe) ? region : nil
        }
        let shadow = spineShadow(for: input.hinge)

        // A forced spread only where a spread fits: on a portrait or narrow screen (the Duo's cover screen, a
        // portrait iPad) two pages are columns too narrow to read, a layout no reader reaches (gatefold#303).
        let forced = input.forced == .spread && !fitsSpread(bounds) ? .single : input.forced
        switch forced ?? posture(bounds: bounds, fold: fold, hinge: input.hinge, shown: input.shown) {
        case .single:
            return ReaderLayout(posture: .single, pageFrame: bounds, gutter: nil, columns: .one, spineShadow: 0)
        case .spread:
            let spine: CGRect
            if let fold, fold.isVertical {
                let width = max(minimumGutter, fold.isActive ? fold.frame.width + 2 * foldMargin : 0)
                spine = CGRect(x: fold.frame.midX - width / 2, y: 0, width: width, height: bounds.height)
            } else {
                spine = CGRect(x: bounds.midX - minimumGutter / 2, y: 0, width: minimumGutter, height: bounds.height)
            }
            return ReaderLayout(posture: .spread, pageFrame: bounds, gutter: spine, columns: .two, spineShadow: shadow)
        case .tabletop:
            // The page it is flat, so bending the hinge re-lays out nothing: an opaque deck below the fold that never
            // went away cut the text off mid-line (Ari, 2026-11-27). The deck floats over the page with the controls.
            return ReaderLayout(posture: .tabletop, pageFrame: bounds, gutter: nil, columns: .one, spineShadow: 0)
        }
    }

    /// Landscape and at least `minimumSpreadWidth` wide: room for two readable pages side by side.
    private static func fitsSpread(_ bounds: CGRect) -> Bool {
        bounds.width > bounds.height && bounds.width >= minimumSpreadWidth
    }

    private static func posture(bounds: CGRect, fold: FoldRegion?, hinge: HingeState, shown: Posture?) -> Posture {
        let wide = fitsSpread(bounds)
        if let fold {
            // Shut, with the app still on the wide inner screen for the moment before it moves to the cover: nobody
            // sees this screen, so it keeps what it showed. A spread laid out here began an unfold as the book closed,
            // and its restore ran into the cover's (Real unfold at bc72d70: his words lost on the cover).
            // Never one page: arriving from the cover, a frame with the hinge still closed gets the spread it always had.
            if hinge == .closed, wide, let shown, shown != .single { return shown }
            // Bent with the fold across the screen: stood on a table, the page on the top half, the controls on the
            // bottom. Bent with the spine upright it is held like a book, a page each side of the fold, and opening it
            // flat moves nothing (gatefold#646, #647).
            if case .partiallyOpen = hinge, !fold.isVertical { return .tabletop }
            if fold.isVertical {
                return wide ? .spread : .single
            }
            // A horizontal fold: tabletop only while the device is actually bent.
            return fold.isActive ? .tabletop : .single
        }
        // No fold: iPad and Mac. Facing pages when there is room for two readable pages.
        return wide && bounds.width >= 900 ? .spread : .single
    }

    private static func spineShadow(for hinge: HingeState) -> Double {
        guard case let .partiallyOpen(angle) = hinge else { return 0 }
        return min(1, max(0, (180 - angle) / 90))
    }
}

/// Page text never starts under the status bar or a camera: the folded Duo's cutout sits inside the
/// page's top margin, so the page itself moves down until its first line is clear.
public enum PageSafeArea {
    /// The first line's distance below the page's top edge (Readium's top inset, compact size).
    public static let textTopInset: CGFloat = 28
    /// Breathing room between the lowest thing the system covers and the first line.
    public static let gap: CGFloat = 8

    public static func clearingTop(_ layout: ReaderLayout, safeTop: CGFloat, occlusions: [CGRect]) -> ReaderLayout {
        let page = layout.pageFrame
        let band = page.minY + textTopInset + 24
        let covered = occlusions
            .filter { $0.minY < band && $0.maxX > page.minX && $0.minX < page.maxX }
            .map(\.maxY)
        let needed = max(safeTop, covered.max() ?? 0) + gap
        return shifted(layout, by: needed - (page.minY + textTopInset))
    }

    /// The page cleared of what sits above its first line by `shift` points. A page of pages moves down by it,
    /// keeping its foot. A scrolling page stays where it is, so its text runs up to the screen's top as it scrolls
    /// (Ari, build 39: "on closed duo let the text go to the top"), and carries the room inside it instead, so a
    /// chapter's first line still rests below the camera.
    public static func placing(_ layout: ReaderLayout, shift: CGFloat, scrolling: Bool) -> ReaderLayout {
        guard scrolling else { return shifted(layout, by: shift) }
        guard shift > 0 else { return layout }
        var out = layout
        out.textTopClearance = shift
        return out
    }

    /// The page moved down by `shift` points, keeping its foot.
    public static func shifted(_ layout: ReaderLayout, by shift: CGFloat) -> ReaderLayout {
        guard shift > 0 else { return layout }
        let page = layout.pageFrame
        var out = layout
        out.pageFrame = CGRect(x: page.minX, y: page.minY + shift, width: page.width, height: max(0, page.height - shift))
        if let gutter = layout.gutter {
            out.gutter = CGRect(x: gutter.minX, y: gutter.minY + shift, width: gutter.width, height: max(0, gutter.height - shift))
        }
        return out
    }
}

/// A picture of the page taken when the hinge started to move, before the app changes screens.
public struct HeldPage: Equatable, Sendable {
    public var book: String
    public var takenAt: Date
    /// How many moves he had made when it was taken (`ReaderModel.hisMoves`): a later move shows another page.
    public var moves: Int
    public init(book: String, takenAt: Date, moves: Int = 0) {
        self.book = book
        self.takenAt = takenAt
        self.moves = moves
    }
}

/// Which picture of the old page the unfold swings from.
public enum UnfoldCover: Equatable, Sendable {
    /// The picture taken as the hinge moved: right whichever screen the reader is on now.
    case held
    /// A snapshot of the page as it is now, on this screen.
    case live
    /// Neither: a plain reflow, the spread simply appears.
    case none

    /// A hinge takes about a second to open; older pictures are of some other moment.
    public static let heldFreshFor: TimeInterval = 5

    public static func choose(held: HeldPage?, liveAvailable: Bool, book: String, now: Date) -> UnfoldCover {
        if let held, held.book == book {
            let age = now.timeIntervalSince(held.takenAt)
            if age >= 0, age <= heldFreshFor { return .held }
        }
        return liveAvailable ? .live : .none
    }

    /// Whether the hinge's movement needs a new picture of the page: not while a fresh one of this book is held
    /// and he hasn't moved since. The hinge reports each new angle as it opens, and each picture is a synchronous
    /// wait on the render server (two per unfold in probe run 46300124329, 468 ms in one).
    public static func needsNewPicture(held: HeldPage?, book: String, moves: Int, now: Date) -> Bool {
        guard let held, held.moves == moves else { return true }
        return choose(held: held, liveAvailable: false, book: book, now: now) != .held
    }

    /// Whether a picture taken asynchronously shows the reader's page: not if a reflow was already
    /// under way, or began while it was taken, because the page underneath was redrawing the new layout.
    public static func pictureIsThePage(reflowingAtStart: Bool, reflowsAtStart: Int, reflowsAtEnd: Int) -> Bool {
        !reflowingAtStart && reflowsAtStart == reflowsAtEnd
    }

    /// Where the held picture goes on the new page: full height, its own proportions, from the
    /// leading edge (where the left page will be), never wider than the page.
    public static func heldFrame(picture: CGSize, in page: CGRect) -> CGRect {
        guard picture.width > 0, picture.height > 0 else { return page }
        let width = min(page.width, page.height * picture.width / picture.height)
        return CGRect(x: page.minX, y: page.minY, width: width, height: page.height)
    }
}

/// A tablet page laid out like Apple Books' default, measured on Ari's iPad (834 pt tall): a wide band
/// above the words, a wider one below, the running head and folio centred in them and larger than a
/// caption. Fractions of the page height, so a 13-inch page keeps the same look. Phones keep their own.
public enum TabletPage {
    public struct Bands: Equatable, Sendable {
        /// Readium's insets: the first line's box starts `top` below the page's top edge.
        public var top: CGFloat
        public var bottom: CGFloat
        public var headSize: CGFloat
        public var folioSize: CGFloat
    }

    public static let topShare: CGFloat = 0.115
    public static let bottomShare: CGFloat = 0.15

    public static func bands(pageHeight: CGFloat) -> Bands? {
        guard pageHeight > 0 else { return nil }
        return Bands(top: (pageHeight * topShare).rounded(), bottom: (pageHeight * bottomShare).rounded(), headSize: 15, folioSize: 17)
    }
}

public extension ReaderLayout {
    /// Laid out from a container that has a size. The zoom from the shelf sometimes lays the reader out at 0 by 0
    /// first (gatefold#742): that pass places no page, so the first real size is the page's first, not a change.
    var isMeasured: Bool { pageFrame.width > 0 && pageFrame.height > 0 }

    /// Whether the change from `old` to this layout animates: only on a page he can see, from one that placed a page.
    /// Before the page shows, a change animated from the size before the Duo's camera band was known sized the page
    /// twice more on its way, two reflows before the page had a place to keep ("ready 2", Shots (duo)).
    func animates(from old: ReaderLayout, pageShown: Bool) -> Bool { pageShown && old.isMeasured && isMeasured }
}

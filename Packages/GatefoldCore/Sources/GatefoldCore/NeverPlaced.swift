import Foundation

/// Judges, look by look, whether a jump's chapter has stopped short of placing its page, so the page would stay blank.
///
/// On CI's Duo (run 46322979529) a Contents jump's chapter loaded, but Readium never heard its spread's script say the
/// spread had begun or finished loading. Its spinner stopped 2 s on (Readium's own timeout for a spread that never
/// begins loading), the page sat hidden at the file's start, and the go to the place inside it was never made. Nothing
/// more was coming. The clock starts again whenever anything about the page changes, so a slow load still making
/// progress is waited for.
public struct NeverPlaced {
    /// What the page in view is at one look.
    public struct Look: Equatable {
        /// The file the web view in view shows.
        public var file: String?
        /// Its content is hidden: Readium keeps a spread hidden until it has placed it.
        public var hidden: Bool
        /// Readium's spinner is up over it.
        public var spinner: Bool
        /// The web view is loading.
        public var loading: Bool
        /// The web view's load progress, 0 to 1.
        public var progress: Double
        /// The content's width and height, and where it is scrolled to.
        public var width: Double, height: Double, x: Double, y: Double
        /// Which web view it is.
        public var webView: Int
        /// The place Readium reports.
        public var place: String?
        /// The reader is reflowing the page, which keeps it hidden until it is laid out again.
        public var reflowing = false
        /// How often its stalled load has been loaded again (`StalledLoads`).
        public var reloads = 0

        public init(file: String?, hidden: Bool, spinner: Bool, loading: Bool, progress: Double,
                    width: Double, height: Double, x: Double, y: Double, webView: Int, place: String?,
                    reflowing: Bool = false, reloads: Int = 0) {
            self.file = file; self.hidden = hidden; self.spinner = spinner; self.loading = loading
            self.progress = progress; self.width = width; self.height = height; self.x = x; self.y = y
            self.webView = webView; self.place = place; self.reflowing = reflowing; self.reloads = reloads
        }
    }

    public enum Verdict: Equatable {
        /// The jump's chapter is shown.
        case placed
        /// Not shown yet, and it may still come.
        case waiting
        /// Hidden, and nothing about it has changed for `limit`: it will not come on its own.
        case neverPlaced
    }

    /// Unchanged this long, hidden with no spinner and nothing loading: the page is blank and Readium has given up on it.
    public static let blankLimit: Duration = .seconds(3)
    /// Unchanged this long, hidden under a spinner: the spread is stuck, though it says it is loading. A cold first
    /// load sits unchanged for 40 s and more on CI's simulator (ourostack/swift-toolkit run 46360160297), and the
    /// spinner tells the reader it is coming, so this waits well past that.
    public static let spinnerLimit: Duration = .seconds(60)

    /// The file the jump goes to.
    public let file: String
    /// The look last seen, and when it was first seen as it is.
    private var still: (look: Look, since: ContinuousClock.Instant)?
    /// Until then, changes are a reload's (`StalledLoads`) settling, not the page coming: the clock runs on.
    private var reloadSettles: ContinuousClock.Instant?
    /// How long a reload's own changes (its loading starting again, its progress moving) are not progress.
    public static let reloadSettle: Duration = .seconds(3)

    public init(file: String) {
        self.file = file
    }

    /// The verdict at `now` on the page as `look` shows it.
    public mutating func note(_ look: Look, at now: ContinuousClock.Instant) -> Verdict {
        if !look.hidden { return look.file == file ? .placed : .waiting }
        // Hidden on purpose until the reflow lays it out: no clock runs, and its end is a change that starts one.
        if look.reflowing {
            still = (look, now)
            return .waiting
        }
        guard let still else {
            self.still = (look, now)
            return .waiting
        }
        if still.look != look {
            if look.reloads != still.look.reloads { reloadSettles = now + Self.reloadSettle }
            guard let settles = reloadSettles, now < settles else {
                self.still = (look, now)
                return .waiting
            }
            // A stalled spread loaded again is no progress: the clock runs from when the page first stood still.
            self.still = (look, still.since)
        }
        let limit = look.spinner ? Self.spinnerLimit : Self.blankLimit
        return now - still.since >= limit ? .neverPlaced : .waiting
    }
}

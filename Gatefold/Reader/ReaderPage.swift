import GatefoldCore
import ReadiumShared

/// What the reader model asks of the page on screen. `ReaderHostController` is the real one;
/// unit tests drive the model's landing, settling and sync bookkeeping through a scripted one.
@MainActor
protocol ReaderPage: AnyObject {
    /// Where the navigator is (the page boundary Readium reports).
    var currentLocation: Locator? { get }
    /// A page turn is animating: he chose it, though it hasn't landed yet.
    var isTurning: Bool { get }
    @discardableResult func go(to locator: Locator) async -> Bool
    /// The jump on its way, sent again to a corrected place (a Contents jump's chapter, at the place it was measured
    /// at): the same jump, not a newer one of his.
    @discardableResult func go(correcting locator: Locator) async -> Bool
    /// The chapter on its way is still loading (Readium's spinner up, or a web view still loading): a jump
    /// there is waited for, not given up on.
    var isLoadingChapter: Bool { get }
    func go(to link: ReadiumShared.Link) async
    /// A jump of his (`ReaderHostController.go(his:)`): sent, and if Readium refuses it while its navigator is busy, held
    /// and sent again once it is idle, within `limit`. How it ended.
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome
    /// A move of his, or the book closing: a jump of his still held is dropped, never sent after it.
    func dropHeldJump(_ why: RefusedJumps.Drop)
    /// Calls `then` once the page shows words with no veil, no loading sign and no jump on its way: at once if it does
    /// now. A jump that gave up says so only then (`ReaderModel.jumpDidNotGo`).
    func whenSettled(_ then: @escaping @MainActor () -> Void)
    /// The screen the web view shows, read off its own scroll view at once, with no script (gatefold#866, #867): the
    /// file's path and where the screen sits in it. Nil while nothing can be read so (no web view in view, a load or a
    /// reflow under way, a right-to-left book).
    func screenNow() -> ScreenNow?
    /// `screenNow` once the web view's scroll view has its document's length, waited for within a limit: a handed-on or
    /// reused web view's scroll view can keep the size of the page it held before (gatefold#1097). Nil as `screenNow` is.
    func screenWhenSized(within limit: Duration?) async -> ScreenNow?
    /// The scroll view as it is now, whether or not it has been found to have its document's length: only to tell that
    /// a screen read on this document before has changed since (`ReaderModel.laidOutSinceWordsRead`), never as his place.
    func screenAsItIs() -> ScreenNow?
    /// Puts the web view's scroll view on the spread `place` is on, and waits on the scroll view's own offset (KVO), not
    /// the page's script or Readium, until it shows it (gatefold#793: after a catch-up landing the script, Readium and the
    /// place all named the settle's spread while the scroll view stayed a spread back). True once it does, at once when it
    /// already did; false at its deadline.
    func bringScreen(to place: Locator) async -> Bool
    /// An open's cover has lifted with no restore under it, the open having put the page on its place itself: Readium's
    /// place is checked against the page as shown, and the page stands in and is asked to report again when Readium names
    /// another (#860's stand-in, as at a restore's lift).
    func checkReadiumAtOpenLift() async
    /// What's on screen now: the resource, its progression range and the visible text.
    func visibleRange() async -> VisibleRange?
    /// Waits until Readium has shown the spread in view (`SpreadLoadEvent.shown`), which it does only after its own
    /// move to the place the spread opens at, at most `limit`; whether it did.
    func untilSpreadShown(within limit: Duration) async -> Bool
    /// The page on screen, start and end from one live read, in the document it names (a jump's landing).
    func pageRange() async -> VisibleRange?
    /// Where `quote` is in the resource on screen, as a progression; nil when it isn't there.
    func progression(of quote: String) async -> Double?
    /// Where the element `id` starts in the resource on screen, as a progression, once the resource is
    /// laid out; nil when it isn't there or the layout isn't done.
    func progression(ofFragment id: String) async -> Double?
    /// The first words on the page the reader is on.
    func currentAnchor() async -> (ReadingAnchor, Locator)?
    /// The same words, read only: nothing on screen (the running head) takes them up.
    func wordsOnPage() async -> Locator?
    /// The page is up: the reader makes sure a key reaches it (`ReaderHostController.keepKeys`).
    func keepKeys()
    /// The first words on the page beneath a turn that has just moved, at that page's own start (`ReaderHostController`).
    func wordsBeneath(chapters: [String]) async -> Locator?
    /// Starts loading `locator`'s page out of sight, so a jump there later is quick.
    func prepareStandby(at locator: Locator)
    func dropStandby()
    /// Shows the page `prepareStandby` loaded for `locator`; false when there is none.
    func promoteStandby(for locator: Locator) async -> Bool
    /// As `promoteStandby(for:)`, dropping the page unswapped once loaded if `stillWanted` says a newer move took over.
    func promoteStandby(for locator: Locator, stillWanted: @escaping () -> Bool) async -> Bool
    /// The chapter on screen and where the screen is in its columns, for page numbers.
    func screenGeometry() async -> (href: String, geometry: ScreenPageGeometry)?
    /// True once the page in view has what its layout is laid out from: its load, its stylesheets and its fonts
    /// (`ReaderJS.layoutSettled`); false at `limit`, or when it can't be asked.
    func layoutSettled(within limit: Duration) async -> Bool
    /// Lays `hrefs` out out of sight, one by one, at the page's layout, and hands back each one's columns;
    /// `finished` once the count has ended by itself (not when stopped).
    func countPages(_ hrefs: [String], record: @escaping @MainActor (String, Int) -> Void, finished: @escaping @MainActor () -> Void)
    func stopCounting()
    /// Puts `anchor`'s words back on his page if a late layout moved them: a spread's left page, or the one page
    /// on screen; `stillWanted` turns false once the reader has moved or the page is gone. `placing`: the layout a
    /// restore placed his words in has only now landed, so the look may do the restore's placing (a column break at
    /// his words) the way a reopen at this size would. Returns the page on screen after a move, nil when nothing moved.
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange?
    /// After moves judged from the page's script: `anchor`'s words on the spread the web view's scroll view shows. Put
    /// back in the page as it is laid out now when the script finds them gone, then the scroll view brought to them
    /// (`bringScreen`), at once when it already shows them. The page as read then: it holds his words, or the put-back
    /// failed and the caller decides how long to try again. Nil from a page with no screen of its own to bring.
    func wordsOnScreen(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange?
    /// A jump's landing put on the spread a restore of its place would show (`SpreadSettler`, `.restore`). True when
    /// its moves put the words at the top of the left page (a column break at them), so the page's first words begin
    /// with them from then on (gatefold#562).
    @discardableResult
    func settleLanding(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> Bool
    /// A standby swap retired the page an open reflow was laying out: that reflow's cover, retries and
    /// generation end with it (the model ends its own side, `keeper` and the reflow's notes).
    func endReflowForSwap()
    /// UI tests: the web view's own count of the text columns on screen (`ReaderJS.columns`).
    func columnMeasure() async -> String?
    /// The span of `named`'s chapter on screen, read natively (the web view's scroll position), so it
    /// answers while the page's scripts wait on a stalled restore; nil when it can't be read (gatefold#346).
    func spanOnScreenNow(of named: Locator) -> ClosedRange<Double>?
    /// The landing guard's move (gatefold#780): a picture of the page as it is goes over it, so putting him back is one
    /// change. False when none could be held (the move is then seen).
    func holdLandingPicture() -> Bool
    /// The landing guard's picture goes: faded onto the page once it has painted if `landed`, at once otherwise.
    func releaseLandingPicture(landed: Bool, current: @escaping @MainActor () -> Bool) async
}

extension ReaderPage {
    @discardableResult func go(correcting locator: Locator) async -> Bool { await go(to: locator) }
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await go(to: locator) ? .taken : .refused
    }
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await go(to: link)
        return .taken
    }
    func dropHeldJump(_ why: RefusedJumps.Drop) {}
    func whenSettled(_ then: @escaping @MainActor () -> Void) { then() }
    func keepKeys() {}
    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? { nil }
    func wordsOnScreen(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? { nil }
    func settleLanding(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> Bool { false }
    var isLoadingChapter: Bool { false }
    var isTurning: Bool { false }
    func wordsOnPage() async -> Locator? { await currentAnchor()?.1 }
    func wordsBeneath(chapters: [String]) async -> Locator? { await currentAnchor()?.1 }
    func prepareStandby(at locator: Locator) {}
    func dropStandby() {}
    func promoteStandby(for locator: Locator) async -> Bool { false }
    func promoteStandby(for locator: Locator, stillWanted: @escaping () -> Bool) async -> Bool {
        guard stillWanted() else { return false }
        return await promoteStandby(for: locator)
    }
    func screenGeometry() async -> (href: String, geometry: ScreenPageGeometry)? { nil }
    func layoutSettled(within limit: Duration) async -> Bool { true }
    func screenNow() -> ScreenNow? { nil }
    func screenWhenSized(within limit: Duration?) async -> ScreenNow? { screenNow() }
    func screenAsItIs() -> ScreenNow? { screenNow() }
    func bringScreen(to place: Locator) async -> Bool { true }
    func checkReadiumAtOpenLift() async {}
    func pageRange() async -> VisibleRange? { await visibleRange() }
    func progression(ofFragment id: String) async -> Double? { nil }
    func untilSpreadShown(within limit: Duration) async -> Bool { true }
    func countPages(_ hrefs: [String], record: @escaping @MainActor (String, Int) -> Void, finished: @escaping @MainActor () -> Void) {}
    func stopCounting() {}
    func endReflowForSwap() {}
    func columnMeasure() async -> String? { nil }
    func spanOnScreenNow(of named: Locator) -> ClosedRange<Double>? { nil }
    func holdLandingPicture() -> Bool { false }
    func releaseLandingPicture(landed: Bool, current: @escaping @MainActor () -> Bool) async {}
}

/// The screen as the web view's scroll view has it (`ReaderPage.screenNow`): its file's path as the web view loaded it,
/// and the screen's left edge, the chapter's width and the screen's width, in points.
struct ScreenNow: Equatable {
    var path: String
    var scrollLeft: Double
    var scrollWidth: Double
    var viewportWidth: Double
}

import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import SwiftUI
import UIKit
import WebKit
import os

let readerLog = Logger(subsystem: "bot.ouro.gatefold", category: "reader")
/// Points of Interest for a page turn's stages (picturing the page, moving the navigator beneath it, picturing the
/// page beneath, the leaf landing), so an Instruments trace lays main's work against them.
let turnSignposts = OSSignposter(subsystem: "bot.ouro.gatefold", category: .pointsOfInterest)

/// Hosts Readium's EPUB navigator. Owns page turns (curl, slide, fade, scroll), tap zones and the
/// reading anchor's restore after every reflow. Everything else in the reader is SwiftUI.
@MainActor
final class ReaderHostController: UIViewController, EPUBNavigatorDelegate, UIGestureRecognizerDelegate, ReaderPage {
    private(set) var navigator: EPUBNavigatorViewController
    private let publication: Publication
    private var preferences: EPUBPreferences
    /// The Cloud place's page, loading behind this one while the catch-up slip is up, so the tap
    /// finds it ready instead of waiting seconds for a new web view (`prepareStandby`).
    private var standby: (navigator: EPUBNavigatorViewController, locator: Locator, ready: Task<Void, Never>)?
    private var noticer: TouchNoticer?
    /// When a tap last brought the controls up, so a tap's log line says how soon after it came (gatefold#614).
    private var controlsUpAt: Date?
    var currentLocation: Locator? { navigator.currentLocation }
    private(set) weak var weakModel: ReaderModel?
    /// The reader outlives this controller in every path but a mid-turn close; callers in tasks guard `weakModel`.
    private var model: ReaderModel { weakModel! }
    private let curl = CurlModel()
    private lazy var curlHost = UIHostingController(rootView: CurlOverlay(model: curl))
    /// The curl on a Metal layer, over the SwiftUI overlay (`MetalCurl`, gatefold#1048): made at the first turn it draws.
    private lazy var metalCurlView: MetalCurlView = {
        let v = MetalCurlView(model: curl)
        v.frame = view.bounds
        v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(v, aboveSubview: curlHost.view)
        return v
    }()
    /// What drew this turn's curl, for the RB probe and the counts (`reader.metalCurlTurns`).
    private var turnDrawnByMetal = false
    private var metalCurlTurns = (metal: 0, swiftUI: 0)
    private var observers: [Any] = []
    /// Taps on the page, told by the glass when a finger comes down alone (gatefold#321).
    private lazy var pageTaps = PageTapObserver { [weak self] event in self?.handleTap(at: event.location) ?? false }
    /// A turn zone's tap, caught before WebKit's own tap made the page first responder (`TurnZoneTaps`).
    private lazy var turnZoneTaps: TurnZoneTaps = {
        let taps = TurnZoneTaps { [weak self] point in self?.turnZoneVerdict(at: point) ?? .page(.noMap) }
        if LaunchOptions.isUITest { taps.onCount = { [weak self] in self?.publishTurnZoneProbe() } }
        return taps
    }()
    /// Where the page's links and highlights are, read as each page comes up (`refreshHitMap`).
    private var hitMap: TurnZoneCatch.HitMap?
    private var hitMapRead: Task<Void, Never>?
    /// Its calls to its page that wait on the page: ended when it closes, so none holds a closed reader.
    let pageCalls = PageCalls()
    /// For UI tests: the hit map's links to places in the book (a test taps one, never a link that leaves the app).
    private var inBookLinks: [CGRect] = []
    /// Counts each new set of highlights or underlines, which moves what a tap must reach without moving the page.
    private var decorationSerial = 0
    /// Counts the page's own word that its content moved (`PageMoveWatch`): a map read before the last move isn't trusted.
    private var moveSerial = 0
    private lazy var pageMoveWatch = PageMoveWatch { [weak self] web in self?.pageMoved(web) }
    /// For UI tests: the book's own links he has followed.
    private var linksFollowed = 0

    private var lastSize: CGSize = .zero
    private var reflowTask: Task<Void, Never>?
    private var reflowGeneration = 0
    /// When the reflow on screen began, for its timing line (numbers only): where the hold over the page goes.
    private var reflowBeganAt = ContinuousClock.now
    private func reflowStage(_ stage: StaticString, generation: Int) {
        guard generation == reflowGeneration else { return }
        let ms = (ContinuousClock.now - reflowBeganAt).components
        let total = ms.seconds * 1000 + ms.attoseconds / 1_000_000_000_000_000
        readerLog.notice("reflow timing \(generation, privacy: .public): \(stage, privacy: .public) at \(total, privacy: .public) ms")
    }
    /// Where the page is in its chapter, from its own columns, against where Readium last named it, and what a read
    /// of it gave: numbers only. A reopen on a place with no words showed its file's first spread while Readium still
    /// named his place (main's App run 46413958149), and the log could not say which of the two the restore saw.
    /// Returns the screen it measured, nil when the page didn't answer.
    @discardableResult
    func notePageAgainstReport(_ when: StaticString, read: VisibleRange? = nil) async -> ShownScreen? {
        let named = navigator.currentLocation
        let screen: ShownScreen? = await Self.onSpread {
            guard let json = try await self.navigator.answer(ReaderJS.geometry) as? String,
                  let data = json.data(using: .utf8),
                  let found = try? JSONDecoder().decode(ShownScreen.self, from: data), found.w > 0 else { return nil }
            return found
        }
        let live = screen.map { String(format: "%.5f..%.5f of %.0f pt", abs($0.l) / $0.w, min(1, (abs($0.l) + $0.v) / $0.w), $0.w) }
        let readPart = read.map { String(format: "; read %.5f..%.5f", $0.start, $0.end) } ?? ""
        readerLog.notice("place check (\(when, privacy: .public)): the page is at \(live ?? "unknown", privacy: .public); Readium names \(named.map { Self.fileName($0.href.string) } ?? "none", privacy: .public) @\(named?.locations.progression ?? -1, privacy: .public)\(readPart, privacy: .public)")
        return screen
    }
    /// Readium names the page from its script's report of each scroll (`progressionChanged`). A move whose report never
    /// came leaves it naming another page than the one shown: main's iPad reopened on chapter XL, 0.78 into its file,
    /// while Readium named the file's start (App run 46643836298), and no report came until his next move, so the running
    /// head, the page number, the ribbon and the Cloud's "here" all followed the start. Once the restore's cover has
    /// lifted (never later: the page under it is right), the screen as measured stands in for Readium's report, and the
    /// page is asked to report its scroll again, so Readium names it too. The wait is never the cover's.
    private func askAgainIfReadiumNamesAnotherPage(_ shown: ShownScreen, generation: Int) {
        guard let model = weakModel, let named = navigator.currentLocation, shown.w > 0, shown.v > 0,
              generation == reflowGeneration else { return }
        let sameFile = ScreenPageGeometry.document(shown.doc, isChapter: named.href.string)
        if LaunchOptions.isUITest, namedAtLiftProbe.isEmpty {
            namedAtLiftProbe = sameFile ? String(format: "%.6f", named.locations.progression ?? -1) : "another file"
        }
        // The same rule as every place taken from the screen (`ReaderModel.placeAsShown`), measured by the caller: the
        // scroll view at an open's lift, the page's script at a restore's.
        guard let at = ScreenPageGeometry.placeAsShown(named: named.locations.progression, inShownFile: sameFile,
                                                      scrollWidth: shown.w, scrollLeft: shown.l, viewportWidth: shown.v) else { return }
        readerLog.notice("place: Readium names \(Self.fileName(named.href.string), privacy: .public) @\(named.locations.progression ?? -1, privacy: .public)\(sameFile ? "" : " (another file)", privacy: .public), off the page at \(at, privacy: .public); the page as shown stands in, and Readium is asked again")
        askedAgainAt = ContinuousClock.now
        if LaunchOptions.isUITest { askedAgainProbe = "asked after the lift" }
        Task { [weak self] in
            // In another file, the page's own place isn't known here: Readium's report is waited for alone.
            if sameFile { await model.reportPageAsShown(named, at: at) }
            guard let self else { return }
            // UI tests (`-GatefoldLoseMoveReport`): the page's reports were held from Readium until now.
            if LaunchOptions.loseMoveReport != nil, !LaunchOptions.moveReportLostForGood {
                _ = try? await self.navigator.answer(ReaderJS.moveReportHeard)
            }
            _ = try? await self.navigator.answer(ReaderJS.reportScroll)
            try? await Task.sleep(for: .seconds(3))
            if let asked = self.askedAgainAt, ReaderModel.ms(since: asked) >= 3000 {
                self.askedAgainAt = nil
                readerLog.notice("place: no report from Readium within 3 s of being asked again")
            }
        }
    }
    /// An open's cover has lifted with no restore under it (`ReaderModel.showPage`): the page shown is measured off the
    /// web view's own scroll view (`screenNow`), what he sees, not the page's script, and the same stand-in follows. Read
    /// at once with no script or wait; the script's measure only when the scroll view can't be read (a load under way).
    /// Not while the page has already been asked again.
    func checkReadiumAtOpenLift() async {
        await letTheStaleReportReachReadium("open's cover")
        guard askedAgainAt == nil else { return }
        let generation = reflowGeneration
        openLiftScreenForTest = nil
        // Once the scroll view has the document's length: a handed-on web view's can still have the cover's.
        if let now = await screenWhenSized() {
            guard askedAgainAt == nil, generation == reflowGeneration else { return }
            openLiftScreenForTest = now
            let named = navigator.currentLocation
            readerLog.notice("place check (open's cover lifts): the scroll view is at \(String(format: "%.5f..%.5f of %.0f pt", now.scrollLeft / now.scrollWidth, min(1, (now.scrollLeft + now.viewportWidth) / now.scrollWidth), now.scrollWidth), privacy: .public); Readium names \(named.map { Self.fileName($0.href.string) } ?? "none", privacy: .public) @\(named?.locations.progression ?? -1, privacy: .public)")
            askAgainIfReadiumNamesAnotherPage(ShownScreen(w: now.scrollWidth, l: now.scrollLeft, v: now.viewportWidth, doc: now.path),
                                              generation: generation)
            return
        }
        guard let shown = await notePageAgainstReport("open's cover lifts (scroll view unread; the page's script)"),
              askedAgainAt == nil else { return }
        askAgainIfReadiumNamesAnotherPage(shown, generation: generation)
    }
    /// Tests: the screen the latest `checkReadiumAtOpenLift` read off the scroll view and checked Readium's place against;
    /// nil when it read none (the scroll view never took its document's length, and the page's script was asked).
    private(set) var openLiftScreenForTest: ScreenNow?
    /// UI tests (`-GatefoldLoseTurnReport`): the page's reports have been stopped.
    private var reportsLostForTest = false
    /// When the page was last asked to report again (`askAgainIfReadiumNamesAnotherPage`), until Readium's report.
    private var askedAgainAt: ContinuousClock.Instant?
    /// UI tests (`reader.askedAgain`): whether the page was asked to report again, and that it was after the cover lifted.
    private var askedAgainProbe = ""
    /// UI tests (`reader.namedAtLift`): the place Readium named as the first restore's cover lifted in this launch, its
    /// progression in the file shown, or "another file"; empty before.
    private var namedAtLiftProbe = ""

    /// Tests only (`-GatefoldSlowRestorePage`): when the slow reflow's page starts answering.
    private var slowRestoreDeadline: ContinuousClock.Instant?
    /// The old page, held over the web view while it repaginates, so a reflow never shows bare paper.
    private var reflowCover: UIView? {
        didSet {
            if reflowCover == nil { resumeIfUncovered() }
            signMayChange()
        }
    }
    /// Set while a reflow from one page to a spread is the unfold.
    private var unfolding = false
    /// The first words of the pages a tap's turn from here reaches, forward and back, read once the page has sat still
    /// a moment in this layout (`readNeighboursSoon`), keyed by the page and layout they were read on. A tap's turn
    /// takes them at once, so a turn of the iPad straight after the tap still finds the page he turned to when that
    /// page answers slowly: #706's run 46244752711, on a cold simulator, read it 2.3 s after the tap, the rotation's
    /// reflow already begun, and the turn was lost (gatefold#534's symptom).
    private var neighbours: (key: String, forward: Locator?, back: Locator?)?
    private var neighbourRead: Task<Void, Never>?

    /// True from the moment a turn begins until it lands or springs back.
    private(set) var isTurning = false {
        didSet {
            guard oldValue != isTurning else { return }
            // A turn's scripts go first; once it has landed, the pages either side of the new one are read.
            if isTurning { neighbourRead?.cancel() } else { readNeighboursSoon() }
            // A turn that didn't take the ready leaf (a slide, a swing) leaves it on a page that is going.
            if isTurning { readyLeaf.drop(.turn) }
            // A recovered press's menu stands over the page it was on: a turn takes it.
            if isTurning { recoveredPress.giveWay() }
            if !isTurning { keepKeys() }
            restChanged()
            // Landed: the chapter nearer his place is the one kept ready, at rest while the open is staged.
            if !isTurning { keepChapterReadyAfterOpen() }
            // Mid-turn the page beneath is on its way: its links are read again once it has landed.
            if isTurning { hitMap = nil; hitMapRead?.cancel() } else { refreshHitMap() }
            // A tap's or swipe's turn is an animation interval MetricKit measures the hitches of (`TurnSignposts`).
            if isTurning, turnInput != nil { turnSignpost = TurnSignposts.begin() }
            if !isTurning, let id = turnSignpost { TurnSignposts.end(id); turnSignpost = nil }
            // Each turn's longest frame, for the log and the counts-only telemetry (`TurnFrames`).
            if isTurning { frames.start() } else {
                let summary = frames.stop(counting: counter != nil)
                if LaunchOptions.rbTurnProbe {
                    RBTurnProbe.end(drawnBy: turnDrawnByMetal ? "metal" : "swiftui")
                    let t = RBTurnProbe.totals
                    markForTest("reader.rbTurns", "\(t.turns) \(t.during) \(t.ms)")
                }
                if LaunchOptions.isUITest {
                    markTurnCost(longestMs: summary)
                    MetalCurl.turnLanded()
                    if let drawn = turnDrawn {
                        turnsDrawnForTest[drawn, default: 0] += 1
                        let d = turnsDrawnForTest
                        markForTest("reader.turnsDrawn", "\(d[.metal] ?? 0) \(d[.swiftui] ?? 0) \(d[.fade] ?? 0)")
                    }
                }
                noteTurnFrames(summary)
            }
            // UI tests: the quiet method's turns, each taken by the reader itself once the last has landed.
            if !isTurning, quietTurnsLeft > 0 {
                quietTurnsLeft -= 1
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1500))
                    _ = self?.turn(forward: true)
                }
            }
            if LaunchOptions.isUITest {
                // A test waits on the turn itself, not a count of reads: one into another chapter waits for that
                // chapter's page beneath, which on CI's busy iPad took up to 58 s (gatefold#492).
                weakModel?.turningProbe = isTurning
                if isTurning { turnBeneathPictured = false }
                if !isTurning, let since = loadMessageUnderTurnSince {
                    loadMessageUnderTurnSince = nil
                    let ms = ReaderModel.ms(since: since)
                    // Attached, not judged: the curl's own finish after the veil let go, so a slow one still shows.
                    let finish = frames.finish.map { "\($0.frames):\($0.late):\($0.worstMs)" } ?? "?"
                    markForTest("reader.loadMessageCovered", "\(ms)")
                    markForTest("reader.loadMessageCurlFinish", finish)
                    readerLog.notice("UI test: the didn't-load message was under the turn \(ms, privacy: .public) ms; the curl's finish [frames:late:worst ms] \(finish, privacy: .public)")
                }
            }
            // The count starts no chapter during a turn: it pauses (what's counted is kept) and takes up again once
            // turns go quiet, with the same counters (`pauseCounting`).
            if isTurning, counter != nil {
                pauseCounting()
                countPausedForTurns = true
            } else if !isTurning, countPausedForTurns {
                Task { @MainActor [weak self] in
                    await self?.untilTurnsQuiet()
                    guard let self, !self.closed, !self.turnsBusy, self.countPausedForTurns else { return }
                    self.countPausedForTurns = false
                    let generation = self.pauseGeneration
                    await self.weakModel?.refreshScreenNumbers(recount: true)
                    // No count took them up (none left to count, or another book's turn to count): they go. Unless a
                    // later turn paused the count while this one waited: those are that turn's, for its own resume
                    // (unit run 47609296618: this dropped them, and 6 of 10 resumes made 3 new counters).
                    if self.counter == nil, self.pauseGeneration == generation {
                        self.dropPausedCounters("no count took them up after the turns")
                    }
                }
            }
        }
        willSet { if isTurning, !newValue { lastTurnEnded = deadlines.now } }
    }
    /// On `deadlines`, as everything rest waits on is (`restChanged`).
    private var lastTurnEnded: ContinuousClock.Instant?
    /// The direction of his last turn: the side kept ready when his place in the chapter is unknown (`prepareNextChapter`).
    private var lastTurnForward = true
    /// Which chapter the navigator keeps loaded beside the page: nil none, true the one after, false the one before.
    private var chapterReadyForward: Bool?
    /// The first chapter kept beside the page after the open, whose request's wait is counted apart (`ServerWaits
    /// .openNeighbour(ms:)`, gatefold#94): no web view of the reader's own has a running page process for it to reuse.
    private enum OpenNeighbour {
        /// Asked for while these loads were laid out; its own is the first one after them off the screen.
        case asked(before: Set<Int>)
        case seen(Int)
        /// Its request's wait is counted; it isn't loaded yet.
        case counted(Int)
        /// Loaded: ready to turn into.
        case ready

        /// Its load, once it is known and until it has loaded.
        var load: Int? {
            switch self {
            case let .seen(id), let .counted(id): id
            case .asked, .ready: nil
            }
        }
    }
    /// Nil until the first chapter kept beside the page is asked for.
    private var openNeighbour: OpenNeighbour?

    /// Keeps the chapter beside the nearer end of the one he's in loaded beside the page, so a turn across that end finds
    /// it ready. With none, the leaf lay flat over his old page for 1.4 s while the next chapter loaded into the page's
    /// web view, against 0.3 s for a turn within a chapter (iPad probe 47744438975). The nearer end, not the side he last
    /// turned to: just across a chapter's start, a turn back is the likelier crossing, and kept ready by the direction
    /// alone, 5 of 6 crossings back and forth over one end loaded then (iPad probe 47769882113). Halfway through, the
    /// one ahead loads, a chapter's worth of reading before he reaches it.
    /// One chapter, asked for once the page shows and no count or turn is under way, so it never holds the open or a
    /// turn, and never behind the shelf (it loads at his tap, `becameTheOpenBook`); a jump drops it, and the navigator reports the page in view before it loads the new place's own
    /// (ourostack/swift-toolkit's preload).
    /// True when it asked the navigator for the chapter (a web view beside the page, so a page process launched).
    /// `besideCount`: the open's kept chapter, which goes ahead of a count whose counters wait for its launch
    /// (`keptChapterOwed`).
    @discardableResult func prepareNextChapter(besideCount: Bool = false) -> Bool {
        let forward = navigator.currentLocation?.locations.progression.map { $0 >= 0.5 } ?? lastTurnForward
        guard !LaunchOptions.noChapterKeptReady, let model = weakModel, model.pageReady, !model.isClosed, !model.isWarming, !isTurning, counter == nil || besideCount, !countPausedForTurns,
              chapterReadyForward != forward else { return false }
        chapterReadyForward = forward
        chapterAsksForTest.append(.now)
        keptChapterLoadForTest = .asked
        markForTest("reader.keptChapter", "loading")
        if LaunchOptions.isUITest, LaunchOptions.loseKeptChapterLoad, !chapterLoadLost,
           let here = navigator.currentLocation.map({ Self.fileName($0.href.string) }),
           let index = publication.readingOrder.firstIndex(where: { Self.fileName($0.href) == here }),
           publication.readingOrder.indices.contains(index + (forward ? 1 : -1)) {
            loseLoadMessages(of: Self.fileName(publication.readingOrder[index + (forward ? 1 : -1)].href))
        }
        if openNeighbour == nil { openNeighbour = .asked(before: Set(navigator.spreadLoads.map(\.id))) }
        navigator.preload(previousPositions: forward ? 0 : 1, nextPositions: forward ? 1 : 0)
        readerLog.notice("chapter ready: the one \(forward ? "after" : "before", privacy: .public) loads beside the page; the app's footprint \(MemoryFootprint.text(MemoryFootprint.appBytes()), privacy: .public)")
        return true
    }
    /// The launch the chapter kept ready holds after his tap, and its spread once it has begun, until its page process asks for its page.
    private var chapterLaunch: (token: Int, spread: Int?)?

    /// The chapter kept ready after his tap began loading, or loaded: its launch ends with its page.
    private func noteChapterLaunch(_ load: EPUBNavigatorViewController.SpreadLoad, _ event: EPUBNavigatorViewController.SpreadLoadEvent) {
        guard let launch = chapterLaunch else { return }
        if launch.spread == nil, event == .began, load.webView !== navigator.viewIfLoaded.flatMap(Self.webViewOnScreen(in:)) {
            chapterLaunch?.spread = load.id
        } else if launch.spread == load.id, Self.launchIsOver(event) {
            chapterLaunch = nil
            launchSettled(launch.token, on: event)
            unstageOpenIfNoCount()
        }
    }

    /// An open from the shelf began (his tap on a warm book is `becameTheOpenBook`): from here its web views behind the
    /// page launch one at a time at rest, the chapter kept beside the page first (`keepChapterReadyAfterOpen`).
    func stageOpen() {
        guard stagedSince == nil, weakModel?.isWarming != true, !closed else { return }
        openedAt = deadlines.now
        launchUnderWay = nil
        clearTapOnSettle = false
        keptChapterOwed = true
        keptOwedHeldSince = nil
    }

    /// The open's cover is off: the chapter beside his page loads, taking the first launch while the open is staged.
    func keepChapterReadyAfterOpen() {
        // Once one was asked for at this open, or its bound passed, the next (a turn's landing) goes as it always did.
        guard openedAt != nil, keptChapterOwed, chapterLaunch == nil else { prepareNextChapter(); return }
        // Ahead of the count's counters: the chapter he may turn into next comes before the numbers. It is owed until
        // it holds the launch or waits first in line, so no counter's launch slips in between.
        keptChapterOwed = false
        keptOwedHeldSince = nil
        guard launchMustWait else { keepChapter(launchingNow("kept chapter")); return }
        keptChapterOwed = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.keptChapterOwed = false
            let launch = await self.untilRest("kept chapter", first: true)
            guard !self.closed else { self.launchSettled(launch); return }
            self.keepChapter(launch)
        }
    }

    private func keepChapter(_ launch: Int?) {
        // At the book's first or last chapter there may be none on that side: nothing loads, and a launch held for it
        // would stall the queue to its bound (the unit tests' book opens at its start).
        if prepareNextChapter(besideCount: true), let launch, chapterReadyForward.map(hasChapterBeside(forward:)) == true {
            chapterLaunch = (launch, nil)
        } else {
            launchSettled(launch)
            unstageOpenIfNoCount()
        }
    }

    /// The reading order has a chapter beside his page's on that side.
    private func hasChapterBeside(forward: Bool) -> Bool {
        guard let here = navigator.currentLocation.map({ Self.fileName($0.href.string) }),
              let index = publication.readingOrder.firstIndex(where: { Self.fileName($0.href) == here }) else { return false }
        return publication.readingOrder.indices.contains(index + (forward ? 1 : -1))
    }

    /// The open's kept chapter has launched, and no count is asked for or under way: nothing else launches at the open.
    /// A count's own launches unstage it once its counters are made.
    private func unstageOpenIfNoCount() {
        guard openedAt != nil, tappedWarmAt == nil, launchUnderWay == nil, counter == nil, !Self.countingTurns.holds(self) else { return }
        unstage()
    }
    /// Each pause of the count for a turn (`pauseCounting`): a resume that awaited past a later pause leaves that
    /// pause's counters to its own resume.
    private var pauseGeneration = 0
    /// UI tests: the turns the reader still takes by itself (`LaunchOptions.quietTurns`).
    private var quietTurnsLeft = LaunchOptions.quietTurns
    /// The turn under way's MetricKit interval (`TurnSignposts`), nil for a turn that is no page turn of his.
    private var turnSignpost: OSSignpostID?
    /// Turns that pictured the page beneath (the turn-wait probe's count).
    private var turnsPictured = 0
    /// A count stopped for a turn, to take up again once turns go quiet.
    private var countPausedForTurns = false
    /// Each turn's frames: under test, whether a count behind the page costs the turn any; on devices, the turn's
    /// longest frame for `turnFrames`.
    private let frames = FrameWatch()
    /// What began the turn under way, for `turnFrames`: a tap's (or key's) turn or a swipe's. Nil for a turn that is
    /// no page turn of his (a riffle to a jump, a scroll pulled past a chapter's end): it isn't counted.
    private var turnInput: TurnFrames.Kind?
    /// The turn under way's leaf as it began, for `turnFrames`: ready, being made, or neither.
    private var turnLeaf: TurnFrames.Leaf = .absent
    /// The turns' longest frames since the book opened, sent every `TurnFrames.batch` turns, when the book closes and
    /// when he leaves the app.
    private var turnFrames = TurnFrames()
    /// Long presses on the page and how many selected nothing, counted for telemetry (`LongPresses`).
    private var longPresses = LongPresses()
    /// A drag begun while Readium was busy or his jump was held: it lifts no leaf, and turns as a tap does when he lets go.
    private var panWaits = false
    /// A drag begun under a jump's veil with nothing held: it lifts no leaf, and turns once the veil lifts.
    private var panWaitsForVeil = false
    /// A swipe's turn kept until the jump's veil lifts, `forward` or back (`turnOnceVeilLifts`).
    private var turnAfterVeil: Bool?
    /// UI tests: the frames of a deferred swipe, from the finger down until its turn has finished.
    private var deferredSwipe: DeferredSwipeFrames?
    private var deferredSwipeWatch: TurnFrameWatch?

    /// UI tests: records each display frame of a deferred swipe, the page flat or the leaf where it is drawn, until its
    /// turn has gone and the leaf has come down (or 30 s), then says what they showed (`reader.deferredSwipe`).
    private func watchDeferredSwipe(forward: Bool) {
        deferredSwipeWatch?.stop()
        deferredSwipe = DeferredSwipeFrames(forward: forward)
        curl.drawnEdge = nil
        var leafSeen = false, flatAfter = 0
        let watch = TurnFrameWatch { [weak self] in
            guard let self, !self.closed, self.deferredSwipe != nil else { return nil }
            if self.curl.isActive {
                let edge = self.curl.drawnEdge ?? Double(self.curl.finger.x / max(1, self.curl.size.width))
                self.deferredSwipe?.add(.leaf(edge))
                if self.deferredSwipe?.frames.contains(.turn) == true { leafSeen = true }
            } else {
                self.deferredSwipe?.add(.flat)
                if leafSeen { flatAfter += 1 }
            }
            return leafSeen && flatAfter >= 3 ? nil : []
        } ended: { [weak self] _, _, _ in self?.endDeferredSwipe() }
        deferredSwipeWatch = watch
        watch.start()
    }

    private func endDeferredSwipe() {
        deferredSwipeWatch?.stop()
        deferredSwipeWatch = nil
        guard let frames = deferredSwipe else { return }
        deferredSwipe = nil
        let verdict = "\(frames.whole ? "whole" : "not whole"); leaf before its turn \(frames.leafBeforeTurn); stood \(frames.longestStand); back \(frames.framesBack); finished \(frames.finished); frames: \(frames.sequence)"
        readerLog.notice("swipe: deferred, \(verdict, privacy: .public)")
        weakModel?.deferredSwipeProbe = verdict
    }
    /// His jump Readium refused while busy, held until it is idle (`go(his:)`).
    private let refusedJumps = RefusedJumps()
    /// His refused jumps and how each ended, counted for telemetry (`RefusedJumpCounts`).
    private var refusedJumpCounts = RefusedJumpCounts()
    /// UI tests: how each jump of his ended here, "<path>:<end>", for the refused-jumps probe.
    private(set) var probeEnds: [String] = []
    /// UI tests: his jumps sent to Readium so far, for `LaunchOptions.readiumBusyForJump`.
    private var hisSendsForTest = 0
    /// The glass's first finger now down: where (in the navigator's view), when, and whether it has dragged.
    private var pressDown: (point: CGPoint, time: TimeInterval, dragged: Bool)?
    /// Each first finger down's number, so a press recovered late knows whether another has begun since.
    private var pressSerial = 0
    /// When WebKit's own selection press last began (`webKitSelectionPress`), in touches' time.
    private var webKitPressAt: TimeInterval = 0
    /// A dropped long press's word and menu, offered by the reader itself (`PressRecovery`).
    private lazy var recoveredPress: RecoveredPress = {
        let press = RecoveredPress(host: self, highlight: { [weak self] in self?.gatefoldHighlight(nil) },
                                   note: { [weak self] in self?.gatefoldNote(nil) })
        press.presented = { [weak self] in self?.menuOffers.came(at: ProcessInfo.processInfo.systemUptime, webKit: false) }
        return press
    }()
    /// Whether this launch has seen a long press yet: its first is counted apart, as the cold one.
    private static var longPressSeen = false
    /// UI tests: the long presses counted so far in this reader (`reader.longPresses`).
    private var longPressesProbe = (total: 0, dropped: 0, recovered: 0, offWords: 0)
    /// UI tests: the word the newest recovered press selected (`reader.recoveredWord`).
    private var recoveredWordProbe = ""
    /// UI tests: presses given the reader's menu at the last look (`postcheck`).
    private var postcheckMenusProbe = 0
    /// How long each chapter's request took to reach the server, counted for telemetry (gatefold#832).
    private var serverWaits = ServerWaits()
    /// Page loads whose request stood still unanswered at the server, counted in `serverWaits` once each.
    private var unansweredCounted = Set<Int>()
    /// Page loads whose request hadn't reached the server when they stood still, counted in `serverWaits` once each.
    private var unreachedCounted = Set<Int>()
    /// How long each chapter's page took from its load's start until it was shown, counted for telemetry (gatefold#94).
    private var shownWaits = ShownWaits()

    /// UI tests (gatefold#1048's A/B): each landed turn's longest frame in ms, in order (`reader.turnWorstMs`, 0 for a
    /// turn with no frame), and the app's footprint at its landing, the highest so far (`reader.footprintMB`: last, most).
    private var turnWorsts: [Int] = []
    private var footprintsMB = (last: 0, most: 0)
    private func markTurnCost(longestMs: Int?) {
        turnWorsts.append(longestMs ?? 0)
        markForTest("reader.turnWorstMs", turnWorsts.map(String.init).joined(separator: " "))
        guard let mb = AppFootprint.megabytes() else { return }
        footprintsMB = (mb, max(footprintsMB.most, mb))
        markForTest("reader.footprintMB", "\(footprintsMB.last) \(footprintsMB.most)")
    }

    /// What drew this turn, set as it curls or fades, for the counts (`TurnFrames.Drawn`); nil for a turn that did neither.
    private var turnDrawn: TurnFrames.Drawn?
    /// UI tests: the counts' turns by what drew them, as `turnFrames` counts them (`reader.turnsDrawn`: metal, swiftui,
    /// fade).
    private var turnsDrawnForTest: [TurnFrames.Drawn: Int] = [:]
    /// UI tests (`-GatefoldJudgeTurns`): the turn under way's frames, and each judged turn so far.
    private var judgedTurn: JudgedTurn?
    private var judgedTurnWatch: TurnFrameWatch?
    private var turnsJudged: [String] = []
    /// Each judged turn's number, so a frame's commit read after its turn has ended is never counted in the next.
    private var judgedTurnSerial = 0

    /// UI tests: one judged turn's frames so far.
    private struct JudgedTurn {
        var frames: DeferredSwipeFrames
        var drawn: String
        /// Frames committed with the curl showing and no leaf drawn.
        var undrawn = 0
        /// Ticks that saw no leaf drawn whose frame's commit drew it: the tick ran first, and the frame showed the leaf.
        var drawnAtCommit = 0
        /// Ticks with no leaf drawn whose frame hasn't committed yet: counted as undrawn if the turn ends first.
        var waiting = 0
        var firstEdge: Double?
        /// What each undrawn frame showed, once read.
        var seen: [String] = []
        /// Whether the turn has sent the move beneath: the page under the overlay may be the one it turns to.
        var moveSent = false
    }

    /// UI tests: records each display frame of this turn, from its curl showing until it has landed, as a deferred
    /// swipe's are (`DeferredSwipeFrames`), then says in `reader.turnsJudged` what drew it, whether its frames were whole,
    /// its first leaf's edge (a curl that starts mid-page jumped) and the frames its curl showed with no renderer having
    /// drawn its leaf (blank). Each frame's edge is the one drawn (`CurlModel.drawnEdge`), by Metal or SwiftUI.
    ///
    /// A display link's tick runs before its frame's commit, where SwiftUI builds what changed. So a tick that sees no leaf
    /// drawn is judged at that commit (`judgeUndrawnTick`): drawn there, its frame showed the leaf; not drawn, the frame
    /// is undrawn, and what the screen showed is read from the screen (main run 47844143883 counted 1 such frame on a
    /// SwiftUI turn, with nothing to say which).
    private func judgeTurn(forward: Bool) {
        // A turn still being judged when the next begins is said as it stands, never dropped: its frames say why it
        // didn't end (probe run 47786619729 lost a SwiftUI turn's verdict this way).
        if judgedTurn != nil { endJudgedTurn(unfinished: true) }
        judgedTurnWatch?.stop()
        var frames = DeferredSwipeFrames(forward: forward)
        frames.add(.lift)
        frames.add(.turn)
        judgedTurnSerial += 1
        judgedTurn = JudgedTurn(frames: frames, drawn: turnDrawn?.rawValue ?? "none")
        curl.drawnEdge = nil
        curl.builtBySwiftUI = 0
        var leafSeen = false, flatAfter = 0
        let watch = TurnFrameWatch { [weak self] in
            guard let self, !self.closed, self.judgedTurn != nil else { return nil }
            if self.curl.isActive {
                if let edge = self.curl.drawnEdge {
                    if self.judgedTurn?.firstEdge == nil { self.judgedTurn?.firstEdge = edge }
                    self.judgedTurn?.frames.add(.leaf(edge))
                    leafSeen = true
                } else {
                    self.judgeUndrawnTick()
                }
            } else {
                self.judgedTurn?.frames.add(.flat)
                if leafSeen { flatAfter += 1 }
            }
            return leafSeen && flatAfter >= 3 ? nil : []
        } ended: { [weak self] _, _, _ in self?.endJudgedTurn() }
        judgedTurnWatch = watch
        watch.start()
    }

    private func endJudgedTurn(unfinished: Bool = false) {
        judgedTurnWatch?.stop()
        judgedTurnWatch = nil
        guard let t = judgedTurn else { return }
        judgedTurn = nil
        let f = t.frames
        // A tick whose frame hasn't committed yet is counted as undrawn: nothing says its frame showed the leaf.
        let undrawn = t.undrawn + t.waiting
        let seen = t.seen + Array(repeating: "its frame not yet committed", count: t.waiting)
        let verdict = "\(t.drawn) \(f.whole ? "whole" : "not whole") first \(t.firstEdge.map { String(format: "%.2f", $0) } ?? "none") undrawn \(undrawn) stood \(f.longestStand) back \(f.framesBack) finished \(f.finished)\(unfinished ? " unfinished" : "") ticks before the leaf's commit \(t.drawnAtCommit)\(seen.isEmpty ? "" : " (undrawn: \(seen.joined(separator: "; ")))")"
        readerLog.notice("turn judged: \(verdict, privacy: .public); frames: \(f.sequence, privacy: .public); SwiftUI built it \(self.curl.builtBySwiftUI, privacy: .public) times")
        turnsJudged.append(verdict)
        markForTest("reader.turnsJudged", turnsJudged.joined(separator: " | "))
    }

    /// UI tests: a judge's tick saw the curl showing with no leaf drawn. The tick runs before its frame's commit, so the
    /// frame is judged after that commit (a run loop observer after Core Animation's): a leaf drawn by then was in the frame,
    /// and none drawn means the frame went to the screen with the curl showing and no leaf. That frame's screen is read:
    /// whether the page under the overlay was shown or hidden, whether the move beneath had been sent, how many times
    /// SwiftUI had built the curl, and its pixels against the leaf's (`undrawnFrameSeen`).
    private func judgeUndrawnTick() {
        guard judgedTurn != nil else { return }
        judgedTurn?.waiting += 1
        let serial = judgedTurnSerial
        // Core Animation commits main's changes as the run loop is about to wait, at order 2,000,000: one run later than that
        // on the same pass sees what this tick's frame committed.
        let after = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, false,
                                                       2_000_001) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.undrawnTickCommitted(serial: serial) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), after, .commonModes)
    }

    private func undrawnTickCommitted(serial: Int) {
        guard !closed, serial == judgedTurnSerial, var t = judgedTurn, t.waiting > 0 else { return }
        t.waiting -= 1
        if let edge = curl.drawnEdge {
            t.drawnAtCommit += 1
            if t.firstEdge == nil { t.firstEdge = edge }
            t.frames.add(.leaf(edge))
            judgedTurn = t
            return
        }
        t.undrawn += 1
        let page = navigator.view!
        let shown = page.alpha > 0.01 && !page.isHidden && page.window != nil
        let state = "SwiftUI built it \(curl.builtBySwiftUI) times, move \(t.moveSent ? "sent" : "not sent"), page \(shown ? "shown" : String(format: "hidden (alpha %.2f)", page.alpha))"
        // The screen is copied for a turn's first undrawn frame only, after its judgement is taken: the copy holds main,
        // so a second read could make a later frame late and judge the read, not the turn.
        let reads = t.undrawn == 1
        judgedTurn = t
        guard reads else {
            let seen = "\(state), the screen not read (read once a turn)"
            readerLog.notice("turn judged: a frame committed with the curl showing and no leaf drawn: \(seen, privacy: .public)")
            judgedTurn?.seen.append(seen)
            return
        }
        // Read after the run loop's pass, never in its observer: copying the screen renders it.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed else { return }
            // A leaf drawn by the time the screen is read was drawn in a later commit, which the copy may show.
            let seen = "\(state), the screen \(self.undrawnFrameSeen())\(self.curl.drawnEdge == nil ? "" : " (read after a later commit drew the leaf)")"
            readerLog.notice("turn judged: a frame committed with the curl showing and no leaf drawn: \(seen, privacy: .public)")
            if serial == self.judgedTurnSerial { self.judgedTurn?.seen.append(seen) }
        }
    }

    /// UI tests: the screen as last drawn (`drawHierarchy`, at 1x), over the page, against the leaf: the leaf's page as it
    /// was ("as the leaf"), paper alone or one colour ("bare"), or something else, with the 24x32 signatures' difference.
    private func undrawnFrameSeen() -> String {
        guard let window = view.window, let page = navigator.view, let top = curl.top else { return "unread (no window or leaf)" }
        // The leaf is the whole page, or the web view's own picture where it sits on the page (`topFrame`).
        let onPage = curl.topFrame ?? page.bounds
        let rect = page.convert(onPage, to: window)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let shot = UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            _ = window.drawHierarchy(in: CGRect(origin: CGPoint(x: -rect.minX, y: -rect.minY), size: window.bounds.size),
                                     afterScreenUpdates: false)
        }
        guard let screen = PageSignature(shot), let leaf = PageSignature(top) else { return "unread (no signature)" }
        let paper = PageSignature.rgb(UIColor(curl.paper))
        let difference = screen.differences(from: leaf)
        if screen.matches(leaf) { return "as the leaf (\(difference))" }
        if screen.isBare(paper: paper) { return "bare, mean grey \(Int(screen.mean)) (\(difference))" }
        return "unlike the leaf (\(difference))"
    }

    /// Set once this install has curled a page, so the counts mark its first curl alone
    /// (`TurnFrames.Counts.firstCurlFellBack`). A reader updating from a build before this key counts his first curl
    /// after the update too.
    static let curledOnThisInstallKey = "GatefoldCurledOnThisInstall"

    private func noteTurnFrames(_ longestMs: Int?) {
        defer { turnInput = nil; turnLeaf = .absent; turnDrawn = nil }
        guard let input = turnInput, let longestMs else { return }
        let curled = turnDrawn == .metal || turnDrawn == .swiftui
        // Kept in the library's store: the app's own for his library, and a store of each test's own for a test's, which
        // run in parallel (gatefold#989; dispatch 47803835480's UnfoldRestoreHostTests curled and wrote the app's).
        let settings = weakModel?.librarySettings
        let firstCurl = curled && settings.map { !$0.bool(forKey: Self.curledOnThisInstallKey) } == true
        if firstCurl { settings?.set(true, forKey: Self.curledOnThisInstallKey) }
        if let batch = turnFrames.add(input, longestMs: longestMs, leaf: turnLeaf, drawn: turnDrawn,
                                      firstCurlOfInstall: firstCurl) {
            GatefoldTelemetry.shared.capture(batch, sent: .batch, pipeline: MetalCurl.pipeline)
        }
    }
    private var panStart: CGPoint = .zero
    /// Where the swipe's finger went down (`shouldReceive`): the pan begins only after the finger has already
    /// moved some way, and its translation starts from there.
    private var panTouchDown: CGPoint = .zero
    /// The page's own swipe (curl and fade), told apart from every other recognizer this controller delegates.
    private weak var pagePan: UIPanGestureRecognizer?
    private var panForward = true
    /// Set when the pan ends before the turn is ready; the preparing task finishes with it.
    private var panEnded: Bool?
    /// His drag of the page (curl or fade) is on it, from its begin to its lift, whether it lifted a leaf or waits for
    /// Readium (`panWaits`).
    private var dragging = false
    private var columns = 1

    init(model: ReaderModel, publication: Publication, initialLocation: Locator?, preferences: EPUBPreferences) throws {
        self.weakModel = model
        self.publication = publication
        self.preferences = preferences
        counterLimit = Self.countersInTests ?? LaunchOptions.counters ?? Self.counters
        navigator = try Self.makeNavigator(publication: publication, at: initialLocation, preferences: preferences)
        super.init(nibName: nil, bundle: nil)
        OpenScriptStall.arm()
        MoveAfterLoad.watch()
        NativeScroll.watch()
        navigator.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Readium's bands above and below a phone's words, by vertical size class.
    static let contentInsets: [UIUserInterfaceSizeClass: EPUBContentInsets] = [.compact: (top: 28, bottom: 28), .regular: (top: 44, bottom: 44)]

    static func makeNavigator(publication: Publication, at location: Locator?, preferences: EPUBPreferences) throws -> EPUBNavigatorViewController {
        let navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: location,
            config: .init(
                preferences: preferences,
                editingActions: Self.highlightEditingActions,
                // In scroll a sideways swipe never changes chapter: it threw him into the next one, and the
                // swipe back landed at that chapter's start or end, never his place (Ari, build 39). Chapters
                // turn by scrolling on past an end (`pagePanned`), or from the contents and the slider. A
                // fixed-layout page fits the screen and has nothing to scroll: there the swipe stays its turn.
                disablePageTurnsWhileScrolling: publication.metadata.layout != .fixed,
                contentInset: Self.contentInsets,
                // Readium shows and reports the first page only once every preloaded neighbour has loaded
                // too: 2 behind and 4 ahead held the cover up for three to six seconds. Neighbours load on
                // demand; a turn into a chapter still loading holds the old page (`renderedSnapshot`).
                preloadPreviousPositionCount: 0,
                preloadNextPositionCount: 0,
                decorationTemplates: HTMLDecorationTemplate.defaultTemplates().merging([.gatefoldSync: .gatefoldSync(), .gatefoldMatch: .gatefoldMatch()]) { a, _ in a }
                    .merging(Self.highlightTemplates) { a, _ in a }
            )
        )
        // The reader answers the keys itself (`ReaderKeys`). A navigator that took first responder as it appeared
        // heard every key and passed none on: the standby page under the Cloud's catch-up slip took it from the
        // reader, and no key turned (probe run 46358051558).
        navigator.becomesFirstResponderOnAppear = false
        // Every turn is covered by the reader's own leaf until the page beneath has drawn, so a turn into the next
        // chapter needs neither Readium's snapshot nor the 0.1 s it held it for: 100 ms of the 125 to 294 ms such a
        // turn took on the iPad (probe 47782598339), against 2 to 40 ms within a chapter.
        navigator.appCoversSlides = true
        return navigator
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        ReaderKeys.watchTyping()
        if let model = weakModel { readerLog.notice("open: host loads after \(Date().timeIntervalSince(model.openedAt), privacy: .public) s") }
        if let arm = LaunchOptions.turnPicturesArm { readerLog.notice("pictures: this reader is the A/B's \(arm, privacy: .public) arm (gatefold#991)") }
        if LaunchOptions.isUITest || LaunchOptions.openTour != nil { traceWebViews() }
        if LaunchOptions.isUITest, let looks = LaunchOptions.holdOpeningLoadLooks, looks > 0 {
            holdLoadForTest(looks: looks)
            heldUntilWordsBeneath = true
        }
        if LaunchOptions.holdOpeningLoadUntilCatchUp { heldUntilCatchUp = true; holdLoadForTest(looks: 0) }
        if LaunchOptions.isUITest { addLoadingProbe(); addPictureProbe(); addAskedAgainProbe(); addStallProbe(); addJumpVeiledProbe() }
        if LaunchOptions.metalCurl, LaunchOptions.isUITest {
            // How the curl's pipeline was made, for gatefold#1048's PR 2: now if it already is, else once it is.
            if let made = MetalCurl.madeForTest { markForTest("reader.metalPipeline", made) }
            MetalCurl.onMadeForTest = { [weak self] made in self?.markForTest("reader.metalPipeline", made) }
        }
        #if DEBUG
        if LaunchOptions.isUITest { markResignedActiveForTest(); markSearchCloseForTest(); markLastDragForTest() }
        #endif
        view.clipsToBounds = true
        // A book opened ahead of the tap waits behind the shelf, out of accessibility's reach until it is tapped.
        if weakModel?.isWarming == true { Self.sealed(view, true) }
        // Behind the shelf nobody sees its spinner, which would turn for as long as the page loads: paused, it still says
        // the page is loading (`isLoadingPage`) and draws no frame (#717).
        navigator.animatesLoadingIndicator = weakModel?.isWarming != true
        #if DEBUG
        AnimationCensus.tag(view, weakModel?.isWarming == true ? "warm page" : "open book")
        #endif
        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)

        // Any touch on the page means the next location is the reader's own (slide and scroll swipes
        // belong to Readium, so they're noticed here rather than in the pan handler).
        let noticer = TouchNoticer(onTouch: { [weak self] alone, point in
            // A finger down with no other on the glass: no finger the page still waits on is down.
            if alone { self?.pageTaps.aloneOnTheGlass() }
            if LaunchOptions.isUITest { self?.noteTouchReach(at: point) }
            // Web views loaded since the last location change bring their own scroll pans; switch them
            // off before this touch can drag the page sideways under the curl.
            self?.disablePanningIfNeeded()
            self?.weakModel?.noteInteraction()
        }, onDrag: { [weak self] in self?.weakModel?.noteDrag() },
        onFirstDown: { [weak self] point, time in
            self?.pageTaps.glassDown(at: point, time: time)
            self?.pressDown = (point, time, false)
            self?.pressSerial += 1
            self?.lastLook?.cancel()
        },
        onFirstLift: { [weak self] time in
            self?.pageTaps.glassLifted(time: time)
            self?.noteLongPress(liftedAt: time)
        },
        onFirstDrag: { [weak self] in
            self?.pageTaps.glassDragged()
            self?.pressDown?.dragged = true
        })
        noticer.delegate = self
        self.noticer = noticer

        addChild(curlHost)
        curlHost.view.backgroundColor = .clear
        curlHost.view.frame = view.bounds
        curlHost.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        curlHost.view.isUserInteractionEnabled = false
        curlHost.sizingOptions = []
        // The overlay must sit exactly over the page. With safe-area insets (the folded Duo's camera
        // column) SwiftUI centred it in the narrower safe area, so the lifted page drew shifted.
        curlHost.safeAreaRegions = []
        view.addSubview(curlHost.view)
        curlHost.didMove(toParent: self)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        pagePan = pan

        // A tap while a reflow hides the page: the page waits it out at alpha 0, which UIKit's hit-testing passes over,
        // under a cover that takes no touch, so the tap reached nothing and had no answer (main's App run 46568767335).
        // Caught here, on the reader's own view, and answered as a tap on the page.
        let hiddenTap = UITapGestureRecognizer(target: self, action: #selector(hiddenPageTapped(_:)))
        hiddenTap.delegate = self
        hiddenTap.cancelsTouchesInView = false
        hiddenTap.delaysTouchesEnded = false
        view.addGestureRecognizer(hiddenTap)
        hiddenPageTaps = hiddenTap

        wire(navigator)
        model.host = self
        model.hostIsHere() // a layout measured before the host was here (gatefold#302)
    }

    /// Taps, keys and touches on the page in view come here.
    private func wire(_ navigator: EPUBNavigatorViewController) {
        navigator.delegate = self
        // The page in front is built again when WebKit ends its process (`.terminated`): Readium doesn't reload it too.
        navigator.reloadsSpreadsOnProcessEnd = false
        navigator.spreadLoadChanged = { [weak self, weak navigator] load, event in
            guard let self, let navigator else { return }
            self.spreadLoadMoved(load, event, in: navigator)
        }
        lookSoon()
        if let noticer { navigator.view.addGestureRecognizer(noticer) }
        navigator.view.addGestureRecognizer(turnZoneTaps.recognizer)
        observers = [
            navigator.addObserver(pageTaps),
            navigator.addObserver(.key(.arrowRight) { [weak self] in self?.turn(forward: true) ?? false }),
            navigator.addObserver(.key(.arrowLeft) { [weak self] in self?.turn(forward: false) ?? false }),
            navigator.addObserver(.key(.space) { [weak self] in self?.turn(forward: true) ?? false }),
        ]
    }

    private func unwire(_ navigator: EPUBNavigatorViewController) {
        if let noticer { navigator.view.removeGestureRecognizer(noticer) }
        navigator.view.removeGestureRecognizer(turnZoneTaps.recognizer)
        hitMap = nil
        for case let token as InputObservableToken in observers { navigator.removeObserver(token) }
        observers = []
        navigator.delegate = nil
        navigator.spreadLoadChanged = nil
        navigator.reloadsSpreadsOnProcessEnd = true
        // Its loads go with it: the page in front now has loads of its own.
        endStalledLoads()
    }

    // MARK: The standby page

    /// Starts loading `locator`'s page in a second navigator behind this one. A new chapter needs a
    /// new web view, and a new web view took two to three seconds to load; loaded while the slip is
    /// up, the catch-up tap only has to swap it in.
    func prepareStandby(at locator: Locator) {
        prepareStandby(at: locator, rested: false, launch: nil)
    }

    /// `rested`: its wait for rest is over, holding `launch` (`untilRest`).
    private func prepareStandby(at locator: Locator, rested: Bool, launch held: Int?) {
        if let standby, standby.locator == locator { launchSettled(held); return }
        dropStandby()
        let takesKept = EPUBNavigatorViewController.hasWarmWebView
        // After his tap on a warm book, a standby that launches a page process waits for rest, as the count's counters do.
        if !rested, !takesKept, launchMustWait {
            standbyAtRest = locator
            readerLog.notice("standby: the Cloud place's page waits for rest after his tap")
            standbyWait = Task { @MainActor [weak self] in
                let launch = await self?.untilRest("standby page")
                guard let self else { return }
                guard !Task.isCancelled, let waiting = self.standbyAtRest else { self.launchSettled(launch); return }
                self.standbyWait = nil
                self.standbyAtRest = nil
                self.prepareStandby(at: waiting, rested: true, launch: launch)
            }
            return
        }
        standbyAtRest = nil
        var launch = held
        if takesKept { launchSettled(launch); launch = nil } else if !rested { launch = launchingNow("standby page") }
        guard !closed, isViewLoaded, let next = try? Self.makeNavigator(publication: publication, at: locator, preferences: preferences) else {
            launchSettled(launch)
            return
        }
        standbyLaunch = launch
        noteBehindThePage(takesKept: takesKept)
        let started = ContinuousClock.now
        // The page's own bands (`navigatorContentInset`), as the counters have them, before its view loads.
        // Without them it laid out for a taller page, and once swapped in Readium asked for the bands and
        // laid it out again under him: the landing's words ended a page on (#46, the web view 944 pt, then 758).
        let insets = CountingInsets { [weak self] in
            guard let self else { return nil }
            return self.navigatorContentInset(self.navigator)
        }
        standbyInsets = insets
        next.delegate = insets
        addChild(next)
        next.view.frame = navigator.view.frame
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        next.view.isUserInteractionEnabled = false
        // Out of sight and out of VoiceOver's reach until it is the page.
        Self.sealed(next.view, true)
        // Under the page, its spinner would turn unseen until it loads, or for good when it never does: paused (#717).
        next.animatesLoadingIndicator = false
        #if DEBUG
        AnimationCensus.tag(next.view, "standby page")
        #endif
        view.insertSubview(next.view, belowSubview: navigator.view)
        next.didMove(toParent: self)
        if LaunchOptions.isUITest { standbyAppearances += 1; weakModel?.standbyProbe = "appeared \(standbyAppearances)" }
        let columns = columns
        let ready = Task { @MainActor [weak self] in
            // Readium answers JavaScript once the spread has loaded, and fails at once before it has a spread.
            var answered = false
            for attempt in 0..<100 where !Task.isCancelled {
                if case .success = await next.evaluateJavaScript(ReaderJS.install) { answered = true; break }
                if attempt < 99 { try? await Task.sleep(for: .milliseconds(100)) }
            }
            // Dropped before it loaded (its limit ran out, or another took its place): it never loaded.
            guard !Task.isCancelled else { return }
            guard answered else {
                readerLog.notice("standby: the page never answered its scripts, \(ReaderModel.ms(since: started), privacy: .public) ms after the slip")
                return
            }
            _ = await ReaderHostController.onSpread { try await next.answer(ReaderJS.setColumns(columns)) }
            // Readium places the page by progression; turn to the page the words are on, as `settle` does.
            if let words = locator.text.highlight.map(ReaderJS.normalize), words.count >= 8 {
                let probe = String(words.prefix(24))
                for _ in 0..<3 where !Task.isCancelled {
                    let shown = ((try? await next.evaluateJavaScript(ReaderJS.visibleText).get()) as? String).map(ReaderJS.normalize) ?? ""
                    if shown.contains(probe) { break }
                    guard let exact = (try? await next.evaluateJavaScript(ReaderJS.progressionOf(words)).get()) as? Double else { break }
                    _ = await next.go(to: locator.copy(locations: { $0.progression = exact }, text: { $0 = Locator.Text() }), options: .init(animated: false))
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            // A jump to an anchor partway into its file (a Contents entry): the page is put on the anchor before it is
            // shown, so the swap shows his place. Left at the file's head, the swap showed that page for 0.5 s, then the
            // jump moved it (main run 46632243878, gatefold#847). The place is taken once two reads agree, as a jump's
            // landing takes it (`ReaderModel.land`): a layout still settling can read another.
            if locator.text.highlight == nil, let id = Self.anchorID(of: locator) {
                var last: Double?
                for _ in 0..<20 where !Task.isCancelled {
                    let read = (try? await next.evaluateJavaScript(ReaderJS.progressionOfId(id)).get()) as? Double
                    if let read, read < 0 { break } // laid out, and no such element: Readium's landing stands
                    if let read, let last, abs(last - read) < 0.001 {
                        _ = await next.go(to: locator.copy(locations: { $0.fragments = []; $0.progression = read }, text: { $0 = Locator.Text() }), options: .init(animated: false))
                        readerLog.notice("standby: put on its anchor \(id, privacy: .public) at \(read, privacy: .public) before it is shown")
                        if LaunchOptions.standbyScrollAtHead, let scroll = next.viewIfLoaded.flatMap(Self.webViewOnScreen(in:))?.scrollView {
                            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y), animated: false)
                            readerLog.notice("UI test: the standby page's scroll view is back at its file's head (GatefoldStandbyScrollAtHead)")
                        }
                        // The page's script answers the anchor before its scroll view, the screen, gets there: main's Duo
                        // (job 143287943078) swapped this page in 58 ms after the put, its scroll view still at 0 until
                        // 755 ms after it. The swap waits until the scroll view itself holds the anchor.
                        let t0 = ContinuousClock.now
                        // Its scroll view must have this document's length first: put by a size from the page it held
                        // before, it would hold another place (gatefold#1097).
                        if let self, let web = next.viewIfLoaded.flatMap(Self.webViewOnScreen(in:)) {
                            await self.scrollViewTakesThePagesLength(web, across: true, within: Self.landingScreenWait)
                        }
                        let there = await Self.bringScrollView(of: next, toHold: read, within: Self.landingScreenWait)
                        readerLog.notice("standby: its scroll view \(there ? "holds" : "never reached", privacy: .public) the anchor \(ReaderModel.ms(since: t0), privacy: .public) ms after the put")
                        break
                    }
                    last = read
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            guard !Task.isCancelled else { return }
            self?.standbyLoadsTold += 1
            readerLog.notice("standby: the Cloud place's page loaded \(ReaderModel.ms(since: started), privacy: .public) ms after the slip")
            // Tests only: the page under the page goes and comes back, appearing again.
            if LaunchOptions.isUITest, LaunchOptions.standbyReappears, let self, let page = self.standby?.navigator, page === next {
                page.view.removeFromSuperview()
                self.view.insertSubview(page.view, belowSubview: self.navigator.view)
                self.standbyAppearances += 1
                self.weakModel?.standbyProbe = "appeared \(self.standbyAppearances)"
                readerLog.notice("UI test: the standby page appeared again")
            }
        }
        standby = (next, locator, ready)
        standbyLoads = ChapterLoads<Int>()
        // Its loads are looked at as they move, as the page in front's are (gatefold#859).
        // Only its own: the page in front's loads are looked at when they move or a mark of theirs is due, not on every
        // move of the page behind them (gatefold#896).
        next.spreadLoadChanged = { [weak self] _, event in
            self?.lookSoon([.standby])
            // Its page process launched and asked for its page: the next launch after his tap may start.
            if Self.launchIsOver(event) { self?.launchSettled(launch, on: event) }
        }
        readerLog.notice("standby: loading the Cloud place's page behind this one")
        lookSoon([.standby])
    }

    /// For tests: the standby page and its load, while one is behind the page.
    var standbyPage: (navigator: EPUBNavigatorViewController, ready: Task<Void, Never>)? {
        standby.map { ($0.navigator, $0.ready) }
    }

    /// A book opened ahead of a tap that won't be shown: stop its pages loading, so a book the reader
    /// did tap gets the whole CPU (an abandoned warm page went on loading for seconds behind a cold open).
    func halt() {
        func stop(_ view: UIView) {
            if let web = view as? WKWebView { web.stopLoading() }
            view.subviews.forEach(stop)
        }
        stopCounting()
        // Only a view already loaded: reading `view` would load it, and start Readium, off screen.
        if let view = navigator.viewIfLoaded { stop(view) }
        readerLog.notice("warm: stopped loading \(self.weakModel?.bookID ?? "?", privacy: .public)")
    }

    /// Set by `close()`: the book is closed, and nothing starts a page again.
    private var closed = false

    /// The still picture `close()` put in the page's place, while the reader leaves the screen.
    private(set) weak var closePicture: UIView?

    /// The book closed (#109): retire the page's own navigator as well as its counters and standby, so its
    /// web views go, here and now, not on a view lifecycle call that may come late or not at all. On screen,
    /// a still picture of the page takes its place, so the reader stays drawn as it leaves.
    func close() {
        closed = true
        // What waits for rest goes now, and launches nothing.
        restTimer?.cancel()
        restTimer = nil
        let waiting = restWaiters
        restWaiters = []
        waiting.forEach { $0.go.resume(returning: nil) }
        let quiet = quietWaiters
        quietWaiters = []
        quiet.forEach { $0.go.resume() }
        // Its calls to its page end now, with no answer: a task waiting on one holds this reader, and a page handed on
        // or out of every window may never answer (`PageCalls`).
        pageCalls.cancelAll()
        readyLeaf.drop(.closed)
        // A turn under way as the book closes isn't counted, and its watch stops here.
        turnInput = nil
        frames.stop(counting: false)
        GatefoldTelemetry.shared.capture(turnFrames.take(), sent: .closed, pipeline: MetalCurl.pipeline)
        GatefoldTelemetry.shared.capture(longPresses.take(), sent: .closed)
        GatefoldTelemetry.shared.capture(serverWaits.take(), sent: .closed)
        GatefoldTelemetry.shared.capture(shownWaits.take(), sent: .closed)
        refusedJumps.drop(.closed)
        GatefoldTelemetry.shared.capture(refusedJumpCounts.take(), sent: .closed)
        endArrival()
        endLoadsWatch()
        stopCounting()
        placementWatch?.cancel()
        signDeadline?.cancel()
        signDeadline = nil
        signWatching = false
        endSettleWaits(.closed)
        loadingSign.stopAnimating()
        loadingSign.removeFromSuperview()
        dropStandby()
        if let trace = marginTrace { trace.view?.removeGestureRecognizer(trace); marginTrace = nil }
        if let view = viewIfLoaded, view.window != nil, let page = navigator.viewIfLoaded,
           let picture = closeSnapshot(of: page) {
            picture.frame = page.frame
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // A picture, not the page: VoiceOver has nothing to find on it while it leaves.
            picture.accessibilityElementsHidden = true
            view.addSubview(picture)
            closePicture = picture
        }
        // Its web view goes to the next book's first spread, its page process already through its first page: a later
        // open waited 3 to 6 s on CI for a new one (gatefold#1084). Only the page's own navigator: not its counters'
        // or standby's. Its recognizers go with it, so they stop telling this reader first: a drag or press on the
        // next book's page is the next reader's, and the kept web view holds nothing of this one.
        for scroll in pulledPages.allObjects {
            scroll.panGestureRecognizer.removeTarget(self, action: #selector(pagePanned(_:)))
        }
        pulledPages.removeAllObjects()
        for recognizer in heardSelectionPresses.allObjects {
            recognizer.removeTarget(self, action: #selector(webKitSelectionPress(_:)))
        }
        heardSelectionPresses.removeAllObjects()
        navigator.handsOnWebViewWhenRemoved = true
        Self.retire(navigator)
        let kept = EPUBNavigatorViewController.hasWarmWebView
        readerLog.notice("close: a web view kept for the next book \(kept, privacy: .public)")
        if kept { Self.parkHandedOn(in: view.window?.windowScene?.keyWindow ?? view.window) }
        resumeIfUncovered(all: true)
    }

    /// The web view handed on to the next book stays in `window`, faint and untouchable, until its warm page is up, as
    /// the launch's warm-up's does (`WebWarmup`). Out of every window WebKit suspends its page process, and with it the
    /// answers to scripts this reader sent the page before it closed: a task waiting on one kept the closed reader, and
    /// the web view it waited on, for good, past the memory warning that lets the kept web view go (gatefold#1084).
    /// Once its page is up those answers have come, and it leaves the window; a book that takes it first keeps it.
    private static func parkHandedOn(in window: UIWindow?) {
        guard let window else { return }
        final class Parked { weak var web: UIView?; var up = false }
        let parked = Parked()
        let web = EPUBNavigatorViewController.prewarmWebView { [weak window] in
            parked.up = true
            guard let web = parked.web, let window, web.superview === window else { return }
            web.removeFromSuperview()
            readerLog.notice("close: the web view kept for the next book is up, and out of the window")
        }
        guard !parked.up, web.superview == nil else { return }
        parked.web = web
        web.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        sealed(web, true)
        window.insertSubview(web, at: 0)
    }

    /// The page as it is on screen. A page not yet drawn even once has no picture to take from what is on screen,
    /// so it is drawn for the picture (#275).
    private func closeSnapshot(of page: UIView) -> UIView? {
        if let picture = page.snapshotView(afterScreenUpdates: false) { return picture }
        readerLog.notice("close: the page wasn't drawn yet; pictured after a screen update")
        return page.snapshotView(afterScreenUpdates: true)
    }

    /// For tests: the standby pages that said they loaded.
    private(set) var standbyLoadsTold = 0

    /// The standby page asked for while it waits for rest after his tap, and that wait.
    private var standbyAtRest: Locator?
    private var standbyWait: Task<Void, Never>?
    /// The launch the standby page holds after his tap, until its page process asks for its first page.
    private var standbyLaunch: Int?

    func dropStandby() {
        // One still waiting for rest is never made.
        standbyAtRest = nil
        standbyWait?.cancel()
        standbyWait = nil
        launchSettled(standbyLaunch)
        standbyLaunch = nil
        guard let old = standby else { return }
        // Where its loads stand as it goes (gatefold#94): a reload's page that never loaded says how far its request got.
        lookAtLoads(of: old.navigator, into: &standbyLoads, as: "standby load")
        logLoads(standbyLoads.end(ms: ReaderModel.ms(since: loadsClock)), as: "standby load")
        standbyLoads = ChapterLoads<Int>()
        old.navigator.spreadLoadChanged = nil
        armLoadsDeadline()
        for spread in old.navigator.spreadLoads where !spread.isLoaded {
            func said(_ known: Bool?, _ yes: String, _ no: String) -> String { known.map { $0 ? yes : no } ?? "not followed" }
            readerLog.notice("standby load: load \(spread.id, privacy: .public) dropped still loading; its request \(said(spread.requestReached, "at the server", "not at the server"), privacy: .public), \(said(spread.responseFinished, "answered", "not answered"), privacy: .public) (gatefold#94)")
        }
        if old.navigator.spreadLoads.isEmpty { readerLog.notice("standby load: dropped with no spread laid out (gatefold#94)") }
        standby = nil
        standbyInsets = nil
        old.ready.cancel()
        Self.retire(old.navigator)
    }

    /// Puts the standby page in front when it is `locator`'s, waiting for it to finish loading if it
    /// hasn't. False when there is none, and the caller jumps as usual.
    /// `limit`: how long it waits for the page to load. For a catch-up tap, a page that hasn't loaded in 1.5 s may never
    /// load, and the plain jump is no slower than waiting on; a reload has no plain way to fall back on.
    /// `stillWanted`: asked once it has loaded; false drops it unswapped (a newer jump of his took over meanwhile).
    /// `keepsUnloaded`: one that doesn't load in time is kept, for the caller to show as it stands
    /// (`swapInUnloadedStandby`).
    /// `beforeSwap` runs in the same step as the swap, just before it: nothing the swap sets off (the new page's report,
    /// its words) can come before it.
    func promoteStandby(for locator: Locator, stillWanted: @escaping () -> Bool) async -> Bool {
        await promoteStandby(for: locator, within: .milliseconds(1500), stillWanted: stillWanted)
    }

    func promoteStandby(for locator: Locator, within limit: Duration = .milliseconds(1500),
                        stillWanted: () -> Bool = { true }, keepsUnloaded: Bool = false, beforeSwap: () -> Void = {}) async -> Bool {
        await promote(for: locator, within: limit, stillWanted: stillWanted, keepsUnloaded: keepsUnloaded, beforeSwap: beforeSwap) == .swapped
    }

    /// How `promote` ended.
    enum StandbyPromotion {
        case swapped
        /// The slot didn't hold `locator`'s page, or another took the slot while it loaded.
        case notInSlot
        /// Its page didn't load within the limit.
        case notLoaded
        /// It loaded, and `stillWanted` said no.
        case unwanted
    }

    /// `promoteStandby`, saying how it ended, so a reload can tell a page that didn't load from one another replaced.
    func promote(for locator: Locator, within limit: Duration, stillWanted: () -> Bool = { true },
                 keepsUnloaded: Bool = false, beforeSwap: () -> Void = {}) async -> StandbyPromotion {
        guard let next = standby, next.locator == locator else { return .notInSlot }
        // Tests: a reload's wait only (its limit is the reader's own); a stalled load's fresh page has its own.
        let since = deadlines.now, isReload = limit == reloadLimit
        if isReload { reloadWaitForTest = since }
        let loaded = await Self.finished(next.ready, within: limit, on: deadlines)
        if isReload {
            reloadWaitForTest = nil
            lastReloadWaitForTest = (deadlines.now - since, loaded)
        }
        guard loaded else {
            if keepsUnloaded {
                readerLog.notice("standby: not loaded within \(String(describing: limit), privacy: .public); kept, for its page to be shown as it stands")
                return .notLoaded
            }
            // Only its own page: one dropped meanwhile (a stalled load's message drops its fresh page) may have left the
            // slot to another's.
            guard standby?.navigator === next.navigator else {
                readerLog.notice("standby: not loaded within \(String(describing: limit), privacy: .public), and already dropped")
                return .notInSlot
            }
            readerLog.notice("standby: not loaded within \(String(describing: limit), privacy: .public); dropped, and the caller goes its own way")
            dropStandby()
            return .notLoaded
        }
        guard standby?.navigator === next.navigator else { return .notInSlot }
        guard stillWanted() else { dropStandby(); return .unwanted }
        beforeSwap()
        swapIn(next)
        return .swapped
    }

    /// Puts `locator`'s standby page in front though it never loaded, when its web view has `locator`'s file: a reload
    /// whose load was lost too, its page hidden, for the last resort to show (`showAtAnchor`). False, dropping it,
    /// when there is no such page.
    private func swapInUnloadedStandby(for locator: Locator) -> Bool {
        guard let next = standby, next.locator == locator else { return false }
        guard let page = next.navigator.viewIfLoaded, Self.hasFile(of: locator, in: page) else {
            dropStandby()
            return false
        }
        readerLog.notice("standby: swapped in unloaded, its page to be shown as it stands")
        lastResortPagePast = Self.pagePast(Self.web(on: locator, in: page), as: "the standby page, swapped in unloaded")
        swapIn(next)
        return true
    }

    /// The last resort's page's past, read as the standby was swapped in unloaded (`pagePast`); nil when the last resort
    /// shows the page that was in view.
    private var lastResortPagePast: String?

    /// What a page carried from before the last resort took it (#1097): which page it is, the pages its web view showed
    /// before this one, where its scroll view was, whether it was ever drawn (its alpha) and whether it was in a window.
    /// A page that carries an old layout from an earlier life can read his anchor's box at 24 while its own scroll and
    /// its scroll view both say its head (run 47684519046).
    private static func pagePast(_ web: WKWebView?, as which: String) -> String {
        guard let web else { return "\(which), with no web view on its file" }
        let before = web.backForwardList.backList.map { $0.url.lastPathComponent }
        let scroll = web.scrollView
        return "\(which): \(before.count) pages before this one in its web view (\(before.suffix(3).joined(separator: ", "))), its scroll view at \(Int(scroll.contentOffset.x)),\(Int(scroll.contentOffset.y)), alpha \(String(format: "%.2f", scroll.alpha)), \(web.window == nil ? "in no window" : "in a window")"
    }

    /// Whether `view` holds a web view on `locator`'s file.
    private static func hasFile(of locator: Locator, in view: UIView) -> Bool { web(on: locator, in: view) != nil }

    /// The web view in `view` on `locator`'s file, if any.
    private static func web(on locator: Locator, in view: UIView) -> WKWebView? {
        let file = fileName(locator.href.string)
        func find(_ v: UIView) -> WKWebView? {
            if let web = v as? WKWebView { return web.url?.lastPathComponent == file ? web : nil }
            return v.subviews.lazy.compactMap(find).first
        }
        return find(view)
    }

    private func swapIn(_ next: (navigator: EPUBNavigatorViewController, locator: Locator, ready: Task<Void, Never>)) {
        // The swap is the landing: nothing queued for the old page may move the new one.
        reflowTask?.cancel()
        reflowGeneration += 1
        let t0 = ContinuousClock.now
        defer { readerLog.notice("standby: swapped in, \(ReaderModel.ms(since: t0), privacy: .public) ms on the main thread") }
        lookAtLoads(of: next.navigator, into: &standbyLoads, as: "standby load")
        standbyLoads = ChapterLoads<Int>()
        standby = nil
        // In front, it is no launch behind the page.
        launchSettled(standbyLaunch)
        standbyLaunch = nil
        let old = navigator
        unwire(old)
        next.navigator.view.frame = old.view.frame
        next.navigator.view.isUserInteractionEnabled = true
        Self.sealed(next.navigator.view, false)
        next.navigator.animatesLoadingIndicator = true
        #if DEBUG
        AnimationCensus.tag(next.navigator.view, "open book")
        #endif
        navigator = next.navigator
        frontPage += 1
        // Its own page in front now: a last resort's is gone with the navigator it stood on.
        lastResortPage = nil
        wire(navigator)
        signMayChange()
        standbyInsets = nil
        Self.retire(old)
        // A jump of his held on the old navigator goes to this one, idle with its page loaded.
        refusedJumps.navigatorBecameIdle()
        weakModel?.highlights.navigatorChanged()
        if let here = navigator.currentLocation { self.navigator(navigator, locationDidChange: here) }
    }

    /// True when `task` ends within `limit`, false as soon as `limit` passes. Never waits on past the limit: a task
    /// group's child awaiting `task.value` ignores the group's cancel, so the group waited out the whole load. On CI's
    /// starved iPad a catch-up tap waited 4 minutes on a standby page still loading, under a veil that let go after
    /// 150 beats, and the test read no words (merge-queue run 44170382162). The limit runs on `clock`, the host's
    /// deadline clock (`DeadlineClock`), so a test can skip a wait on a page that never loads.
    static func finished(_ task: Task<Void, Never>, within limit: Duration, on clock: DeadlineClock = DeadlineClock()) async -> Bool {
        let once = AnswerOnce<Bool>()
        Task { @MainActor in await task.value; once.resume(true) }
        let timer = Task { @MainActor in await clock.sleep(for: limit); once.resume(false) }
        let answer = await withCheckedContinuation { once.wait($0) }
        timer.cancel()
        return answer ?? false
    }

    // MARK: Screen pages

    /// The pages laying chapters out out of sight to count their pages (`countPages`).
    private var counter: (counters: Counters, task: Task<Void, Never>)?
    /// The counters a turn paused, and the layout they lay chapters out in, for the count to take up again
    /// (`pauseCounting`).
    private var pausedCounters: (navigators: [EPUBNavigatorViewController], layout: CounterLayout)?

    /// What a counter's figures depend on: the page's settings, its size and its columns.
    private struct CounterLayout: Equatable {
        let preferences: EPUBPreferences
        let size: CGSize
        let columns: Int
    }

    private var counterLayout: CounterLayout {
        CounterLayout(preferences: preferences, size: navigator.view.bounds.size, columns: columns)
    }

    /// A count's counters. One that stops answering is swapped for a fresh one, so the set changes while it counts.
    @MainActor private final class Counters {
        var navigators: [EPUBNavigatorViewController]
        init(_ navigators: [EPUBNavigatorViewController]) { self.navigators = navigators }
    }
    /// A count's counters at work, one task each; one made at rest after his tap joins them.
    @MainActor private final class CountWorkers {
        var tasks: [Task<Void, Never>]
        /// Makes the counters left to make after his tap, at rest.
        var grower: Task<Void, Never>?
        init(_ tasks: [Task<Void, Never>]) { self.tasks = tasks }
    }
    /// The counters' delegate, held here (a navigator holds its delegate weakly).
    private var countingInsets: CountingInsets?
    /// The standby page's delegate until it is the page (a navigator holds its delegate weakly).
    private var standbyInsets: CountingInsets?

    /// The screen the web view on screen shows, off its own scroll view, at once and with no script (gatefold#866, #867):
    /// a leave writes in the caller's own turn, where no script can answer. The page's script can sit seconds behind on a
    /// starved runner; the scroll view is the page shown. Not while a chapter loads (the scroll view can still be at 0
    /// as the page answers its place: App run 46612571034), nor in a right-to-left book, whose native offset counts
    /// from the left where Readium counts from the right.
    /// Nil, too, until the scroll view has the length of the document it holds now (`scrollViewHasItsDocumentsSize`): a
    /// reused or handed-on web view's scroll view can keep the page before's size, a one-page cover's, after its new
    /// document has loaded, and a screen read off it then names the wrong place (gatefold#1097).
    func screenNow() -> ScreenNow? {
        screen(sized: true)
    }

    /// The scroll view on screen as it is, before its length is found to be its document's: a width read on this
    /// document before and changed since was laid out again, whether or not the page has answered its new length yet.
    func screenAsItIs() -> ScreenNow? {
        screen(sized: false)
    }

    private func screen(sized: Bool) -> ScreenNow? {
        guard !isLoadingChapter, navigator.settings.readingProgression == .ltr, let page = navigator.viewIfLoaded,
              let web = Self.webViewOnScreen(in: page), let path = web.url?.path else { return nil }
        let scroll = web.scrollView
        guard scroll.contentSize.width > 0, scroll.bounds.width > 0 else { return nil }
        if sized, !scrollViewHasItsDocumentsSize(web) { return nil }
        return ScreenNow(path: path, scrollLeft: Double(scroll.contentOffset.x), scrollWidth: Double(scroll.contentSize.width),
                         viewportWidth: Double(scroll.bounds.width))
    }

    /// Puts the scroll view on the spread `place` is on and waits on its own offset until it shows it (gatefold#793). A
    /// Cloud catch-up's settle had put the words on the left page at 8256 pt, and the page's script and Readium named
    /// that spread, while the scroll view stayed at 6880 for as long as he stayed (main run 46709687455). The script's
    /// answer is the web content's; the scroll view's is the screen's. Watched on `contentOffset` (KVO), as a brush's
    /// lay-back is (gatefold#855), with nothing polled. A move on a page he can see is held behind a picture of it.
    /// A screen that can't be read is no screen that came: a change of the scroll view's size between its width
    /// agreeing with the page's and the read clears the agreement (KVO), and the read came back nil. It returned true
    /// with the scroll view never moved, at 0 of 13940 pt (PR run 47817842620, gatefold#1140). It waits for the
    /// agreement again instead (`screenWhenSized`, on KVO, nothing polled), and says false if the screen still can't be
    /// read.
    func bringScreen(to place: Locator) async -> Bool {
        // Put on a spread by the page's own width only (gatefold#1079).
        await screenTakesThePagesWidth()
        #if DEBUG
        afterTheScreenTookThePagesWidthForTest?()
        #endif
        guard let progression = place.locations.progression else { return true }
        var read = screenNow()
        if read == nil { read = await screenWhenSized(within: Self.landingScreenWait) }
        guard let screen = read, let scroll = Self.webViewOnScreen(in: navigator.view)?.scrollView else {
            readerLog.notice("screen: bringScreen read no screen once the scroll view took the page's width, nor within \(Self.landingScreenWait, privacy: .public); it never came")
            return false
        }
        guard ScreenPageGeometry.document(screen.path, isChapter: place.href.string) else { return false }
        // His words' spread is the one that holds them, on its left page or its right (`ScreenPageGeometry.holds`).
        let shows: @MainActor () -> Bool = { [weak self] in
            guard let self, let now = self.screenNow() else { return false }
            return ScreenPageGeometry.holds(progression: progression, scrollWidth: now.scrollWidth,
                                            scrollLeft: now.scrollLeft, viewportWidth: now.viewportWidth)
        }
        if shows() { return true }
        let width = scroll.bounds.width, content = scroll.contentSize.width
        guard width > 0, content > width else { return false }
        let x = ScreenPageGeometry.screenHolding(progression: progression, scrollWidth: Double(content), viewportWidth: Double(width))
        var picture: UIView?
        let seen = !pageCovered && settlePicture == nil
        if seen, holdSettlePicture() { picture = settlePicture }
        if seen, picture == nil { noteVisibleMove("a landing's scroll view put on its spread") }
        let once = AnswerOnce<Bool>()
        let watch = scroll.observe(\.contentOffset, options: [.new]) { _, _ in
            MainActor.assumeIsolated { if shows() { once.resume(true) } }
        }
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: Self.landingScreenWait)
            once.resume(shows())
        }
        scroll.setContentOffset(CGPoint(x: x, y: scroll.contentOffset.y), animated: false)
        if shows() { once.resume(true) }
        let came = await withCheckedContinuation { once.wait($0) } ?? false
        watch.invalidate()
        deadline.cancel()
        if let picture, settlePicture === picture {
            if came { await releaseSettlePicture(current: { true }) } else { dropSettlePicture() }
        }
        return came
    }

    /// How long a landing's scroll view is given to reach its spread once put there.
    private static let landingScreenWait: Duration = .seconds(2)

    #if DEBUG
    /// A unit test's own, run in `bringScreen` between the scroll view taking the page's width and the screen's read.
    var afterTheScreenTookThePagesWidthForTest: (@MainActor () -> Void)?
    #endif

    /// What each web view's scroll view was last found to agree with: the document it held and the length both had then,
    /// each way its pages can run (across, its width; down, its height). Cleared by a new document and by any change of
    /// the scroll view's content size, each of which asks the page again (KVO; nothing polls), so a reused web view's
    /// scroll view is never taken at a size from its page before. Kept apart by the way they were measured: in Scroll,
    /// the late look's wait for the page's width noted the 1376 pt width as agreed, and the next read compared the
    /// scroll view's 31648 pt height with it. The screen read nil until the page was asked again, 1 s a look, and two
    /// such looks took the restore past the reflow's 12 s watchdog: the switch to Scroll never settled (main run
    /// 47742408817).
    private final class DocumentSize {
        weak var web: WKWebView?
        var agreed: [Bool: (url: URL, length: CGFloat)] = [:]
        var watches: [NSKeyValueObservation] = []
        var asking = false
        var askAgain = false
        init(_ web: WKWebView) { self.web = web }
    }
    private var documentSizes: [ObjectIdentifier: DocumentSize] = [:]

    /// The length of `web`'s scroll view's content the way its pages run: across, its width; down (scroll mode), its height.
    private func contentLength(_ web: WKWebView, across: Bool) -> CGFloat {
        across ? web.scrollView.contentSize.width : web.scrollView.contentSize.height
    }

    /// True once `web`'s scroll view's content has been found as long as the document it holds now (its URL), and hasn't
    /// changed since. False until then, and the page is asked: a reused or handed-on web view's scroll view can still
    /// have the size of the page it held before, a one-page cover's, after its new document loaded (gatefold#1097). Read
    /// at once with no script; the asking is in the background, and the next read has its answer.
    func scrollViewHasItsDocumentsSize(_ web: WKWebView) -> Bool {
        let size = documentSize(of: web), across = pagesRunAcross
        if let agreed = size.agreed[across], agreed.url == web.url, abs(contentLength(web, across: across) - agreed.length) < 1 {
            return true
        }
        askDocumentsSize(size)
        return false
    }

    private func documentSize(of web: WKWebView) -> DocumentSize {
        let key = ObjectIdentifier(web)
        if let size = documentSizes[key], size.web === web { return size }
        documentSizes = documentSizes.filter { $0.value.web != nil }
        let size = DocumentSize(web)
        let changed: @MainActor () -> Void = { [weak self, weak size] in
            guard let self, let size else { return }
            size.agreed = [:]
            self.askDocumentsSize(size)
        }
        size.watches = [
            web.observe(\.url, options: [.new]) { _, _ in MainActor.assumeIsolated { changed() } },
            web.scrollView.observe(\.contentSize, options: [.new]) { _, _ in MainActor.assumeIsolated { changed() } },
        ]
        documentSizes[key] = size
        return size
    }

    /// Asks the page its length and notes it as agreed if its scroll view has it, for the document it still holds.
    private func askDocumentsSize(_ size: DocumentSize) {
        guard !size.asking else { size.askAgain = true; return }
        guard let web = size.web, let url = web.url else { return }
        size.asking = true
        let across = pagesRunAcross
        let script = across
            ? "document.scrollingElement ? document.scrollingElement.scrollWidth : -1"
            : "document.scrollingElement ? document.scrollingElement.scrollHeight : -1"
        web.evaluateJavaScript(script) { [weak self, weak size] result, _ in
            MainActor.assumeIsolated {
                guard let self, let size else { return }
                size.asking = false
                if let page = (result as? NSNumber)?.doubleValue, page > 0, let web = size.web, web.url == url,
                   abs(Double(self.contentLength(web, across: across)) - page) < 1 {
                    size.agreed[across] = (url, self.contentLength(web, across: across))
                }
                if size.askAgain {
                    size.askAgain = false
                    self.askDocumentsSize(size)
                }
            }
        }
    }

    /// `screenNow` once the scroll view on screen has its document's length (`scrollViewTakesThePagesLength`, within
    /// `limit`): for a caller that can wait, where `screenNow` would be nil for a scroll view not there yet.
    func screenWhenSized(within limit: Duration? = nil) async -> ScreenNow? {
        if let now = screenNow() { return now }
        guard !isLoadingChapter, let web = Self.webViewOnScreen(in: navigator.view) else { return nil }
        await scrollViewTakesThePagesLength(web, across: pagesRunAcross, within: limit)
        return screenNow()
    }

    /// Waits until the scroll view on screen is as wide as the page's own document, so a spread worked out from its width
    /// is the page's spread (gatefold#1079). Main run 47602411844's early unfold ("Unfold at 0.31 / Place"): the page had
    /// laid out at 39942 pt and its script said so, while the scroll view still had 48501 pt from a layout before it. The
    /// late look put the scroll view on his words' spread by the 48501 pt measure (6657), and once the scroll view took
    /// the page's 39942 pt, 6657 was the spread after his (5706): the reflow's check lost his words. Each change of the
    /// scroll view's `contentSize` (KVO) asks the page its width again; nothing polls. At once when they agree; past
    /// `limit`, the scroll view is used as it is and the log says so.
    func screenTakesThePagesWidth(within limit: Duration? = nil) async {
        guard let web = Self.webViewOnScreen(in: navigator.view) else { return }
        _ = await scrollViewTakesThePagesLength(web, across: true, within: limit)
    }

    /// `screenTakesThePagesWidth` for any web view and either way its pages run: true once `web`'s scroll view's content
    /// is as long as its page's document (scrollWidth across, scrollHeight down), at once if it already is or the page
    /// doesn't answer; false past `limit`. The last resort's reused, hidden web view kept the content size of the page it
    /// showed before, a one-page cover, and a native move there is bounded by it (#1097).
    @discardableResult
    func scrollViewTakesThePagesLength(_ web: WKWebView, across: Bool, within limit: Duration? = nil) async -> Bool {
        let scroll = web.scrollView
        let script = across
            ? "document.scrollingElement ? document.scrollingElement.scrollWidth : -1"
            : "document.scrollingElement ? document.scrollingElement.scrollHeight : -1"
        let length: @MainActor () -> Double = { Double(across ? scroll.contentSize.width : scroll.contentSize.height) }
        let pageLength: @MainActor () async -> Double? = {
            ((try? await web.evaluateJavaScript(script)) as? NSNumber).map(\.doubleValue).flatMap { $0 > 0 ? $0 : nil }
        }
        let agreed: @MainActor () -> Void = { [weak self] in
            guard let self, let url = web.url else { return }
            self.documentSize(of: web).agreed[across] = (url, CGFloat(length()))
        }
        // A page that doesn't answer is taken as it is, as before; one whose scroll view has its length is noted as agreed.
        guard let first = await pageLength() else { return true }
        if abs(length() - first) < 1 {
            agreed()
            return true
        }
        let started = ContinuousClock.now
        let stale = Int(length())
        let once = AnswerOnce<Bool>()
        let ask: @MainActor () -> Void = {
            Task { @MainActor in
                guard let page = await pageLength() else { return }
                if abs(length() - page) < 1 { once.resume(true) }
            }
        }
        let watch = scroll.observe(\.contentSize, options: [.new]) { _, _ in MainActor.assumeIsolated { ask() } }
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: limit ?? Self.landingScreenWait)
            once.resume(false)
        }
        // A change between the first read and the watch is asked about too.
        ask()
        let took = await withCheckedContinuation { once.wait($0) } ?? false
        watch.invalidate()
        deadline.cancel()
        if took { agreed() }
        let page = await pageLength() ?? -1
        let way = across ? "wide" : "tall"
        readerLog.notice("screen: the scroll view was \(stale, privacy: .public) pt \(way, privacy: .public), the page \(Int(first), privacy: .public) pt; \(took ? "it took the page's length" : "it never took the page's length", privacy: .public) after \(ReaderModel.ms(since: started), privacy: .public) ms (now \(Int(length()), privacy: .public) of \(Int(page), privacy: .public) pt)")
        return took
    }

    /// Puts `page`'s scroll view on the page that holds `progression` of its file, and waits on the scroll view's own
    /// offset (KVO) until it is there, within `limit`. For a page out of sight (a standby): the script's answer is the
    /// web content's, the scroll view's is the screen's, and a swap shows the scroll view's.
    private static func bringScrollView(of page: EPUBNavigatorViewController, toHold progression: Double,
                                        within limit: Duration) async -> Bool {
        guard let scroll = page.viewIfLoaded.flatMap(webViewOnScreen(in:))?.scrollView else { return false }
        let holds: @MainActor () -> Bool = {
            let width = scroll.bounds.width, content = scroll.contentSize.width
            guard width > 0, content > width else { return false }
            let at = CGFloat(progression) * content
            return at >= scroll.contentOffset.x - 0.5 && at < scroll.contentOffset.x + width - 0.5
        }
        // Put there once its width is known: a page whose layout hasn't reached its scroll view has none yet.
        var put = false
        let putIfDue: @MainActor () -> Void = {
            let width = scroll.bounds.width, content = scroll.contentSize.width
            guard !put, !holds(), width > 0, content > width else { return }
            put = true
            let x = min(max(0, (CGFloat(progression) * content / width).rounded(.down) * width), content - width)
            scroll.setContentOffset(CGPoint(x: x, y: scroll.contentOffset.y), animated: false)
        }
        if holds() { return true }
        let once = AnswerOnce<Bool>()
        let offset = scroll.observe(\.contentOffset, options: [.new]) { _, _ in
            MainActor.assumeIsolated { if holds() { once.resume(true) } }
        }
        let size = scroll.observe(\.contentSize, options: [.new]) { _, _ in
            MainActor.assumeIsolated { putIfDue(); if holds() { once.resume(true) } }
        }
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: limit)
            once.resume(holds())
        }
        putIfDue()
        if holds() { once.resume(true) }
        let came = await withCheckedContinuation { once.wait($0) } ?? false
        offset.invalidate()
        size.invalidate()
        deadline.cancel()
        return came
    }

    func screenGeometry() async -> (href: String, geometry: ScreenPageGeometry)? {
        await Self.geometry(of: navigator, columns: columns)
    }

    func layoutSettled(within limit: Duration) async -> Bool {
        guard let web = navigator.viewIfLoaded.flatMap({ Self.webViewOnScreen(in: $0) }) else { return false }
        let settle = await layoutSettles(web, within: limit)
        if let settle, !settle.settled {
            readerLog.notice("pages: the page in view still owed \(settle.waiting.joined(separator: ", "), privacy: .public) at its \(settle.ms, privacy: .public) ms limit; its chapter isn't counted from it")
        }
        return settle?.settled ?? false
    }

    private static func geometry(of navigator: EPUBNavigatorViewController, columns: Int) async -> (href: String, geometry: ScreenPageGeometry)? {
        await onSpread { try await measure(navigator, columns: columns) }
    }

    private static func measure(_ navigator: EPUBNavigatorViewController, columns: Int) async throws -> (href: String, geometry: ScreenPageGeometry)? {
        // The place read once the spread has answered: read first, it could name the spread this one replaced.
        _ = try await navigator.answer(ReaderJS.install)
        guard let location = navigator.currentLocation else { return nil }
        guard let json = try await navigator.answer(ReaderJS.geometry) as? String,
              let data = json.data(using: .utf8) else { return nil }
        struct Found: Decodable { var w: Double; var l: Double; var v: Double; var verso: Bool; var pinned: Bool; var doc: String? }
        guard let found = try? JSONDecoder().decode(Found.self, from: data) else { return nil }
        let href = location.href.string.split(separator: "#", maxSplits: 1).first.map(String.init) ?? location.href.string
        // Measured in the chapter it names, or not at all: a counter's location moves to the next chapter
        // while the previous one's web view is still current, and its columns would be counted as the next's.
        if let doc = found.doc, !ScreenPageGeometry.document(doc, isChapter: href) {
            readerLog.debug("pages: a look named \(href, privacy: .public) measured \(doc, privacy: .public)")
            return nil
        }
        return (href, ScreenPageGeometry(scrollWidth: found.w, scrollLeft: found.l, viewportWidth: found.v,
                                         columnsPerScreen: columns, verso: found.verso, pinned: found.pinned))
    }

    /// One book counts at a time, and only a book he has opened (gatefold#113): three books opened ahead of a tap
    /// counted behind the shelf at once, eighteen web views, and the app stopped answering for minutes; one at a time,
    /// they still held the shelf's frames for up to 1.4 s as he flicked it on a fresh launch (probe run 47941870937).
    static let countingTurns = CountingTurns()

    /// When he tapped this book while it waited open behind the shelf (`becameTheOpenBook`), until its count has made
    /// its counters. A web view behind the page is a web content process launched unless it takes the kept one, and
    /// the count's three and the standby page, all made at his tap, held main 1931 ms on CI's iPad with accessibility
    /// off, the open's longest frame 2436 ms (probe run 47985940163).
    private var tappedWarmAt: ContinuousClock.Instant?
    /// When an open from the shelf began, with no tap on a warm book, until its count has made its counters: its web
    /// views behind the page launch one at a time, the chapter kept beside the page first. Launched together, the kept
    /// chapter's page process and the count's three, it took 2.4 s to launch against 1.2 s for each counter's, and was
    /// ready to turn into 6.1 to 7.7 s after his page showed (verify run 48042246070, run 48055000888; gatefold#94).
    private var openedAt: ContinuousClock.Instant?
    /// Since when launches behind the page wait for rest: his tap on a warm book, or an open from the shelf.
    private var stagedSince: ContinuousClock.Instant? { tappedWarmAt ?? openedAt }
    /// An open from the shelf is staged and the chapter kept beside the page hasn't taken its launch: other launches
    /// behind the page wait for it, from the first that waits until `keptChapterBound`. Without it the count, asked for
    /// as the page took its layout, launched its counters before the cover lifted and the chapter was asked for: in
    /// the unit test's open 0.52 s before (dispatch 48066031972).
    private var keptChapterOwed = false
    /// When the first launch began waiting for the open's kept chapter.
    private var keptOwedHeldSince: ContinuousClock.Instant?
    /// How long launches wait for the open's kept chapter to be asked for, if his page's cover never lifts: as long as
    /// one launch may take (`launchBound`).
    static let keptChapterBound: Duration = launchBound
    /// Launches behind the page no longer wait for rest: whatever waited goes (`restChanged`).
    private func unstage() {
        tappedWarmAt = nil
        openedAt = nil
        keptChapterOwed = false
        keptOwedHeldSince = nil
        restChanged()
    }
    /// The zoom that brought the page up after his tap is over: the reader appeared (`viewDidAppear`), 1.29 to 1.81 s
    /// after the tap in five taps on CI's iPad (probe run 47985940163).
    private var zoomOver = true
    /// The zoom's end if the reader's appearance never says so: past the slowest measured (1.81 s).
    static let zoomBound: Duration = .seconds(3)
    /// A web view behind the page launched a page process after his tap, and the process hasn't yet asked for its first
    /// page: the next waits for that ask (`launchIsOver`), not for a time. A launch took 1.05 to 1.99 s on CI's iPad
    /// (probe run 47985940163).
    private var launchUnderWay: (token: Int, at: ContinuousClock.Instant, kind: String)?
    private var launchesMade = 0
    /// A launch's end if its page process never asks for its page: twice the slowest measured (1.99 s).
    static let launchBound: Duration = .seconds(4)
    /// The quiet after a turn before anything behind the page starts: the count's own wait for its chapters, from
    /// build 17 (#22), never measured.
    static let turnQuiet: Duration = .milliseconds(1500)
    /// What waits for rest after his tap, first come first served, one launch at a time.
    private var restWaiters: [(id: Int, go: CheckedContinuation<Int?, Never>, kind: String, asked: ContinuousClock.Instant)] = []
    private var restWaitersMade = 0
    /// What waits for turns to go quiet (`untilTurnsQuiet`): the count's chapters, its start and its resume. All go at once.
    private var quietWaiters: [(id: Int, go: CheckedContinuation<Void, Never>)] = []
    /// The one timer rest and the quiet wait on: the zoom's bound, a launch's bound, or a turn's quiet running out,
    /// whichever comes first. Set again by each change they depend on (`restChanged`); nothing looks again on an interval.
    /// It runs on the host's deadline clock (`deadlines`), as the tap, a turn's end and a launch are stamped, so a test
    /// skips the bounds and the quiet rather than waiting them out; in the app it is the real clock.
    private var restTimer: Task<Void, Never>?
    /// For tests: when each launch after his tap ended (its page process asked for its page, or its bound passed).
    private(set) var launchSettlesForTest: [ContinuousClock.Instant] = []
    /// For tests: a launch behind the page is under way.
    var launchUnderWayForTest: Bool { launchUnderWay != nil }

    /// After his tap on a warm book, a web view behind the page that would launch a page process waits for rest: the zoom
    /// over, no turn under way or ended within `turnQuiet`, and no other launch under way.
    private var launchMustWait: Bool {
        guard stagedSince != nil, !closed else { return false }
        return !zoomOver || isTurning || launchUnderWay != nil || keptChapterOwed && openedAt != nil
            || lastTurnEnded.map { deadlines.now - $0 < Self.turnQuiet } == true
    }

    /// Returns at rest, holding the one launch after his tap (its token, for `launchSettled`); nil when let go (cancelled,
    /// or the book closed) or when no tap is being waited on.
    /// `kind`: what launches (a counter, the standby page, the chapter kept ready), for the log.
    /// `first`: ahead of those already waiting.
    private func untilRest(_ kind: String, first: Bool = false) async -> Int? {
        guard launchMustWait else { return launchingNow(kind) }
        restWaitersMade += 1
        let id = restWaitersMade
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (go: CheckedContinuation<Int?, Never>) in
                if keptChapterOwed, keptOwedHeldSince == nil { keptOwedHeldSince = deadlines.now }
                restWaiters.insert((id, go, kind, deadlines.now), at: first ? 0 : restWaiters.endIndex)
                restChanged()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.letRestWaiterGo(id) }
        }
    }

    private func letRestWaiterGo(_ id: Int) {
        guard let i = restWaiters.firstIndex(where: { $0.id == id }) else { return }
        restWaiters.remove(at: i).go.resume(returning: nil)
    }

    /// A turn under way, or one ended within `turnQuiet`.
    private var turnsBusy: Bool {
        isTurning || lastTurnEnded.map { deadlines.now - $0 < Self.turnQuiet } == true
    }

    /// Returns once no turn is under way or ended within `turnQuiet` (at once if none is), when cancelled, or when the
    /// book closes. A turn's end sets the one timer (`restChanged`); nothing looks again on an interval.
    func untilTurnsQuiet() async {
        guard turnsBusy, !closed else { return }
        restWaitersMade += 1
        let id = restWaitersMade
        await withTaskCancellationHandler {
            await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
                quietWaiters.append((id, go))
                restChanged()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let i = self.quietWaiters.firstIndex(where: { $0.id == id }) else { return }
                self.quietWaiters.remove(at: i).go.resume()
            }
        }
    }

    /// Something rest or the quiet depends on changed (the zoom ended, a turn began or ended, a launch ended, the book
    /// closed): the quiet's waiters go if turns are quiet, the first rest waiter goes with the launch if it is rest now,
    /// and the one timer is set for the soonest bound or turn's quiet still waited on.
    private func restChanged() {
        restTimer?.cancel()
        restTimer = nil
        if !quietWaiters.isEmpty, closed || !turnsBusy {
            let going = quietWaiters
            quietWaiters = []
            going.forEach { $0.go.resume() }
        }
        while !restWaiters.isEmpty, !launchMustWait {
            let waiter = restWaiters.removeFirst()
            waiter.go.resume(returning: launchingNow(waiter.kind, waitedSince: waiter.asked))
        }
        // A turn under way sets none: its end calls here.
        guard !isTurning, !closed else { return }
        var due: [ContinuousClock.Instant] = []
        if let ended = lastTurnEnded, turnsBusy, !quietWaiters.isEmpty || !restWaiters.isEmpty { due.append(ended + Self.turnQuiet) }
        if !restWaiters.isEmpty, stagedSince != nil {
            if !zoomOver, let tapped = tappedWarmAt { due.append(tapped + Self.zoomBound) }
            if let launch = launchUnderWay { due.append(launch.at + Self.launchBound) }
            if keptChapterOwed, let held = keptOwedHeldSince { due.append(held + Self.keptChapterBound) }
        }
        guard let soonest = due.min() else { return }
        let deadlines = self.deadlines
        restTimer = Task { @MainActor [weak self] in
            await deadlines.sleep(until: soonest)
            guard !Task.isCancelled, let self else { return }
            self.restTimerRang()
        }
    }

    private func restTimerRang() {
        let now = deadlines.now
        if !zoomOver, let tapped = tappedWarmAt, now - tapped >= Self.zoomBound {
            zoomOver = true
            readerLog.notice("open: the reader hadn't appeared \(Int(Self.zoomBound / .milliseconds(1)), privacy: .public) ms after his tap; the zoom counts as over")
            GatefoldTelemetry.shared.capture("gatefold_rest_bound", properties: ["bound": .string("zoom")])
        }
        if keptChapterOwed, let held = keptOwedHeldSince, now - held >= Self.keptChapterBound {
            keptChapterOwed = false
            keptOwedHeldSince = nil
            readerLog.notice("rest: the open's kept chapter wasn't asked for \(Int(Self.keptChapterBound / .milliseconds(1)), privacy: .public) ms after a launch began waiting for it; the rest may launch")
            GatefoldTelemetry.shared.capture("gatefold_rest_bound", properties: ["bound": .string("kept")])
        }
        if let launch = launchUnderWay, now - launch.at >= Self.launchBound {
            readerLog.notice("rest: launch \(launch.token, privacy: .public) (\(launch.kind, privacy: .public)) hadn't asked for its page \(Int(Self.launchBound / .milliseconds(1)), privacy: .public) ms on; the next may launch")
            GatefoldTelemetry.shared.capture("gatefold_rest_bound", properties: ["bound": .string("launch")])
            launchUnderWay = nil
            launchSettlesForTest.append(.now)
            // The count's last launch: the tap is let go here, as its settle would have.
            if clearTapOnSettle { clearTapOnSettle = false; tappedWarmAt = nil; openedAt = nil }
        }
        restChanged()
    }

    /// A web view behind the page that launches a page process is being made now: after his tap, it is the one launch
    /// under way until it ends (`launchSettled`). Its token, or nil before a tap.
    /// One log line per launch after his tap: its number, its kind and its wait for rest (`waitedSince`, nil when none).
    private func launchingNow(_ kind: String, waitedSince asked: ContinuousClock.Instant? = nil) -> Int? {
        guard let tapped = stagedSince else { return nil }
        launchesMade += 1
        launchUnderWay = (launchesMade, deadlines.now, kind)
        readerLog.notice("rest: launch \(self.launchesMade, privacy: .public) (\(kind, privacy: .public)) waited \(asked.map { self.restMs(since: $0) } ?? 0, privacy: .public) ms for rest; goes \(self.restMs(since: tapped), privacy: .public) ms after his tap")
        return launchesMade
    }

    /// Milliseconds since `start` on `deadlines`, the clock rest's times are stamped on.
    func restMs(since start: ContinuousClock.Instant) -> Int {
        let d = deadlines.now - start
        return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }

    /// A spread's load moved on so far that its page process has launched (it asked for its page), or never will.
    /// Its page loaded was the end before: a counter's took over 4 s on CI's iPad (5.6 to 6.5 s where seen), so every
    /// launch after a tap ran to `launchBound` (run 48030578568). The launch is the process; its page's layout is the count's own work.
    static func launchIsOver(_ event: EPUBNavigatorViewController.SpreadLoadEvent) -> Bool {
        switch event {
        case .requested, .answered, .loaded, .shown, .failed, .cleared, .terminated, .spinnerStopped: true
        case .began: false
        }
    }

    /// The launch `token` ended (its page process asked for its page, on `event`, or it was let go): the next may start.
    private func launchSettled(_ token: Int?, on event: EPUBNavigatorViewController.SpreadLoadEvent? = nil) {
        guard let token, let launch = launchUnderWay, launch.token == token else { return }
        readerLog.notice("rest: launch \(token, privacy: .public) (\(launch.kind, privacy: .public)) over \(self.restMs(since: launch.at), privacy: .public) ms on, \(event.map { "its page \($0)" } ?? "let go", privacy: .public)")
        launchUnderWay = nil
        launchSettlesForTest.append(.now)
        if clearTapOnSettle { clearTapOnSettle = false; tappedWarmAt = nil; openedAt = nil }
        restChanged()
    }

    /// The count's counters are all made, and its last launch is still under way: the tap is let go once it ends.
    private var clearTapOnSettle = false
    /// The launch a counter holds, until its page process asks for its first page.
    private var counterLaunch: Int?

    /// A counter that launched a page process ends its launch once the process asks for its first page.
    private func watchLaunch(_ counting: EPUBNavigatorViewController, _ token: Int?) {
        guard let token else { return }
        counterLaunch = token
        counting.spreadLoadChanged = { [weak self, weak counting] _, event in
            guard Self.launchIsOver(event) else { return }
            counting?.spreadLoadChanged = nil
            self?.launchSettled(token, on: event)
        }
    }

    /// Counts each chapter in a second navigator behind this one, laid out as this one is (no verso,
    /// no pin), so the numbers are a clean layout's. It waits out turns, so a turn never shares the CPU,
    /// and its turn among the books (`countingTurns`).
    func countPages(_ hrefs: [String], record: @escaping @MainActor (String, Int) -> Void, finished: @escaping @MainActor () -> Void) {
        stopCounters()
        // What this count has recorded: a count asked again (a reflow, a run of turns) starts again with the rest.
        let counted = CountedHrefs()
        countAsk = counted
        let recording: @MainActor (String, Int) -> Void = { href, columns in
            counted.hrefs.insert(href)
            record(href, columns)
        }
        let opened = weakModel?.isWarming != true
        Self.countingTurns.ask(self, opened: opened, start: { [weak self] in
            guard let self else { return }
            counted.started = true
            guard counted.waited else { self.beginCounting(hrefs, record: recording, finished: finished); return }
            // A turn that comes later (a count ending, or his tap on a warm book) can land on the zoom's
            // frames: its counters are made once the zoom is over, if the turn is still this book's.
            counted.starts += 1
            let start = counted.starts
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                // Nor in a turn: the count's own wait for turns starts only once its counters exist.
                await self?.untilTurnsQuiet()
                // Not when a newer count of this book has been asked for, or a later turn of this one has come.
                guard let self, !self.closed, self.countAsk === counted, counted.starts == start,
                      Self.countingTurns.counting == ObjectIdentifier(self) else { return }
                let rest = hrefs.filter { !counted.hrefs.contains($0) }
                readerLog.notice("pages: \(self.weakModel?.bookID ?? "?", privacy: .public) takes its turn to count (\(rest.count, privacy: .public) of \(hrefs.count, privacy: .public) chapters)")
                self.beginCounting(rest, record: recording, finished: finished)
            }
        })
        if !counted.started {
            counted.waited = true
            readerLog.notice("pages: \(self.weakModel?.bookID ?? "?", privacy: .public) waits its turn to count")
        }
    }

    /// He tapped this book while it waited open behind the shelf: its count may start, and the chapter beside his
    /// page loads once that count is done (`prepareNextChapter`).
    func becameTheOpenBook() {
        if isViewLoaded { Self.sealed(view, false) }
        navigator.animatesLoadingIndicator = true
        #if DEBUG
        if isViewLoaded { AnimationCensus.tag(view, "open book") }
        #endif
        tappedWarmAt = deadlines.now
        launchUnderWay = nil
        clearTapOnSettle = false
        // Over when the reader appears (`viewDidAppear`); `zoomBound` only if it never says so.
        zoomOver = false
        Self.countingTurns.opened(self)
        // With no count to make (a book counted before), the chapter beside his page, a web view and so a page process,
        // loads at rest: it was asked for 600 ms after his tap, in the zoom (1.29 to 1.81 s, probe run 47985940163).
        guard !Self.countingTurns.holds(self) else { return }
        Task { @MainActor [weak self] in
            let launch = await self?.untilRest("kept chapter")
            guard let self else { return }
            guard !self.closed else { self.launchSettled(launch); return }
            // Once its launch is over nothing else waits on his tap: later web views behind the page start as they
            // always did.
            if self.prepareNextChapter(), let launch {
                self.chapterLaunch = (launch, nil)
                self.clearTapOnSettle = true
            } else {
                self.launchSettled(launch)
                if self.counter == nil, !Self.countingTurns.holds(self) { self.tappedWarmAt = nil; self.restChanged() }
            }
        }
    }

    /// The newest count asked for, so a turn arriving late never starts an older one.
    private var countAsk: CountedHrefs?

    @MainActor private final class CountedHrefs { var hrefs: Set<String> = []; var waited = false; var started = false; var starts = 0 }

    private func beginCounting(_ hrefs: [String], record: @escaping @MainActor (String, Int) -> Void, finished: @escaping @MainActor () -> Void) {
        stopCounters()
        // Every way out says so, or the slot keeps promising a number.
        guard !closed, isViewLoaded, preferences.scroll != true, !hrefs.isEmpty else {
            dropPausedCounters("nothing is left to count")
            Self.countingTurns.done(self)
            finished()
            return
        }
        let links = hrefs.compactMap { href in publication.readingOrder.first { $0.url().removingFragment().string == href } }
        CounterStall.arm(publication)
        // A chapter's cost is its web view loading (about 3 s each, one after another, in build 17), not
        // its measuring: several counters behind the page take chapters from one queue at once.
        // The counters a turn paused, on this same layout, count on: a new one is a web content process launched, which
        // took the app's cores from it for up to 4 s on CI just as he tapped again (main runs 47424842351, 47585383103).
        let wanted = min(counterLimit, links.count)
        let queue = CountQueue(links)
        let kept = takePausedCounters(upTo: wanted)
        // A new counter opens at the chapter it counts first. Opened at the book's start, it loaded the book's first
        // file in a web view of its own, and so a web content process of its own, before its first chapter's: 6
        // process launches for a count's 3 counters, where 3 do.
        var opening: [ObjectIdentifier: ReadiumShared.Link] = [:]
        var fresh: [EPUBNavigatorViewController] = []
        // One web view is kept at most, for the first spread made next.
        var keptLeft = EPUBNavigatorViewController.hasWarmWebView
        // After his tap on a warm book only a counter that takes the kept web view is made now, or one at rest; the
        // rest come one at a time at rest (`launchMustWait`), so no page process launches in the zoom or a turn.
        let staged = stagedSince != nil
        var launched = false
        for _ in kept.count..<wanted {
            if staged, !keptLeft, launched || launchMustWait { break }
            guard let link = queue.next() else { break }
            guard let counting = try? Self.makeNavigator(publication: publication, at: Self.start(of: link), preferences: preferences) else {
                queue.putBack(link)
                continue
            }
            noteBehindThePage(takesKept: keptLeft)
            if !keptLeft { launched = true; watchLaunch(counting, launchingNow("counter")) }
            keptLeft = false
            opening[ObjectIdentifier(counting)] = link
            fresh.append(counting)
        }
        let firstChapters = opening
        let made = kept + fresh
        countersMadeForTest += fresh.count
        fresh.forEach(noteMadeForTest)
        guard !made.isEmpty || (staged && queue.hasMore) else { Self.countingTurns.done(self); finished(); return }
        let workers = Counters(made)
        // The page's own bands (`navigatorContentInset`): without them a tablet counter laid its words out
        // 276 pt taller than the page and counted about a fifth too few columns.
        let insets = CountingInsets { [weak self] in
            guard let self else { return nil }
            return self.navigatorContentInset(self.navigator)
        }
        countingInsets = insets
        for counting in made {
            if kept.contains(where: { $0 === counting }) { counting.delegate = insets } else { place(counting, insets) }
        }
        if !kept.isEmpty { readerLog.notice("pages: the count takes up again with the \(kept.count, privacy: .public) counters its turn paused") }
        let columns = columns
        let started = ContinuousClock.now
        let pulse = CountPulse()
        // A counter at work: the chapter it was opened at, then the queue's.
        let work: @MainActor (EPUBNavigatorViewController, ReadiumShared.Link?) -> Task<Void, Never> = { first, firstLink in
                Task { @MainActor [weak self] in
                    var counting = first
                    var opened = firstLink
                    pulse.working += 1
                    defer { pulse.working -= 1 }
                    while !Task.isCancelled, let link = opened ?? queue.next() {
                        opened = nil
                        // A chapter laid out mid-burst costs the next turn frames: wait for `turnQuiet` without a turn.
                        if let host = self, host.turnsBusy {
                            queue.waitedForTurns = true
                            await host.untilTurnsQuiet()
                        }
                        guard !Task.isCancelled else { return }
                        switch await Self.count(link, in: counting, columns: columns, pulse: pulse, record: record) {
                        case .counted:
                            queue.counted += 1
                            self?.noteCountedForTest(by: counting)
                        case .unsettled:
                            // A chapter that never settled (its web view still loading under the others)
                            // goes to the back of the queue: a book with one uncounted chapter has no numbers.
                            if !Task.isCancelled { queue.retry(link) }
                        case .unanswered:
                            // Its counter stopped answering (gatefold#378: the count waited on it for good, and the
                            // book never had numbers): the chapter is counted again, and this counter is replaced.
                            guard !Task.isCancelled, let self else { return }
                            queue.retry(link, unanswered: true)
                            let takesKept = EPUBNavigatorViewController.hasWarmWebView
                            guard let fresh = try? Self.makeNavigator(publication: self.publication, at: nil, preferences: self.preferences) else { return }
                            self.noteBehindThePage(takesKept: takesKept)
                            readerLog.notice("pages: a counter stopped answering in \(link.url().removingFragment().string, privacy: .public) while the others answered \(pulse.answers, privacy: .public) times; a fresh one takes its place")
                            self.countersMadeForTest += 1
                            self.noteMadeForTest(fresh)
                            self.place(fresh, insets)
                            workers.navigators = workers.navigators.map { $0 === counting ? fresh : $0 }
                            Self.stopLoading(counting.view)
                            Self.retire(counting)
                            counting = fresh
                            if LaunchOptions.isUITest { self.weakModel?.countersReplacedProbe += 1 }
                        }
                    }
                }
        }
        let task = Task { @MainActor [weak self] in
            let running = CountWorkers(made.map { work($0, firstChapters[ObjectIdentifier($0)]) })
            // After his tap: the rest of the counters, one at a time, each once he is at rest (`untilRest`) and the
            // last one's page has loaded, while chapters are left to count.
            running.grower = Task { @MainActor [weak self] in
                while staged, workers.navigators.count < wanted, queue.hasMore, !Task.isCancelled {
                    guard let host = self else { return }
                    let launch = await host.untilRest("counter")
                    guard !Task.isCancelled, !host.closed, let link = queue.next() else { host.launchSettled(launch); break }
                    let takesKept = EPUBNavigatorViewController.hasWarmWebView
                    guard let counting = try? Self.makeNavigator(publication: host.publication, at: Self.start(of: link), preferences: host.preferences) else {
                        queue.putBack(link)
                        host.launchSettled(launch)
                        break
                    }
                    host.noteBehindThePage(takesKept: takesKept)
                    if takesKept { host.launchSettled(launch) } else { host.watchLaunch(counting, launch) }
                    host.countersMadeForTest += 1
                    host.noteMadeForTest(counting)
                    host.place(counting, insets)
                    workers.navigators.append(counting)
                    running.tasks.append(work(counting, link))
                    readerLog.notice("pages: a counter more at rest, \(workers.navigators.count, privacy: .public) of \(wanted, privacy: .public), \(host.stagedSince.map { host.restMs(since: $0) } ?? -1, privacy: .public) ms after his tap or the open")
                }
                // Its counters made, later counts (a reflow's) make theirs at once again, once its last launch is over.
                guard staged, !Task.isCancelled, let host = self, host.counter?.counters === workers else { return }
                if host.launchUnderWay == nil { host.unstage() } else { host.clearTapOnSettle = true }
            }
            await withTaskCancellationHandler {
                // Every counter's work, those the grower adds too. Once all have ended with no chapter left, the grower
                // has nothing to make; while chapters are left and none works (none was made at his tap), the count
                // waits for the grower's.
                var next = 0
                while !Task.isCancelled {
                    if next < running.tasks.count {
                        await running.tasks[next].value
                        next += 1
                        continue
                    }
                    guard queue.hasMore, let grower = running.grower else { break }
                    await grower.value
                    running.grower = nil
                }
                running.grower?.cancel()
            } onCancel: {
                Task { @MainActor in
                    running.grower?.cancel()
                    running.tasks.forEach { $0.cancel() }
                }
            }
            let counted = queue.counted
            guard !Task.isCancelled else { return }
            let ms = ReaderModel.ms(since: started)
            readerLog.notice("pages: counted \(counted, privacy: .public) of \(links.count, privacy: .public) chapters with \(workers.navigators.count, privacy: .public) counters in \(ms, privacy: .public) ms")
            GatefoldTelemetry.shared.capture("gatefold_page_count", properties: GatefoldTelemetry.pageCountProperties(
                ms: ms, chapters: links.count, counted: counted, counters: workers.navigators.count, waitedForTurns: queue.waitedForTurns))
            if self?.counter?.counters === workers { self?.stopCounting() }
            #if DEBUG
            // Every UI test: the hung shards never asked for the census.
            if LaunchOptions.isUITest {
                AnimationCensus.countsFinished += 1
                let running = AnimationCensus.running()
                readerLog.notice("animations at the count's end: \(running.count, privacy: .public) running\(running.isEmpty ? "" : ": " + running.joined(separator: "; "), privacy: .public)")
            }
            #endif
            finished()
        }
        counter = (workers, task)
        readerLog.notice("pages: counting \(links.count, privacy: .public) chapters behind the page with \(made.count, privacy: .public) counters\(staged && made.count < wanted ? ", the rest of \(wanted) at rest after his tap" : "", privacy: .public)")
    }

    /// The start of `link`'s chapter, for a counter opened there.
    private static func start(of link: ReadiumShared.Link) -> Locator {
        Locator(href: link.url().removingFragment(), mediaType: link.mediaType ?? .xhtml, locations: .init(progression: 0))
    }

    /// Puts a counter in the reader, out of sight beside the page.
    private func place(_ counting: EPUBNavigatorViewController, _ insets: CountingInsets) {
        counting.delegate = insets
        addChild(counting)
        // The same size as the page, laid out beside it, past the clipped edge. Behind the page, its
        // chapter came out in the reopen picture drawn from this view, laid over his page. A reflow
        // stops the count, so it never needs to follow the page's size.
        counting.view.frame = navigator.view.frame.offsetBy(dx: view.bounds.width + 64, dy: 0)
        counting.view.isUserInteractionEnabled = false
        Self.sealed(counting.view, true)
        // Off to the side of the page, its spinner would turn unseen for every chapter it lays out: paused (#717).
        counting.animatesLoadingIndicator = false
        #if DEBUG
        AnimationCensus.tag(counting.view, "counter")
        #endif
        view.insertSubview(counting.view, at: 0)
        counting.didMove(toParent: self)
    }

    /// The chapters still to count, shared by the counters.
    @MainActor private final class CountQueue {
        private var links: ArraySlice<ReadiumShared.Link>
        var counted = 0
        /// A counter waited for his turns to stop before taking a chapter.
        var waitedForTurns = false
        init(_ links: [ReadiumShared.Link]) { self.links = links[...] }
        /// Chapters are left to take.
        var hasMore: Bool { !links.isEmpty }
        private var tries: [String: Int] = [:]
        private var unanswered: [String: Int] = [:]
        func next() -> ReadiumShared.Link? { links.popFirst() }
        /// A chapter taken for a counter that couldn't be made goes back to the front.
        func putBack(_ link: ReadiumShared.Link) { links.insert(link, at: links.startIndex) }
        /// A chapter that never settled gets two more tries; one whose counter stopped answering gets two more on
        /// fresh counters, apart from those, so a starved runner's slow answers never cost a settled chapter's tries.
        func retry(_ link: ReadiumShared.Link, unanswered stopped: Bool = false) {
            let href = link.url().removingFragment().string
            let n: Int
            if stopped { unanswered[href, default: 0] += 1; n = unanswered[href]! } else { tries[href, default: 0] += 1; n = tries[href]! }
            // At the front: the chapters are counted in reading order, and each number waits on those before it.
            if n <= 2 { links.insert(link, at: links.startIndex) } else { readerLog.notice("pages: \(href, privacy: .public) never \(stopped ? "answered" : "settled", privacy: .public)") }
        }
    }

    /// How many chapters are counted at once. With 6, a quiet simulator's main was held 100 ms or more after the page
    /// was ready in 2 of 8 opens (the worst 938 ms: the counters' page processes took most of its cores); with 3, in
    /// none, the count of 16 chapters taking 6.7 to 7.3 s against 4.5 to 5.7 (gatefold#832, `PageCountersTests`).
    static let counters = 3
    /// Tests only: how many counters a host made in this task counts with (0 counts none), for the task's test alone.
    /// A test's own, never the shared store, which every suite running alongside would read (gatefold#989).
    @TaskLocal static var countersInTests: Int?
    /// How many counters this host counts with: its test's (`countersInTests`, read as it was made), a UI test's launch
    /// setting, or `counters`.
    private let counterLimit: Int

    /// How a chapter's count ended.
    private enum Counted { case counted, unsettled, unanswered }

    /// What a count's counters are doing: the gos and looks answered so far, and how many counters are still at work.
    /// A counter that waits while the others go on answering has stopped; one that waits while they all wait is on a
    /// starved runner, slow and not stuck (run 43497327071 replaced three such counters on their first chapters).
    @MainActor private final class CountPulse { var answers = 0; var working = 0 }

    /// The looks (50 ms each, longer on a starved runner) a counter's go or look may go without an answer before it
    /// counts as one that stopped answering. They run down only while it is the last counter at work or the others
    /// answer meanwhile, and start again while its web views' loading moves: about 120 s on a fast runner, inside the
    /// 300 s or more (600 reads) a test gives a count once the page is ready.
    private static let counterAnswerLooks = 2400

    /// Lays `link` out in `counting` and records its columns once two looks 150 ms apart agree (a web
    /// view still laying out, or still loading a font, reads short). Unsettled if the looks never agreed, and
    /// unanswered if a go or a look never came back (`counterAnswerLooks`).
    private static func count(_ link: ReadiumShared.Link, in counting: EPUBNavigatorViewController, columns: Int,
                              pulse: CountPulse, record: @MainActor (String, Int) -> Void) async -> Counted {
        // A counter made a moment ago can refuse a go while its first chapter is still loading: ask again
        // in place, since every number after this chapter waits for it.
        let go: @MainActor @Sendable () async -> Bool = { await counting.go(to: link, options: .init(animated: false)) }
        let loading: @MainActor () -> Double = { loadProgress(counting.view) }
        guard var went = await answered(within: counterAnswerLooks, moving: loading, pulse: pulse, go) else { return .unanswered }
        for _ in 0..<20 where !went && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            guard let again = await answered(within: counterAnswerLooks, moving: loading, pulse: pulse, go) else { return .unanswered }
            went = again
        }
        let href = link.url().removingFragment().string
        readerLog.debug("pages: \(href, privacy: .public) go \(went, privacy: .public)")
        var last: Int?
        for _ in 0..<40 where !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(150))
            let lookStart = ContinuousClock.now
            guard let look = await answered(within: counterAnswerLooks, moving: loading, pulse: pulse, {
                await CounterStall.hold(href, in: counting)
                return await geometry(of: counting, columns: columns)
            }) else { return .unanswered }
            readerLog.debug("pages: look \(href, privacy: .public) took \(ReaderModel.ms(since: lookStart), privacy: .public) ms")
            guard let (here, geometry) = look, here == href, geometry.columns > 0 else { continue }
            if geometry.columns == last { record(href, geometry.columns); return .counted }
            last = geometry.columns
        }
        return .unsettled
    }

    /// `body`'s answer, or nil once `looks` looks of 50 ms pass without one while `moving` holds still (a load
    /// still moving starts the looks again) and the count goes on without it (`pulse`: the other counters answered
    /// since it began waiting, or none is left at work), or the wait is cancelled. `body` is not awaited past that: a web view's
    /// script or load whose page stopped answering never came back, and the count waited on it for good
    /// (gatefold#378). Readium resumes a wait for a page's load once its counter leaves the reader, but not a script
    /// already sent to a web view that never answers: that body, and the counter it holds, stay until WebKit calls back.
    private static func answered<T: Sendable>(within looks: Int, moving: @escaping @MainActor () -> Double, pulse: CountPulse,
                                              _ body: @escaping @MainActor @Sendable () async -> T) async -> T? {
        let once = AnswerOnce<T>()
        let work = Task { @MainActor in
            let answer = await body()
            pulse.answers += 1
            once.resume(answer)
        }
        let watch = Task { @MainActor in
            var left = looks, seen = moving()
            let othersAt = pulse.answers
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(50))
                if once.answered || Task.isCancelled { return }
                let now = moving()
                if now != seen { seen = now; left = looks }
                // Only while the count goes on without it: everyone waiting together is a starved runner.
                else if pulse.answers > othersAt || pulse.working <= 1 { left -= 1 }
            }
            once.resume(nil)
        }
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { once.wait($0) }
        } onCancel: {
            Task { @MainActor in once.resume(nil) }
        }
        watch.cancel()
        if !once.bodyAnswered { work.cancel() }
        return answer
    }

    /// How far a counter's web views have loaded, summed: it moves while a chapter is still coming in.
    private static func loadProgress(_ view: UIView) -> Double {
        ((view as? WKWebView)?.estimatedProgress ?? 0) + view.subviews.reduce(0) { $0 + loadProgress($1) }
    }

    /// Takes a counter's web views off the network before it leaves (`stopCounters`).
    private static func stopLoading(_ view: UIView) {
        if let web = view as? WKWebView { web.stopLoading() }
        view.subviews.forEach(stopLoading)
    }

    /// Takes a navigator that is done (a counter, a standby page, the page a swap replaced) out of the reader,
    /// and lets go of its web views (#109). Readium clears its pages (stops them loading, resumes whatever
    /// waits on them) only when its pagination view leaves its superview, and UIKit tells only the view that
    /// left, so the pagination view comes out first. A page stopped mid-load held its web view, and its web
    /// content process, for good while a script waited on it: 187 of them after one Fine-Tune test.
    /// Takes a view and everything in it out of accessibility (VoiceOver, and a UI test's queries), or puts it back.
    /// `accessibilityElementsHidden` alone doesn't reach a web view's page: WebKit hands its page's elements to
    /// accessibility from the page's own process, and a query of the shelf walked every page behind it, the
    /// counters' among them (about 900 elements across 27 web views, against the shelf's 260; gatefold#357). An
    /// empty `accessibilityElements` ends the walk at this view.
    static func sealed(_ view: UIView, _ sealed: Bool) {
        view.accessibilityElementsHidden = sealed
        view.accessibilityElements = sealed ? [] : nil
    }

    static func retire(_ navigator: EPUBNavigatorViewController) {
        navigator.willMove(toParent: nil)
        if let view = navigator.viewIfLoaded {
            view.subviews.forEach { $0.removeFromSuperview() }
            view.removeFromSuperview()
        }
        navigator.removeFromParent()
        PageMute.left(navigator)
    }

    /// Stops the count and hands the turn to the next book waiting to count.
    func stopCounting() {
        launchSettled(counterLaunch)
        counterLaunch = nil
        // The open's count ended: nothing of it waits for rest any longer.
        if openedAt != nil, tappedWarmAt == nil { unstage() }
        stopCounters()
        dropPausedCounters("the count stopped")
        Self.countingTurns.done(self)
        prepareNextChapter()
    }

    /// Pauses the count for a turn, keeping its counters for the count to take up again on this layout. Retired, each
    /// count's resume made new ones: three web content processes launched 1.5 s after every turn. A chapter a counter
    /// was loading goes on loading in the counter's own process; no new chapter starts until turns go quiet.
    private func pauseCounting() {
        guard let old = counter else { return }
        counter = nil
        old.task.cancel()
        dropPausedCounters("a later turn paused the count again")
        pauseGeneration += 1
        pausedCounters = (old.counters.navigators, counterLayout)
        readerLog.notice("pages: a turn pauses the count, keeping its \(old.counters.navigators.count, privacy: .public) counters")
        Self.countingTurns.done(self)
    }

    /// Up to `count` of the counters a turn paused, if the layout is still the one they lay out; the rest go.
    private func takePausedCounters(upTo count: Int, because why: String = "the count takes them up") -> [EPUBNavigatorViewController] {
        guard let paused = pausedCounters else { return [] }
        pausedCounters = nil
        let now = counterLayout
        let fits = paused.layout == now
        if count > 0, !fits {
            let what = [paused.layout.size != now.size ? "size \(paused.layout.size) now \(now.size)" : nil,
                        paused.layout.columns != now.columns ? "columns \(paused.layout.columns) now \(now.columns)" : nil,
                        paused.layout.preferences != now.preferences ? "settings" : nil].compactMap { $0 }
            readerLog.notice("pages: the \(paused.navigators.count, privacy: .public) counters a turn paused don't fit this layout (\(what.joined(separator: ", "), privacy: .public)): they go")
        } else if count == 0 {
            readerLog.notice("pages: the \(paused.navigators.count, privacy: .public) counters a turn paused go: \(why, privacy: .public)")
        }
        let kept = fits ? Array(paused.navigators.prefix(count)) : []
        for counting in paused.navigators where !kept.contains(where: { $0 === counting }) {
            Self.stopLoading(counting.view)
            Self.retire(counting)
        }
        return kept
    }

    /// The counters a turn paused go: the count ended, or its layout did.
    private func dropPausedCounters(_ why: String) {
        _ = takePausedCounters(upTo: 0, because: why)
    }

    /// Stops the count, keeping its turn (a new count starting, or one giving way).
    private func stopCounters() {
        guard let old = counter else { return }
        counter = nil
        old.task.cancel()
        // Its web view shares the page's web process: a chapter still loading there would hold up a
        // reflow's looks at the page past their budgets.
        for counting in old.counters.navigators {
            Self.stopLoading(counting.view)
            Self.retire(counting)
        }
    }

    /// For measuring opens: when the first web view appears, starts loading and finishes, after the host loads.
    private func traceWebViews() {
        let start = Date()
        Task { [weak self] in
            var seen = false, loading = false
            for _ in 0..<300 {
                guard let self, let web = Self.firstWebView(in: self.navigator.view) else {
                    try? await Task.sleep(for: .milliseconds(20)); continue
                }
                let t = Date().timeIntervalSince(start)
                if !seen { seen = true; readerLog.notice("open: web view made after \(t, privacy: .public) s") }
                if web.isLoading, !loading { loading = true; readerLog.notice("open: web view loading after \(t, privacy: .public) s") }
                if loading, !web.isLoading { readerLog.notice("open: web view loaded after \(t, privacy: .public) s"); return }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    /// The span of `named`'s chapter the screen shows, read from its web view's own scroll position: native,
    /// so it answers while the page's scripts wait on a stalled restore (gatefold#276). Nil unless the web
    /// view most on screen holds that very chapter, paginated left to right.
    private func spanOnScreen(of named: Locator) -> ClosedRange<Double>? {
        // Each way it goes unread is logged: a leave that keeps Readium's name instead says why (gatefold#346).
        func unread(_ why: String) -> ClosedRange<Double>? {
            readerLog.notice("reflow: the page's span on screen unread: \(why, privacy: .public)")
            return nil
        }
        guard let host = navigator.view, navigator.settings.readingProgression == .ltr,
              !navigator.settings.verticalText else { return unread("not a left-to-right paginated page") }
        var best: (web: WKWebView, area: CGFloat)?
        func walk(_ v: UIView) {
            if let web = v as? WKWebView {
                let seen = web.convert(web.bounds, to: host).intersection(host.bounds)
                let area = seen.isNull ? 0 : seen.width * seen.height
                if !web.isHidden, web.alpha > 0.01, area > (best?.area ?? 0) { best = (web, area) }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        guard let web = best?.web else { return unread("no web view on screen") }
        guard let file = web.url?.lastPathComponent, !file.isEmpty,
              (named.href.string.components(separatedBy: "#").first ?? "").removingPercentEncoding?
                .split(separator: "/").last.map(String.init) == file else {
            return unread("the web view most on screen holds \(web.url?.lastPathComponent ?? "no file"), not the chapter named")
        }
        guard scrollViewHasItsDocumentsSize(web) else {
            return unread("its scroll view doesn't have \(file)'s length yet (\(Int(web.scrollView.contentSize.width)) wide)")
        }
        let scroll = web.scrollView
        let total = scroll.contentSize.width, view = scroll.bounds.width
        let offset = scroll.contentOffset.x + scroll.adjustedContentInset.left
        guard total > 0, view > 0, total >= view else { return unread("not laid out (content \(total) wide, view \(view))") }
        let first = max(0, min(1, offset / total))
        let last = max(first, min(1, (offset + view) / total))
        return last > first ? Double(first)...Double(last) : nil
    }

    /// `spanOnScreen`, for a leave whose watchdog note couldn't read it (gatefold#346). Unread under
    /// `LaunchOptions.shownPageAtHisPlace`, which stands for a page never read from the screen at all; not under
    /// `shownSpanLate`, whose span goes unread only at the watchdog.
    func spanOnScreenNow(of named: Locator) -> ClosedRange<Double>? {
        LaunchOptions.shownPageAtHisPlace ? nil : spanOnScreen(of: named)
    }

    /// Where the first spread's web view came from (Readium's `firstSpreadWebView`), and for a warm-up's web view whether
    /// its warm page loaded before the spread took it (`WebWarmup.loadedItsPageFirst`): "made_ahead, loaded first"
    /// means the book's first request went to a page process through its start-up that had loaded QuickLook. A web view
    /// handed on from the book before is past both (gatefold#1084).
    var firstSpreadWarmth: String {
        guard let origin = navigator.firstSpreadWebView else { return "unknown" }
        guard origin == .madeAhead else { return origin.rawValue }
        let loaded = Self.webViews(in: navigator.view).contains(where: WebWarmup.loadedItsPageFirst)
        return "\(origin.rawValue), \(loaded ? "loaded first" : "taken before it loaded")"
    }

    /// UI tests: `firstSpreadWarmth`, as `reader.warmPage`, and how long after the book's parse the reader came up, in
    /// ms, as `reader.upAfterParse` (`ReaderModel.upAfterParseMs`).
    func markWarmthForTest() {
        markForTest("reader.warmPage", firstSpreadWarmth)
        // When his first page was ready, on the clock `reader.metalPipeline` reads ("at <s> s after launch"), so a
        // test can say which came first, and by how much.
        markForTest("reader.pageReadyAt", String(format: "%.1f", LaunchClock.sinceLaunch))
        if let ms = weakModel?.upAfterParseMs { markForTest("reader.upAfterParse", "\(ms)") }
    }

    private static func firstWebView(in view: UIView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for sub in view.subviews { if let web = firstWebView(in: sub) { return web } }
        return nil
    }

    // MARK: Keys

    // The reader's own keys (`ReaderKeys`): →, ← and space turn the page whoever inside the reader holds first
    // responder, and give way while he types. Readium's key observers (`wire`) stay for a key the navigator hears
    // first; a second turn while one is under way is the turn gate's to refuse.
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard model.pageTurn != .scroll else { return [] } // a scrolled book's arrows scroll it
        // A panel over the page (Contents, Search, a note) has the keys: the page under it stays put.
        guard !panelOverPage else { return [] }
        return ReaderKeys.commands(firstResponder: ReaderKeys.typingResponder, forward: #selector(keyTurnsForward(_:)), back: #selector(keyTurnsBack(_:)))
    }

    @objc private func keyTurnsForward(_ command: UIKeyCommand) { keyTurn(command, forward: true) }
    @objc private func keyTurnsBack(_ command: UIKeyCommand) { keyTurn(command, forward: false) }

    private func keyTurn(_ command: UIKeyCommand, forward: Bool) {
        let key = command.input == " " ? (command.modifierFlags.contains(.shift) ? "shift-space" : "space") : (forward ? "right arrow" : "left arrow")
        readerLog.notice("key: \(key, privacy: .public) turns \(forward ? "forward" : "back", privacy: .public)")
        _ = turn(forward: forward)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !zoomOver, let tapped = tappedWarmAt {
            zoomOver = true
            readerLog.notice("open: the zoom is over \(self.restMs(since: tapped), privacy: .public) ms after his tap")
            restChanged()
        }
        keepKeys()
        signMayChange()
        traceMarginTouches()
        // Tests only: a standby page comes up under this one this long after the open, on this very page.
        if LaunchOptions.isUITest, let seconds = LaunchOptions.standbyAfter, !standbyScheduled {
            standbyScheduled = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, let here = self.navigator.currentLocation else { return }
                readerLog.notice("UI test: a standby page \(seconds, privacy: .public) s after the open")
                self.prepareStandby(at: here)
            }
        }
    }

    /// Tests only: the margins' touches, watched from the window this page is in (`MarginTouchTrace`).
    private var marginTrace: MarginTouchTrace?

    private func traceMarginTouches() {
        guard LaunchOptions.isUITest, let window = view.window, marginTrace?.view !== window else { return }
        if let old = marginTrace { old.view?.removeGestureRecognizer(old) }
        let trace = MarginTouchTrace(page: navigator.view)
        window.addGestureRecognizer(trace)
        marginTrace = trace
    }

    /// Tests only: how often a standby page has come up under this one, and whether the open's test standby is due.
    private var standbyAppearances = 0
    private var standbyScheduled = false

    /// With nothing holding first responder no key reaches the reader at all (the open on main's Readium pin, probe
    /// run 46346664772), so the host takes it: a view controller's, which costs nothing like a web view's. Anything
    /// that holds it already, the page's web view or a field he types in, keeps it.
    func keepKeys() {
        guard view.window != nil, ReaderKeys.firstResponder() == nil else { return }
        let took = becomeFirstResponder()
        readerLog.notice("keys: nothing held first responder; the reader took it \(took ? "" : "(refused)", privacy: .public)")
    }

    /// Who holds the keys (first responder): the page (its web view), the reader (this host), a field he types in, or
    /// nobody.
    enum KeysHolder: String { case page, reader, typing, none, other }

    func keysHolder() -> KeysHolder {
        if ReaderKeys.typingResponder != nil { return .typing }
        guard let responder = ReaderKeys.firstResponder() else { return .none }
        if responder === self { return .reader }
        if let view = responder as? UIView, let page = navigator.viewIfLoaded, view.isDescendant(of: page) { return .page }
        return .other
    }

    /// Who held the keys as the newest search sheet opened, before its field took them.
    private(set) var keysBeforePanel: KeysHolder?
    /// UI tests: who held the keys as the newest search jump was done (`reader.keysAtArrival`).
    private var keysAtArrivalProbe = ""

    /// A search sheet is about to open over the page: the reader takes the keys first. UIKit gives them back, as the
    /// sheet goes, to whoever held them when it came up, and left with the page's web view they went back to it: the
    /// reader took them as the sheet closed and the page held them again 2 s later, at the jump's end (App run
    /// 46998065253). Taken now, it is the reader they go back to. Called before the sheet is asked for, not from it.
    func panelOpening() {
        keysBeforePanel = keysHolder()
        let took = keysBeforePanel == .reader || becomeFirstResponder()
        readerLog.notice("keys: a search sheet opens; the keys were the \(self.keysBeforePanel?.rawValue ?? "", privacy: .public)'s, the reader \(took ? "holds" : "was refused", privacy: .public) them")
    }

    /// A search sheet closes: the reader takes the keys, which ends his typing in its field, and keeps them until a long
    /// press on the page, which selects words, gives them to the page itself (a tap doesn't: ourostack/swift-toolkit#36). Left to UIKit, the keys went back to the page's web view as
    /// the sheet went, and WebKit's take of them (`becomeFirstResponderForWebView`, then `stopDeferringInputViewUpdates`
    /// waiting on the page's process) fell in main's hold after the tap (tap-to-words probe run 46855618995, at 1053 and
    /// 1280 ms). A view controller's take costs nothing like it. Nothing the page answers needs its web view to hold
    /// them: the arrows and space are the reader's own keys (`ReaderKeys`), and a selection to copy comes from a touch.
    /// Says whether the reader took them.
    func holdKeysThroughClose() -> Bool {
        let took = becomeFirstResponder()
        readerLog.notice("keys: the search sheet closes; the reader \(took ? "holds" : "was refused", privacy: .public) the keys")
        return took
    }

    /// A search jump is done: its veil lifted, or with no veil its page arrived.
    func searchJumpDone() {
        let holder = keysHolder()
        if LaunchOptions.isUITest { keysAtArrivalProbe = holder.rawValue }
        readerLog.notice("keys: the search jump is done; the keys are the \(holder.rawValue, privacy: .public)'s")
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // `size` is the window's; the page's own new size is known only at its next layout.
        guard !closed else { return }
        readyLeaf.drop(.moved)
        if LaunchOptions.isUITest { watchTurnFrames() }
        holdTurnPicture()
        readScrollUnderTurn()
        // A turn that reflowed nothing (the same layout either way) leaves no picture behind.
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.turnPicture = nil }
    }

    /// The read of his scroll's words as the device turned (`readScrollUnderTurn`): the turn's restore waits for it.
    private var scrollUnderTurn: Task<Void, Never>?

    /// gatefold#650: in scroll mode Readium reports where he is only 0.3 s after the page stops, and a flick coasts
    /// for seconds. A turn of the device before that report kept the anchor at the place before his scroll, and the
    /// turn's restore put him back there, the scroll lost (the hunt at 617eeb37: iPad and iPhone, a 3000 pt/s flick
    /// and a turn as it coasted). So with a touch of his not yet reported, the coast stops where it is and the words
    /// at the top of his screen are read now, before the window's new size reaches the page: the script goes to the
    /// page ahead of the resize, so it answers in the layout he scrolled in. The restore puts those words back.
    private func readScrollUnderTurn() {
        scrollUnderTurn = nil
        guard let model = weakModel, model.scrollUnreported, pageShown, !curl.isActive,
              let here = navigator.currentLocation, let web = Self.webViewOnScreen(in: navigator.view) else { return }
        web.scrollView.setContentOffset(web.scrollView.contentOffset, animated: false)
        let href = here.href.string
        let anchors = model.contents.fragments(in: href)
        let answer = ScriptAnswer()
        web.evaluateJavaScript(ReaderJS.install) { _, _ in }
        web.evaluateJavaScript("JSON.stringify([\(ReaderJS.anchor(column: 0, contentsAnchors: anchors)), \(ReaderJS.pageRange)])") { value, _ in
            answer.give(value as? String)
        }
        scrollUnderTurn = Task { @MainActor [weak self] in
            let json = await answer.wait()
            struct Words: Decodable { var highlight: String; var before: String? }
            struct Range: Decodable { var s: Double; var doc: String }
            guard let self, let model = self.weakModel,
                  let pair = json.flatMap({ $0.data(using: .utf8) }).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [Any] }),
                  pair.count == 2, let wordsJSON = pair[0] as? String, let rangeJSON = pair[1] as? String,
                  let words = try? JSONDecoder().decode(Words.self, from: Data(wordsJSON.utf8)),
                  let range = try? JSONDecoder().decode(Range.self, from: Data(rangeJSON.utf8)),
                  ScreenPageGeometry.document(range.doc, isChapter: href) else {
                readerLog.notice("reflow: his scroll as the device turned could not be read; the restore keeps the anchor it had")
                return
            }
            model.takeScrollUnderTurn(here.copy(
                locations: { $0.progression = range.s },
                text: { $0 = Locator.Text(after: nil, before: words.before, highlight: words.highlight) }))
        }
    }

    /// UI tests: which web view shows the page now (`ReaderModel.pageWebViewProbe`), by `webViewNumber`. Its documents
    /// count the chapters it has held, this one included.
    func notePageWebView() {
        guard let model = weakModel, let page = navigator.viewIfLoaded, let web = Self.webViewOnScreen(in: page) else { return }
        let number = webViewNumber(web)
        let file = web.url?.lastPathComponent ?? "none"
        let list = web.backForwardList
        let documents = list.backList.count + (list.currentItem == nil ? 0 : 1)
        model.pageWebViewProbe = "\(file) in web view \(number), documents \(documents)"
        readerLog.notice("UI test: the page is \(model.pageWebViewProbe, privacy: .public)")
    }

    /// UI tests: what the reader's view shows now, copied as the screen last drew it (`drawHierarchy`, no new
    /// render). A web view's own `takeSnapshot` pictures its painted page even while the reader's view is hidden
    /// over it (a restore not yet laid out), so it said the cover page was there while the screen showed paper and
    /// the loading sign; this copy agreed with screenshots of the screen both ways (gatefold#964).
    func screenCopy() -> UIImage {
        let host = navigator.view!
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: host.bounds, format: format).image { _ in
            host.drawHierarchy(in: host.bounds, afterScreenUpdates: false)
        }
    }

    /// The reader's view is hidden by a restore still placing the page: its cover over it, or the view faded out.
    /// The screen shows paper there (and, past a second, the loading sign), whatever the web view has painted.
    var pageHiddenByRestore: Bool { reflowCover != nil || navigator.view.alpha < 0.01 }

    /// The open's reveal, waiting for the restore to show the page it has laid out (`untilPageUncovered`).
    private var uncoverWaiters: [CheckedContinuation<Void, Never>] = []

    /// Returns once no restore hides the reader's view: at once if none does, otherwise when the restore uncovers the
    /// page it has laid out (or the watchdog shows it as it is), the book closes, or the open's cover lifts anyway (its
    /// cap). No timer: each place that uncovers the page says so (`resumeIfUncovered`). Lifted while a restore still
    /// hid the page, the opening cover showed paper and the loading sign until it laid out, then the page (gatefold#964).
    func untilPageUncovered() async {
        guard pageHiddenByRestore, !closed, weakModel?.pageReady == false else { return }
        await withCheckedContinuation { uncoverWaiters.append($0) }
    }

    /// Lets the open's reveal go once the page is no longer hidden (`untilPageUncovered`); `all` lets it go whatever
    /// the page shows (the book closed, or the cover lifted at its cap).
    func resumeIfUncovered(all: Bool = false) {
        // Every way the page is uncovered after a reflow or the unfold comes here: what the page shows may have changed.
        signMayChange()
        guard !uncoverWaiters.isEmpty, all || closed || !pageHiddenByRestore else { return }
        let waiters = uncoverWaiters
        uncoverWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// UI tests: the open's cover has just lifted (`ReaderModel.showPage`): is the page he now sees bare or black, and
    /// was a restore still placing it? Logged as `lift: checked (tests only)` and marked `reader.openLift` ("onto the
    /// page", "onto a bare page", "onto a hidden page", each "of <file>", ", forced" at the cap); copied from the
    /// screen as the cover lifts, never before. Not for a book opened behind the shelf, whose cover lifts where no one
    /// sees it: the screen's copy held the shelf a frame of 102 to 725 ms while he flicked it.
    func checkLiftedPage(forced: Bool, restoring: Bool, hidden: Bool) async {
        if let openedAt = weakModel?.openedAt { markForTest("reader.openLiftAfter", "\(Int(Date().timeIntervalSince(openedAt) * 1000))") }
        let started = CACurrentMediaTime()
        let file = navigator.viewIfLoaded.flatMap { Self.webViewOnScreen(in: $0) }?.url?.lastPathComponent ?? "none"
        let paper = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        guard let signature = await PageSignature.of(screenCopy()) else {
            readerLog.notice("lift: checked (tests only), \(file, privacy: .public): no signature")
            markForTest("reader.openLift", "unchecked\(forced ? ", forced" : "")")
            return
        }
        // Hidden first: a page a restore still hides is bare too.
        let onto = hidden ? "onto a hidden page" : signature.isBare(paper: paper) ? "onto a bare page" : "onto the page"
        markForTest("reader.openLift", "\(onto) of \(file)\(forced ? ", forced" : "")")
        let ms = Int(((CACurrentMediaTime() - started) * 1000).rounded())
        readerLog.notice("lift: checked (tests only), \(file, privacy: .public)\(forced ? " (forced)" : "", privacy: .public): bare=\(signature.isBare(paper: paper), privacy: .public) black=\(signature.isBlack(paper: paper), privacy: .public) restoring=\(restoring, privacy: .public) hidden=\(hidden, privacy: .public), in \(ms, privacy: .public) ms")
    }

    nonisolated(unsafe) private static var webViewNumberKey: UInt8 = 0
    private static var webViewsSeen = 0

    /// UI tests: `web`'s number, given as it is first seen on the page or laid out beside it (`lookAtLoads`), by a tag it
    /// carries, never by its address, which a new web view can take over from a freed one. How many have been seen so
    /// far is `reader.webViewsSeen`: a web view numbered above it when he asked was made after he asked.
    private func webViewNumber(_ web: WKWebView) -> Int {
        if let seen = objc_getAssociatedObject(web, &Self.webViewNumberKey) as? Int { return seen }
        Self.webViewsSeen += 1
        objc_setAssociatedObject(web, &Self.webViewNumberKey, Self.webViewsSeen, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        markForTest("reader.webViewsSeen", "\(Self.webViewsSeen)")
        return Self.webViewsSeen
    }

    /// The web view on screen: the one most of the page's bounds show (Readium keeps its neighbours loaded beside it).
    private static func webViewOnScreen(in page: UIView) -> WKWebView? {
        var best: (web: WKWebView, area: CGFloat)?
        func walk(_ view: UIView) {
            if let web = view as? WKWebView, web.window != nil, !web.isHidden {
                let shown = web.convert(web.bounds, to: page).intersection(page.bounds)
                let area = shown.isNull ? 0 : shown.width * shown.height
                if area > (best?.area ?? 0) { best = (web, area) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(page)
        return best?.web
    }

    /// The page as it was before the device turned, whole, for the turn's reflow to cover the page with until the
    /// new layout is placed (gatefold#537). Taken before the window changes size: a picture taken once it has shows
    /// the old layout clipped to the new window, and stretched to it, a squeezed frame.
    private var turnPicture: (view: UIView, size: CGSize)?

    private func holdTurnPicture() {
        turnPicture = nil
        // A device opening or shutting (its hinge just moved) brings the unfold's or the fold's own pictures; a turn
        // mid-curl keeps the curl's own handling (gatefold#534); a page not shown has nothing to picture. A Duo turned
        // on its side moves no hinge: its page is pictured whole, as an iPad's is, never cut off at the new size
        // (gatefold#648: a clipped column, a grey band and text cut off on the right in each turn).
        // Under the reopen picture the page can't be seen, and a picture of it waits on the render server inside the
        // turn's layout, holding the turn's first frame (gatefold#1018).
        guard weakModel?.hingeMovedLately == false, weakModel?.reopenPicture == nil, pageShown, !curl.isActive,
              reflowCover == nil, settlePicture == nil,
              let page = navigator.viewIfLoaded, page.window != nil, page.alpha > 0.5,
              let picture = page.snapshotView(afterScreenUpdates: false) else { return }
        turnPicture = (picture, page.bounds.size)
    }

    /// The turn's picture over the theme's paper, filling the page: the old page at its own proportions, all of it,
    /// centred, kept so as the page's frame moves to the new size.
    private func takeTurnCover(frame: CGRect) -> (cover: UIView, picture: UIView)? {
        guard let (picture, size) = turnPicture else { return nil }
        turnPicture = nil
        let cover = WholePictureCover(picture: picture, size: size, frame: frame)
        cover.backgroundColor = weakModel?.theme.uiBackground ?? .systemBackground
        return (cover, picture)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size != lastSize, size.width > 0 else { return }
        // A new size lays the spreads out again, at the same place, which Readium reports no move for.
        lookSoon()
        readerLog.notice("host size \(size.width, privacy: .public)x\(size.height, privacy: .public)")
        let first = lastSize == .zero
        lastSize = size
        if first { pageLaidFor = size }
        if !first { beginReflow(model.consumeReflowReason() ?? .resize) }
    }

    // MARK: Preferences

    func apply(_ preferences: EPUBPreferences, columns: Int, reflow: Bool) {
        // A closed reader's page is retired: new preferences would only load pages nobody sees (#109).
        guard !closed else { return }
        readyLeaf.drop(.moved)
        // One page becoming two is the unfold: the right page swings open once it has laid out.
        // A turned iPad fades to its spread (gatefold#537): the leaf is the unfold's, on a device that opens.
        // Only the book opening from its cover lifts it, on a page of pages (`PostureLeaf`): half open to flat, or
        // any change in scroll mode, re-lays out in place. A leaf there stood frozen over the page (Ari, 2026-11-27).
        unfolding = reflow && self.columns == 1 && columns == 2 && weakModel?.postureLeaf == .unfold
        let newColumns = self.columns != columns
        self.columns = columns
        self.preferences = preferences
        // A page laid out in the old type would be the wrong page, and its counts the wrong counts.
        dropStandby()
        stopCounting()
        if reflow { beginReflow(model.consumeReflowReason() ?? .typography) }
        if LaunchOptions.lateColumns, reflow, newColumns {
            lateColumns = preferences
        } else {
            lateColumns = nil
            navigator.submitPreferences(preferences)
        }
        // New preferences can lay the spreads out again at the same place, which Readium reports no move for.
        lookSoon()
        if reflow { settleReflowSoon() }
        Task {
            _ = await Self.onSpread { () async throws -> Void? in
                let navigator = self.navigator // the one on screen now, on each try
                guard self.columns == columns else { return nil } // a newer apply owns the columns now
                if columns == 1 { _ = try await navigator.answer(ReaderJS.removeVerso) }
                _ = try await navigator.answer(ReaderJS.setColumns(columns))
                return ()
            }
            // The reader can close while the columns are set (App run 43774388606 crashed on `model` here).
            if reflow, weakModel?.pageReady == true {
                try? await Task.sleep(for: .seconds(1))
                await logTypography()
            }
        }
    }

    /// Tests only (`LaunchOptions.lateColumns`): preferences with a new column count, held until the restore has finished.
    private var lateColumns: EPUBPreferences?
    private func releaseLateColumns() {
        guard let held = lateColumns else { return }
        lateColumns = nil
        guard LaunchOptions.captureWhileColumnsLate else {
            readerLog.notice("reflow: the new columns reach Readium after the restore has finished (GatefoldLateColumns)")
            navigator.submitPreferences(held)
            lookSoon()
            return
        }
        // `GatefoldCaptureWhileColumnsLate`: his place is taken from the page while the columns are on their way.
        let navigator = navigator
        Task { [weak self] in
            readerLog.notice("reflow: his place taken while the new columns are on their way (GatefoldCaptureWhileColumnsLate)")
            await self?.weakModel?.captureAnchor()
            try? await Task.sleep(for: .seconds(3))
            readerLog.notice("reflow: the new columns reach Readium 3 s after the restore let them go (GatefoldCaptureWhileColumnsLate)")
            navigator.submitPreferences(held)
            self?.lookSoon()
        }
    }

    // MARK: Reflow and the reading anchor

    /// A new look (a font, the text's size, its spacing, the margins) began a reflow that hasn't settled yet. Kept
    /// apart from the keeper's reason, which the next reflow's replaces: on CI's iPad a bigger text size began a
    /// second reflow, named a rotation, before the first had settled, and its restore left his words 23 to 152 words
    /// down the page (FineTunePlaceUITests, App run 45062330388).
    private var newLookUnsettled = false

    private func beginReflow(_ reason: ReflowReason) {
        readerLog.notice("reflow begins: \(LogText.reason(reason), privacy: .public)")
        reflowBeganAt = .now
        if reason == .typography { newLookUnsettled = true }
        if LaunchOptions.stallReflow == false, LaunchOptions.slowRestorePage, slowRestoreDeadline == nil, model.hisMoves > 0 {
            slowRestoreDeadline = .now + .seconds(120)
            readerLog.notice("reflow: its page answers only in 120 s, for the test (GatefoldSlowRestorePage)")
        }
        // A late correction's picture is the spread he was reading (the page beneath may be half moved):
        // it becomes the reflow's cover.
        if let picture = settlePicture {
            settlePicture = nil
            if reflowCover == nil { reflowCover = picture } else { picture.removeFromSuperview() }
        }
        dropStandby()
        stopCounting()
        // A turn of his that has let go and not landed counts as made: its landing is that turn, and the restore
        // puts back its page, never the one before it (gatefold#534).
        model.keeper.reflowWillBegin(reason, move: model.reflowMove())
        model.reflowDidBegin()
        if !curl.isActive {
            let page = navigator.view!
            if reflowCover == nil, let container = page.superview, let turned = takeTurnCover(frame: page.frame) {
                // The device turned: its whole page from before the turn, never one clipped or stretched to the new size.
                // Placed outside the turn's animation, so it never shrinks into place from the old size, cut off.
                UIView.performWithoutAnimation {
                    container.insertSubview(turned.cover, aboveSubview: page)
                    turned.cover.layoutIfNeeded()
                }
                reflowCover = turned.cover
                notePicture(turned.cover, of: turned.picture)
                readerLog.notice("reflow: covered by the page from before the turn")
            } else if reflowCover == nil, unfolding, let container = page.superview, let held = heldCover(frame: page.frame) {
                // The unfold, with the picture held as the hinge moved: it covers the reflow now, as it would once
                // the spread lands, with no new picture. A live one (`snapshotView`) waits on the render server,
                // the longest hold of the first unfold (1881 ms in run 46287012495).
                container.insertSubview(held, aboveSubview: page)
                reflowCover = held
                readerLog.notice("reflow: the unfold covered by the picture held as the hinge moved")
            } else if reflowCover == nil, page.alpha > 0.5, weakModel?.reopenPicture == nil, let container = page.superview,
               let cover = page.snapshotView(afterScreenUpdates: false) {
                // Not under the reopen picture, which covers the reflow itself: the snapshot waits on the render server
                // inside the turn's layout (main's samples in two of four turns in probe run 47446033237), and the screen
                // keeps the upright page until that layout is done (gatefold#1018).
                cover.frame = page.frame
                cover.isUserInteractionEnabled = false
                container.insertSubview(cover, aboveSubview: page)
                reflowCover = cover
                notePicture(cover, of: cover)
            } else if reflowCover == nil, let container = page.superview, let held = heldCover(frame: page.frame) {
                // The old page's view is gone (the app changed screens): the picture held as the hinge moved stands in.
                container.insertSubview(held, aboveSubview: page)
                reflowCover = held
            }
            if reflowCover != nil {
                page.alpha = 0
            } else {
                UIView.animate(withDuration: 0.12) { page.alpha = 0 }
            }
            // The unfold plays on a page he can see: behind the opening cover (a relaunch turning on its
            // side as it opens) a rising leaf only showed through the cover as it faded (#59).
            // An unfold that begins covered stays a plain reflow even if the cover lifts before it lands:
            // a swing then would play on a still picture of the old page.
            if unfolding, !pageShown { unfolding = false }
            if unfolding { liftLeaf() }
        }
        settleReflowSoon()
    }

    // MARK: UI tests: what a turn of the device shows (gatefold#537)

    /// The size of the layout the page shows: its size when it last settled. A picture of the page taken
    /// before its new layout is placed shows this layout, whatever size its view is given.
    private var pageLaidFor: CGSize = .zero
    /// Covers that are pictures of the page: the cover, the view showing the picture, and the layout it shows.
    private var pictures: [ObjectIdentifier: (picture: UIView, shows: CGSize)] = [:]
    private var turnWatch: TurnFrameWatch?

    private func notePicture(_ cover: UIView, of picture: UIView) {
        guard LaunchOptions.isUITest, pageLaidFor != .zero else { return }
        pictures = pictures.filter { $0.value.picture.window != nil }
        pictures[ObjectIdentifier(cover)] = (picture, pageLaidFor)
    }

    /// Watches every display frame from a turn of the device until its reflow is shown, the page whole and
    /// nothing over it, and counts the frames that showed anything but a whole page (`reader.turnFrames`).
    private func watchTurnFrames() {
        turnWatch?.stop()
        let began = reflowGeneration
        let watchdog = weakModel?.shownUnsettledProbe ?? 0
        weakModel?.turnFramesProbe = "watching"
        let watch = TurnFrameWatch { [weak self] in
            guard let self, !self.closed else { return nil }
            let shown = self.navigator.view.layer.presentation()?.opacity ?? self.navigator.view.layer.opacity
            if self.reflowGeneration > began, self.settledGeneration == self.reflowGeneration, self.reflowCover == nil,
               self.leaf == nil, shown >= 0.99, self.weakModel?.foldLeafUp != true { return nil }
            // The 12 s watchdog shows the page as it is on purpose (a reflow that never settles): not this watch's to judge.
            return self.brokenNow(watchdogShown: (self.weakModel?.shownUnsettledProbe ?? 0) > watchdog)
        } ended: { [weak self] frames, broken, why in
            let verdict = "\(broken) broken of \(frames)" + (why.isEmpty ? "" : " (\(why.sorted().joined(separator: ", ")))")
            readerLog.notice("turn frames: \(verdict, privacy: .public)")
            self?.weakModel?.turnFramesProbe = verdict
            self?.turnWatch = nil
        }
        turnWatch = watch
        watch.start()
    }

    /// What this frame shows over the page that isn't a whole page; empty when it is whole.
    private func brokenNow(watchdogShown: Bool) -> [String] {
        var why: [String] = []
        func visible(_ v: UIView) -> Bool {
            v.window != nil && !v.isHidden && (v.layer.presentation()?.opacity ?? v.layer.opacity) > 0.01
        }
        // Where a view is this frame, and the page it is judged against, in one space: the presentation layers
        // (mid-turn the page's bounds are on their way to the new size), or, for a view not yet drawn once and so
        // without one, the views themselves.
        func onScreen(_ v: UIView) -> (rect: CGRect, page: CGRect) {
            guard let layer = v.layer.presentation(), let page = view.layer.presentation() else {
                return (v.convert(v.bounds, to: view), view.bounds)
            }
            return (layer.convert(layer.bounds, to: page), page.bounds)
        }
        if let leaf, visible(leaf.view) { why.append("leaf") }
        if weakModel?.foldLeafUp == true { why.append("fold leaf") }
        var covered = false, hidden = false
        for cover in [reflowCover, settlePicture].compactMap({ $0 }) where visible(cover) {
            let (frame, page) = onScreen(cover)
            if frame.contains(page.insetBy(dx: 1, dy: 1)) {
                covered = true
                if (cover.layer.presentation()?.opacity ?? cover.layer.opacity) >= 0.99 { hidden = true }
            } else { why.append("cover short of the page") }
            guard let (picture, shows) = pictures[ObjectIdentifier(cover)], shows.width > 0, shows.height > 0 else { continue }
            let (shown, under) = onScreen(picture)
            if abs(shown.width / shows.width - shown.height / shows.height) > 0.01 { why.append("picture squeezed") }
            if !under.insetBy(dx: -1, dy: -1).contains(shown) { why.append("picture cut off") }
            if !why.isEmpty {
                readerLog.notice("turn frames: cover \(String(describing: frame), privacy: .public) on \(String(describing: page), privacy: .public), picture \(String(describing: shown), privacy: .public) on \(String(describing: under), privacy: .public) of \(String(describing: shows), privacy: .public)")
            }
        }
        // The page part way through a fade with no whole, opaque picture over it: the new layout ghosted through the
        // old page's picture fading over it, two layouts at once (the hunt at 617eeb37, gatefold#648 and #649), or a
        // ghost of the page on bare paper. Faded out under an opaque picture, it can't be seen.
        let pageOpacity = navigator.view.layer.presentation()?.opacity ?? navigator.view.layer.opacity
        if pageOpacity > 0.01, pageOpacity < 0.99, !hidden, !watchdogShown { why.append("page fading") }
        // The page itself, mid-layout, with nothing whole over it.
        if !covered, !watchdogShown, visible(navigator.view), settledGeneration != reflowGeneration, !curl.isActive {
            why.append("page mid-layout")
        }
        return why
    }

    /// The page is on screen for him: no opening cover or reopen picture over it.
    private var pageShown: Bool {
        guard let model = weakModel else { return false }
        return model.pageReady && model.reopenPicture == nil
    }

    /// The leaf that starts rising from the spine at the bell, while the spread lays out behind.
    private var leaf: (view: UIView, shade: CAGradientLayer, lift: UIViewPropertyAnimator, through: CALayer?)?

    /// The unfold starts at the bell: the right leaf rises slowly from the spine, edge-on at first, so
    /// the reader sees the book opening while the spread is laid out, not a page standing still.
    /// `swingOpen` gives it the real page and lays it flat from wherever it has got to.
    private func liftLeaf() {
        guard leaf == nil, !(weakModel?.reduceMotion ?? true), let container = navigator.view.superview else { return }
        let frame = navigator.view.frame
        let spine = spineOffset(in: frame)
        let view = UIView(frame: CGRect(x: frame.minX + spine, y: frame.minY, width: frame.width - spine, height: frame.height))
        view.backgroundColor = weakModel?.theme.uiBackground ?? .systemBackground
        view.isUserInteractionEnabled = false
        let dark = weakModel?.theme.palette.isDark ?? false
        // Until the new page is on it, the leaf is the back of a printed page, as in the riffle: the old
        // page's words showing through faintly, mirrored about the spine (where the leaf lay closed).
        let through = showThrough(size: view.bounds.size, spine: frame.minX + spine, page: frame, dark: dark)
        if let through { view.layer.addSublayer(through) }
        let shade = Self.leafShade(bounds: view.bounds, dark: dark)
        view.layer.addSublayer(shade)
        view.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
        view.layer.position = CGPoint(x: frame.minX + spine, y: frame.midY)
        view.layer.transform = Self.leafAngle(-.pi * 0.495, width: frame.width)
        container.insertSubview(view, aboveSubview: reflowCover ?? navigator.view)
        // A long ease-out: it is still moving, if slowly, whenever the spread is ready.
        let lift = UIViewPropertyAnimator(duration: 2.6, controlPoint1: CGPoint(x: 0.2, y: 0.6), controlPoint2: CGPoint(x: 0.35, y: 1))
        lift.addAnimations { view.layer.transform = Self.leafAngle(-.pi * 0.30, width: frame.width) }
        // Run to its end only when nothing swung it open or took it away first (both stop it without
        // finishing): from here the leaf stands still over the old page, the stuck curl of gatefold#302.
        lift.addCompletion { [weak self, weak view] position in
            guard position == .end, let self, let view, self.leaf?.view === view else { return }
            self.leafStands(view)
        }
        lift.startAnimation()
        leaf = (view, shade, lift, through)
        weakModel?.postureLeavesProbe += 1
        readerLog.notice("unfold: the leaf starts to lift at the bell (old words through it \(through != nil, privacy: .public))")
    }

    /// The old page's words, mirrored about the spine and faint, as a page's back shows its front's
    /// print; nil without a fresh picture of the old page.
    private func showThrough(size: CGSize, spine: CGFloat, page: CGRect, dark: Bool) -> CALayer? {
        guard let model = weakModel, let picture = model.heldPicture,
              UnfoldCover.choose(held: model.heldPage, liveAvailable: false, book: model.bookID, now: Date()) == .held else { return nil }
        let layer = CALayer()
        layer.frame = CGRect(origin: .zero, size: size)
        layer.masksToBounds = true
        layer.backgroundColor = UIColor(model.theme.text).withAlphaComponent(dark ? 0.05 : 0.10).cgColor
        let words = CALayer()
        // Where the picture sat over the closed book, seen from the leaf's side: the strip left of the
        // spine, flipped so the spine stays the spine.
        let held = UnfoldCover.heldFrame(picture: picture.size, in: page)
        words.frame = CGRect(x: held.minX - (spine - size.width), y: held.minY - page.minY, width: held.width, height: held.height)
        words.contents = picture.cgImage
        words.contentsScale = picture.scale
        words.contentsGravity = .resize
        words.opacity = dark ? 0.28 : 0.15
        layer.addSublayer(words)
        layer.sublayerTransform = CATransform3DMakeAffineTransform(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0))
        return layer
    }

    /// The risen leaf stands still waiting on its spread (gatefold#302). UI tests count the display frames it
    /// stands, until it swings open or is taken away; nothing ticks outside them.
    private func leafStands(_ view: UIView) {
        readerLog.notice("unfold: the leaf has risen and stands, the spread not laid out yet")
        guard LaunchOptions.isUITest else { return }
        let watch = LeafWatch { [weak self, weak view] in
            guard let self, let view, self.leaf?.view === view else { return false }
            return true
        } frame: { [weak self] in
            self?.weakModel?.leafStoodFramesProbe += 1
        } ended: { frames in
            readerLog.notice("unfold: the leaf stood \(frames, privacy: .public) frames before it swung open or went")
        }
        watch.start()
    }

    private func dropLeaf() {
        guard let leaf else { return }
        leaf.lift.stopAnimation(true)
        leaf.view.removeFromSuperview()
        self.leaf = nil
    }

    private func spineOffset(in frame: CGRect) -> CGFloat {
        guard let model = weakModel, let gutter = model.layout.gutter else { return frame.width / 2 }
        return min(frame.width, max(0, gutter.midX - model.layout.pageFrame.minX))
    }

    private static func leafAngle(_ angle: CGFloat, width: CGFloat) -> CATransform3D {
        var t = CATransform3DIdentity
        t.m34 = -1 / max(600, width * 1.2)
        return CATransform3DRotate(t, angle, 0, 1, 0)
    }

    /// The leaf's shade: deepest at the spine while it stands up, gone once it lies flat.
    private static func leafShade(bounds: CGRect, dark: Bool) -> CAGradientLayer {
        let shade = CAGradientLayer()
        shade.frame = bounds
        shade.startPoint = CGPoint(x: 0, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 0.5)
        shade.colors = [UIColor.black.withAlphaComponent(dark ? 0.55 : 0.30).cgColor, UIColor.black.withAlphaComponent(dark ? 0.25 : 0.08).cgColor]
        return shade
    }

    private func settleReflowSoon() {
        reflowTask?.cancel()
        reflowGeneration += 1
        let generation = reflowGeneration
        reflowTask = Task { [weak self] in
            await self?.untilThePageTakesItsSize(generation: generation)
            guard !Task.isCancelled, let self, self.weakModel != nil else { return }
            await self.restoreAnchor(generation: generation)
            if generation == self.reflowGeneration {
                self.settledGeneration = generation; self.reflowRetries = 0
                self.releaseLateColumns()
                // The page here answered: a later miss at this place may build it again (`SilentPageRebuilds`).
                if let place = self.hisPlace() { self.silentRebuilds.settled(at: Self.placeKey(place)) }
            }
        }
        // Begun before the book's web view had loaded (a spread opened cold): its first script can wait
        // forever, and counting waits on the reflow. Once the web view has loaded, give it a second to
        // settle by itself, then start it again (build 18 waited out the 12 s below: a fresh open on
        // the iPad's side counted from 11 s after the page showed).
        if Self.firstWebView(in: navigator.view).map({ $0.isLoading }) ?? true {
            Task { @MainActor [weak self] in
                @MainActor func stalled() -> Bool {
                    guard let self else { return false }
                    // Stalled is its first script never coming back; a restore past that is only slow.
                    // Counting waits on the keeper's reflow: once that's over, nothing is stalled.
                    return generation == self.reflowGeneration && self.settledGeneration != generation
                        && self.firstScriptBack < generation && self.weakModel?.keeper.reflowing != nil
                }
                let deadline = ContinuousClock.now + .seconds(10)
                var loaded = false
                while ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard stalled(), let self else { return }
                    if let web = Self.firstWebView(in: self.navigator.view), !web.isLoading { loaded = true; break }
                }
                // Still loading after 10 s: the 12 s watchdog's business, not this.
                guard loaded else { return }
                try? await Task.sleep(for: .seconds(1))
                guard stalled(), let self, self.reflowRetries < 3 else { return }
                self.reflowRetries += 1
                readerLog.notice("reflow: begun before the page loaded, its first script still out a second after the load; starting it again (\(self.reflowRetries, privacy: .public)) at \(self.weakModel.map { Date().timeIntervalSince($0.openedAt) } ?? -1, privacy: .public) s")
                self.settleReflowSoon()
            }
        }
        // A reflow that begins before the book's web view has loaded (a spread opened straight onto a
        // place, cold) can wait forever on its first script; the page then stays covered. If this one
        // hasn't settled well past its own budgets (3 s to lay out, 4 s to jump), start it again: the stalled one is no longer current and
        // gives way as soon as it wakes.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            // A restore placing his words on the left page is not stalled: it is measuring, within its
            // own read budget. Starting it again threw that work away and began it once more (CI's cold
            // iPad: three restarts, a 91 s open, and a place job run out of time).
            var waited = false
            while let self, self.placingGeneration == generation, generation == self.reflowGeneration {
                waited = true
                try? await Task.sleep(for: .milliseconds(200))
            }
            // A placing it waited on ends with a few steps left before the restore is settled (the picture
            // over the page fades, the columns are looked at): judged at once, a restore that had just put
            // him back on his words was started again. Those steps get 3 s; past that, it is stalled.
            if waited { try? await Task.sleep(for: .seconds(3)) }
            guard let self, generation == self.reflowGeneration, self.settledGeneration != generation,
                  self.weakModel != nil else { return }
            if LaunchOptions.stallReflow, LaunchOptions.holdReflowWatchdog {
                readerLog.notice("reflow: no settle after 12 s; the page stays covered for the test (GatefoldHoldReflowWatchdog)")
                return
            }
            // Twelve seconds is already too long to look at a picture of the old page: show the page as
            // it is now, then try the settle again behind nothing. A page still loading isn't shown:
            // that would be a blank page and a spinner.
            await self.waitWhileLoading()
            guard generation == self.reflowGeneration, self.settledGeneration != generation else { return }
            // He moved while it hung: no restore of the old place to start again.
            if let model = self.weakModel, model.keeper.reflowing != nil, !model.keeper.restoreMayMove(move: model.hisMoves) {
                self.giveWayIfHeMoved(generation: generation)
                return
            }
            self.uncoverUnsettled()
            guard self.reflowRetries < 3 else { return }
            self.reflowRetries += 1
            readerLog.notice("reflow: no settle after 12 s; starting it again (\(self.reflowRetries, privacy: .public))")
            PageMute.arm(self.navigator) { [weak self] in self?.markForTest("reader.pageMute", $0) }
            self.settleReflowSoon()
        }
    }
    /// How long a reflow's script waits for the page's reply before the page is judged to have stopped answering
    /// (`replies`). A script's reply takes about 50 ms; one sent to a spread still loading waits for its load, which is
    /// the watchdog's to judge, not this. Shorter than the 12 s watchdog, so a page that stopped answering is built again
    /// before the watchdog starts its reflow again on it.
    static let replyLimit: Duration = .seconds(10)

    /// The deadline on the page's reply to a reflow's script: armed as one is sent (`reflowScript`), cancelled by its
    /// reply, on the reader's deadline clock. Missed, the page has stopped answering, and it is built again
    /// (gatefold#1037: main's iPad waited 7 minutes on a restarted reflow's first script, which never came back).
    private lazy var replies = ReplyDeadline(clock: deadlines, limit: Self.replyLimit) { [weak self] generation in
        Task { @MainActor [weak self] in self?.pageStoppedAnswering(generation: generation) }
    }

    /// A reflow's script, under the page's reply deadline (`replies`): one that comes back, with an answer or saying its
    /// spread was replaced, is a reply.
    private func reflowScript(_ script: String, on navigator: EPUBNavigatorViewController, generation: Int) async throws -> Any? {
        replies.sent(generation)
        defer { replies.answered(generation) }
        return try await navigator.answer(script)
    }

    /// A reflow's script had no reply within `replyLimit`: the page has stopped answering, as one whose web content
    /// process was suspended does, and every wait on it waits for good. It is built again, unless the reflow is over or
    /// the page is still loading its chapter (a load the watchdog waits out).
    private func pageStoppedAnswering(generation: Int) {
        guard generation == reflowGeneration, settledGeneration != generation, !closed, let place = hisPlace() else { return }
        if Self.firstWebView(in: navigator.view)?.isLoading ?? false {
            readerLog.notice("reflow: no reply to its script in \(String(describing: Self.replyLimit), privacy: .public), on a page still loading; the watchdog waits on it")
            return
        }
        // A recovery in the standby slot is replacing the page already: the rebuild waits for it, its allowance unspent.
        guard rebuildSlot.due(.noReply, page: frontPage, slotHeld: recoverySlotHeld) else {
            readerLog.notice("reflow: no reply to its script in \(String(describing: Self.replyLimit), privacy: .public); a recovery holds the standby slot, and the page is built again once it lets go, if still needed")
            return
        }
        // Once per place: a page only slow misses again on the page built for it, and is left to the watchdog.
        guard silentRebuilds.mayRebuild(at: Self.placeKey(place)) else {
            readerLog.notice("reflow: no reply to its script in \(String(describing: Self.replyLimit), privacy: .public) again at a place already built again (\(self.silentRebuilds.refused, privacy: .public) refused); the watchdog goes on")
            // Counts only: a miss refused a rebuild, and how many have been.
            GatefoldTelemetry.shared.capture("gatefold_silent_page", properties: [
                "cause": .string(PageRebuild.noReply.rawValue), "rebuilt": .bool(false), "refused": .int(silentRebuilds.refused),
                "restarts": .int(reflowRetries),
            ])
            return
        }
        readerLog.notice("reflow: no reply to its script in \(String(describing: Self.replyLimit), privacy: .public) (\(self.reflowRetries, privacy: .public) restarts); the page stopped answering")
        rebuildPage(.noReply, at: place)
    }

    /// The places the page was built again at for a missed reply (`SilentPageRebuilds`): once each, until a reflow there
    /// settles. A page whose process ended is built again whatever they say: that end is a fact, not a timeout.
    private var silentRebuilds = SilentPageRebuilds()

    /// A rebuild waiting for a recovery to let go of the standby slot (`RebuildSlot`, gatefold#829), by the number of
    /// the page it is for (`frontPage`).
    private var rebuildSlot = RebuildSlot<Int>()
    /// The page in front's number: one more with each swap, so a page is never taken for the one it replaced.
    private var frontPage = 0

    /// A recovery of the page holds the standby slot: a jump's reload, a chapter that never placed being reloaded, Try
    /// again, or a stalled load's fresh page. A rebuild never takes the slot from one.
    private var recoverySlotHeld: Bool {
        reloadJumping || neverPlacedReloading || tryingAgain || stallStandby != nil || recoverySlotHeldForTest
    }

    /// A recovery may have let go of the standby slot: a rebuild it held is followed up once the step that let go has
    /// run its course (its swap, or its drop).
    private func slotMayBeFree() {
        guard rebuildSlot.isHolding, !recoverySlotHeld else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.closed, !self.recoverySlotHeld else { return }
            self.follow(self.rebuildSlot.freed(front: self.frontPage))
        }
    }

    /// Does what a held or lost rebuild is owed (`RebuildSlot.Next`).
    private func follow(_ next: RebuildSlot<Int>.Next) {
        switch next {
        case .none: return
        case .rebuild(.processEnded):
            if let place = hisPlace() { rebuildPage(.processEnded, at: place) }
        case .rebuild(.noReply):
            pageStoppedAnswering(generation: reflowGeneration)
        case .probe:
            // The page in front is asked under the reply deadline: a reply ends it, and silence builds it again.
            let generation = reflowGeneration, navigator = navigator
            guard settledGeneration != generation, !closed else { return }
            readerLog.notice("reflow: the page in front is asked whether it answers, after a rebuild it was owed")
            Task { @MainActor [weak self] in
                _ = try? await self?.reflowScript(ReaderJS.columnsLaidOut, on: navigator, generation: generation)
            }
        }
    }

    /// A place, as `SilentPageRebuilds` tells places apart.
    private static func placeKey(_ place: Locator) -> String {
        "\(place.href.string)@\(place.locations.progression ?? -1)"
    }

    /// His place: his anchor's, or the page's own when he has none.
    private func hisPlace() -> Locator? {
        guard let model = weakModel, !model.isClosed else { return nil }
        return model.keeper.anchor.flatMap { model.locator(for: $0) } ?? navigator.currentLocation
    }

    /// Why the page is built again (`rebuildPage`): a reflow's script had no reply in time (`replies`), or WebKit ended
    /// the page's web content process (`SpreadLoadEvent.terminated`).
    typealias PageRebuild = PageRebuildCause

    /// Builds the page again at his place: a fresh navigator, swapped in once it has loaded (`prepareStandby`,
    /// `promote`), as a reload of a chapter that never placed is. The page it replaces leaves the reader with the swap, and
    /// a reflow under way ends with the page it was laying out, as a landing's swap ends one
    /// (`ReaderModel.endReflowForSwap`). One at a time; `rebuildingAt` says where while it runs.
    private func rebuildPage(_ cause: PageRebuild, at place: Locator) {
        guard rebuildingAt == nil, !closed else { return }
        guard rebuildSlot.due(cause, page: frontPage, slotHeld: recoverySlotHeld) else {
            readerLog.notice("page: to be built again (\(cause.rawValue, privacy: .public)) once the recovery holding the standby slot lets go")
            return
        }
        replies.cancel()
        let old = navigator, page = frontPage
        prepareStandby(at: place)
        guard standby?.locator == place else {
            readerLog.notice("page: couldn't be built again (\(cause.rawValue, privacy: .public)): no page could be made")
            return
        }
        rebuildingAt = place
        pageRebuilds += 1
        readerLog.notice("page: built again (\(cause.rawValue, privacy: .public)) at \(Self.fileName(place.href.string), privacy: .public) @\(place.locations.progression ?? -1, privacy: .public)")
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Still wanted while the old page is the one in front: a page that answered after all and settled its reflow
            // meanwhile is kept, but a page whose process ended never comes back.
            let wanted = { [weak self] in
                guard let self else { return false }
                return !self.closed && self.navigator === old && (cause == .processEnded || self.settledGeneration != self.reflowGeneration)
            }
            let promotion = await self.promote(for: place, within: self.reloadLimit, stillWanted: wanted)
            self.rebuildingAt = nil
            // Counts only: why the page was built again, whether it was swapped in, and the reflow's restarts by then.
            GatefoldTelemetry.shared.capture("gatefold_silent_page", properties: [
                "cause": .string(cause.rawValue), "rebuilt": .bool(promotion == .swapped), "restarts": .int(self.reflowRetries),
            ])
            guard promotion == .swapped else {
                readerLog.notice("page: the page built again (\(cause.rawValue, privacy: .public)) was not swapped in (\(String(describing: promotion), privacy: .public))")
                // Another's page took the slot: none was built, so the place gets its rebuild back, and what the page is
                // still owed waits for a recovery holding the slot, or comes now.
                if promotion == .notInSlot {
                    let lost = self.rebuildSlot.lost(cause, page: page, slotHeld: self.recoverySlotHeld, front: self.frontPage)
                    if lost.giveBack { self.silentRebuilds.settled(at: Self.placeKey(place)) }
                    self.follow(lost.next)
                    return
                }
                if self.standby?.locator == place { self.dropStandby() }
                return
            }
            readerLog.notice("page: the page built again (\(cause.rawValue, privacy: .public)) was swapped in")
            // The model ends its reflow, and the page's with it; with no reflow under way there is only the page's to end.
            if self.weakModel?.pageRebuiltDuringReflow() != true { self.endReflowForSwap() }
        }
    }

    /// Waits until the page's web view has taken the new layout's size, and its script sees that size, twice running
    /// a beat apart: from then on a read of the page is of the new layout. A fixed 550 ms stood here, and the page was
    /// laid out by its end every time it was measured (a turn of the iPad: its words read 5 ms after it), so the old
    /// page's picture stood over a finished page for most of it. A page that never agrees is read after those 550 ms,
    /// as before.
    private func untilThePageTakesItsSize(generation: Int) async {
        let cap = ContinuousClock.now + .milliseconds(550)
        var agreed = 0
        while ContinuousClock.now < cap, !Task.isCancelled, generation == reflowGeneration {
            try? await Task.sleep(for: .milliseconds(40))
            agreed = await pageHasItsSize(generation: generation) ? agreed + 1 : 0
            if agreed == 2 {
                reflowStage("the page took its size", generation: generation)
                return
            }
        }
        reflowStage("waited 550 ms for the page to take its size", generation: generation)
    }

    /// The page's web view is the page's width, not loading, and its script's viewport is that width, in the
    /// reader's columns.
    private func pageHasItsSize(generation: Int) async -> Bool {
        guard let web = Self.firstWebView(in: navigator.view), web.window != nil, !web.isLoading else { return false }
        let width = web.bounds.width
        guard width > 0, abs(width - navigator.view.bounds.width) < 1 else { return false }
        // The reflow's first scripts: under the page's reply deadline (`replies`).
        replies.sent(generation)
        let inner = (try? await web.evaluateJavaScript("window.innerWidth")) as? NSNumber
        replies.answered(generation)
        guard let inner, abs(CGFloat(inner.doubleValue) - width) < 1 else { return false }
        let navigator = navigator
        return ColumnsLanded.landed(try? await reflowScript(ReaderJS.columnsLaidOut, on: navigator, generation: generation), wanted: columnsLaidOut, width: Double(width)) == true
    }

    func endReflowForSwap() {
        settledGeneration = reflowGeneration
        reflowRetries = 0
        // A restore still placing his words was measuring the retired page: it stops at its next look
        // (he tapped, so its move is stale), and the landing's own settle mustn't wait on it.
        placingGeneration = -1
        showPageAsItIs()
    }

    /// A restore he overtook (he turned or jumped while it ran, the 12 s watchdog's retry on a page it had
    /// shown him among them): it ends where his move left the page, never bringing the old place back, and
    /// his page becomes the anchor again.
    private func giveWayIfHeMoved(generation: Int) {
        // Closing is not a move to give way to: the restore just stops, and nothing is shown or taken after.
        guard generation == reflowGeneration, let model = weakModel, !model.isClosed, model.keeper.reflowing != nil,
              !model.keeper.restoreMayMove(move: model.hisMoves) else { return }
        readerLog.notice("reflow: he moved while the restore ran; it gives way to his move")
        model.keeper.restoreGaveWay()
        settledGeneration = generation
        newLookUnsettled = false
        reflowRetries = 0
        showPageAsItIs()
        // His move's own report took his place, or reflowDidFinish's owed-place path does now (with its guards
        // for a landing and a launch jump in flight): no capture of whatever the page shows here.
        model.reflowDidFinish(visible: nil)
        model.reflowShown(model.reflowNumber)
    }

    /// A reflow that hasn't settled in 12 s: the page as it is, never a picture of the old one under a
    /// leaf that stopped rising (a cold iPad turned on its side kept that up past 14 s in build 19).
    private func uncoverUnsettled() {
        guard reflowCover != nil || leaf != nil || navigator.view.alpha < 1 else { return }
        readerLog.error("reflow: no settle after 12 s; showing the page as it is")
        if LaunchOptions.isUITest { weakModel?.shownUnsettledProbe += 1 }
        showPageAsItIs()
        noteShownUnsettled()
        refreshShownProbe()
    }

    /// For UI tests: the page shown as it is, read from the screen. Its location reports wait on the
    /// restore, so without this a test reads the words from before the reflow (gatefold#133).
    private func refreshShownProbe() {
        guard LaunchOptions.isUITest else { return }
        Task { [weak self] in
            guard let self, let visible = await self.visibleRange(), let text = visible.text else { return }
            self.weakModel?.probeShownPage(text)
        }
    }

    /// The page just shown as it is, while its restore still runs, is the page he sees: noted at once as
    /// Readium names it, then by its first words once the page answers (that may be the very script the
    /// restore is waiting on), so a leave before the restore ends keeps it (gatefold#133).
    private func noteShownUnsettled() {
        guard let model = weakModel, let named = navigator.currentLocation else { return }
        // Under the opening cover (a reopen's held for his place, gatefold#310) or the reopen's picture of his page he
        // sees no live page: none is noted, so a leave before it lifts keeps his saved place, not one he never saw
        // (gatefold#366).
        guard model.pageReady, model.reopenPicture == nil else {
            readerLog.notice("reflow: the page shown unsettled is under the opening cover or the reopen picture; not noted")
            return
        }
        let stale = LaunchOptions.shownPageAtHisPlace || LaunchOptions.shownSpanLate
        let here = stale ? (model.keptPlace.map { $0.copy(text: { $0 = Locator.Text() }) } ?? named) : named
        // Read from the screen, never Readium (whose reports wait on the stalled page), unless a test hook names the place.
        let note = model.reflowShownUnsettled(here, onScreen: stale ? nil : spanOnScreen(of: named))
        guard note != nil, !LaunchOptions.shownPageWithoutWords else { return }
        // The watchdog starts the restore again right after this: the model takes the words only while
        // this very note stands (a settle, a new reflow or a newer note drops it).
        Task { [weak self] in
            guard let found = await self?.currentAnchor(), let self, let model = self.weakModel, found.0.text != nil else { return }
            // The words are read after the location: a restore that moved the page meanwhile, inside the same
            // spread, would pair them with the page before. Only words from the page still named are kept.
            guard let now = self.navigator.currentLocation, now.href == found.1.href,
                  now.locations.progression == found.1.locations.progression else {
                readerLog.notice("reflow: the page shown unsettled moved while its words were read; words dropped")
                return
            }
            model.reflowShownUnsettled(found.1, wordsFor: note)
        }
    }

    private func showPageAsItIs() {
        guard reflowCover != nil || leaf != nil || navigator.view.alpha < 1 else { return }
        unfolding = false
        dropLeaf()
        let cover = reflowCover
        reflowCover = nil
        UIView.animate(withDuration: 0.25) {
            self.navigator.view.alpha = 1
            cover?.alpha = 0
        } completion: { _ in cover?.removeFromSuperview() }
        resumeIfUncovered()
    }
    private var settledGeneration = -1 {
        didSet { if LaunchOptions.isUITest { pageLaidFor = navigator.view.bounds.size } }
    }
    /// The reflow whose restore is placing his words on the left page right now.
    private var placingGeneration = -1
    /// The newest reflow whose restore has had its first script back from the page.
    private var firstScriptBack = -1
    private var reflowRetries = 0
    /// `LaunchOptions.stallFirstScript` has held its one script.
    private var firstScriptStalled = false
    /// Tests only (`-GatefoldSlipToFileStart`): the launch's page has gone to its file's start after a restore.
    private var slippedForTest = false

    private func restoreAnchor(generation: Int) async {
        // A newer reflow may begin during any await below; it owns the restore from then on.
        // His move (a turn, a jump, a landing) since the reflow began also ends it: the page is his again.
        func current() -> Bool {
            guard generation == reflowGeneration, let model = weakModel else { return false }
            return model.keeper.restoreMayMove(move: model.hisMoves)
        }
        defer { giveWayIfHeMoved(generation: generation) }
        // His scroll not yet reported as the device turned: its words, read before the layout changed, are what the
        // restore puts back (gatefold#650).
        await scrollUnderTurn?.value
        // A turn of his under way as the reflow began: its page's words, read before the layout changed, are
        // what the restore puts back (gatefold#534).
        model.takeTurnUnderReflow()
        guard current() else { return }
        // Tests only: the switch's first script never comes back; the watchdog's restart is what places the page.
        if LaunchOptions.stallFirstScript, !firstScriptStalled, newLookUnsettled {
            firstScriptStalled = true
            readerLog.notice("reflow: its first script held until the watchdog starts it again, for the test (GatefoldStallFirstScript)")
            while current(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
            return
        }
        // Tests only: the page doesn't answer yet, as a spread whose chapter is still loading.
        if let until = slowRestoreDeadline {
            while ContinuousClock.now < until, current(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
        }
        // Back from the page itself: a script whose spread the reflow replaced comes back at once with
        // no page behind it (gatefold#109), and runs again on the spread that replaced it.
        _ = await Self.onSpread { () async throws -> Void? in
            let navigator = self.navigator // the one on screen now, on each try
            guard current() else { return nil }
            // UI tests: a page with none of our script on it is one loaded since the last look (gatefold#302).
            if LaunchOptions.isUITest, (try await self.reflowScript(ReaderJS.isFresh, on: navigator, generation: generation) as? NSNumber)?.intValue == 1 {
                self.weakModel?.reflowFreshPagesProbe += 1
            }
            _ = try await self.reflowScript(ReaderJS.install, on: navigator, generation: generation)
            if generation != self.reflowGeneration {
                readerLog.notice("reflow: the first script of reflow \(generation, privacy: .public) came back after reflow \(self.reflowGeneration, privacy: .public) began")
            }
            self.firstScriptBack = max(self.firstScriptBack, generation)
            _ = try await self.reflowScript(ReaderJS.setColumns(self.columns), on: navigator, generation: generation)
            return ()
        }
        reflowStage("script back", generation: generation)
        guard current() else { return }
        if LaunchOptions.stallReflow, reflowCover != nil || leaf != nil {
            readerLog.notice("reflow: held for the test (GatefoldStallReflow)")
            while current(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(250)) }
            return
        }
        // A slow device may still be paginating: judge the page only once it shows text. Each
        // phase has its own budget, because a picture-only page never shows text; one that says so (`wordless`, a
        // book's cover) is laid out at once: its 3 s wait kept the page hidden under the opening cover (gatefold#964).
        func laidOutRange(within budget: Duration) async -> VisibleRange? {
            let deadline = ContinuousClock.now + budget
            var range = await visibleRange()
            while let r = range, r.text == nil, ContinuousClock.now < deadline,
                  !Task.isCancelled, current(), !(await pageIsWordless()) {
                try? await Task.sleep(for: .milliseconds(250))
                range = await visibleRange()
            }
            return range
        }
        let visible = await laidOutRange(within: .seconds(3))
        reflowStage(visible?.text == nil ? "laid out (no text)" : "laid out", generation: generation)
        await notePageAgainstReport("restore laid out", read: visible)
        guard current() else { return }
        var after = visible
        var action = visible.map { model.keeper.reflowDidSettle(visible: $0) } ?? RestoreAction.none
        // No words held: the open's saved place, if the page settled elsewhere (gatefold#250).
        var reapplied: Locator?
        // Judged by the page's own columns, both ends (gatefold#780): `visible` starts at Readium's named place, and
        // with Readium naming the file's start and the page's end on his spread it read 0..0.2258, seven spreads wide,
        // which a page at the file's start passes too (probe run 46463715090).
        var judged = visible
        if case .none = action, visible != nil, model.holdsBarePlace {
            judged = await ReaderModel.ownRange(of: self) ?? visible
            guard current() else { return }
        }
        if case .none = action, let judged, let (anchor, locator) = model.openPlaceToReapply(visible: judged) {
            action = .jump(anchor)
            reapplied = locator
        }
        let held = model.keeper.anchor
        // A restore run again on a page with nothing over it (the 12 s watchdog showed the page): its jump
        // and its moves are held behind a picture of the page and shown as one change (gatefold#108).
        var restorePicture: UIView?
        // Overtaken (a newer reflow, his move, the close): this restore's picture goes at once, never a newer one's.
        defer { if let restorePicture, settlePicture === restorePicture { dropSettlePicture() } }
        if case .jump = action, !pageCovered, settlePicture == nil {
            if holdSettlePicture() { restorePicture = settlePicture } else { noteVisibleMove("restore jump") }
        }
        if case let .jump(anchor) = action,
           let locator = reapplied ?? model.locator(for: anchor) {
            // A jump made while the book is still settling can land short of the place; try again. One still
            // landing is looked at again first (`RestoreLanding.looks`): on a slow host it lands late.
            let jumpBudget = ContinuousClock.now + .seconds(4)
            let landing = await RestoreLanding.land(
                go: {
                    _ = await self.navigator.go(to: locator, options: .init(animated: false))
                    // Tests only: the jump lands on the page before his (gatefold#686). A step back taken while the
                    // jump is still landing can be lost (proof run 46152715243: the second jump's stayed on his
                    // page), so it is taken again while his words are still on the page, up to 12 reads.
                    if LaunchOptions.restoreLandsShort {
                        for _ in 0..<12 {
                            _ = await self.navigator.goBackward(options: .init(animated: false))
                            try? await Task.sleep(for: .milliseconds(160))
                            if let shown = await self.liveVisibleRange(), !shown.contains(anchor) { break }
                        }
                    }
                },
                read: { await laidOutRange(within: max(.zero, jumpBudget - ContinuousClock.now)) },
                beat: { try? await Task.sleep(for: .milliseconds(160)) },
                arrived: { $0.contains(anchor) },
                current: { current() && !Task.isCancelled },
                // The open's place is put back only while he hasn't touched the page or turned (gatefold#250).
                more: { ContinuousClock.now < jumpBudget && !(reapplied != nil && (model.touchedSinceLocation || self.isTurning)) })
            guard current(), !Task.isCancelled else { return }
            reflowStage("jumped back", generation: generation)
            if landing.reads > 0 { after = landing.range }
            // Numbers only (no book text), so a real unfold's restore can be followed from the log.
            readerLog.notice("restore: jumped \(landing.jumps, privacy: .public) times, page read \(landing.reads, privacy: .public) times, at \(after?.start ?? -1, privacy: .public)..\(after?.end ?? -1, privacy: .public), his words \(after?.contains(anchor) == true, privacy: .public)")
            // The budget spent, or the jumps, with his words off the page: the cover never lifts onto it. On a starved
            // Duo, a text-size change's three jumps all landed on the page before his while it was still laying out,
            // and the cover lifted there (gatefold#686). Once the page stands still, his words are gone to where they
            // are in it now, the way the one-page break below finds them; held, as a restore placing his words is,
            // against the 12 s watchdog. One page only: a spread's settle below goes to words off the spread itself.
            if columns == 1, let text = anchor.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
               after.map({ !$0.contains(anchor) }) ?? true {
                placingGeneration = generation
                // His words are looked for in the chapter on screen; with another one there, the saved place is gone
                // to as it is, and looked for again once his chapter is laid out.
                var shown: VisibleRange?
                let late = await RestoreLanding.landLate(
                    read: { shown = await self.liveVisibleRange(); return shown },
                    beat: { try? await Task.sleep(for: .milliseconds(160)) },
                    locate: { shown?.href == anchor.href ? await self.progression(of: text) : locator.locations.progression },
                    go: { at in _ = await self.navigator.go(to: locator.copy(locations: { $0.progression = at }), options: .init(animated: false)) },
                    arrived: { $0.contains(anchor) },
                    current: { current() && !Task.isCancelled && !(reapplied != nil && (model.touchedSinceLocation || self.isTurning)) },
                    href: anchor.href)
                if placingGeneration == generation { placingGeneration = -1 }
                guard current(), !Task.isCancelled else { return }
                if late.reads > 0 { after = late.range }
                let landed = after?.contains(anchor) == true
                readerLog.notice("restore: \(landed ? "landed on his words" : "the landing failed", privacy: .public) after its budget; jumped \(late.jumps, privacy: .public) times more, page read \(late.reads, privacy: .public) times, at \(after?.start ?? -1, privacy: .public)..\(after?.end ?? -1, privacy: .public)")
            }
        }
        // A spread keeps the reader's sentence on its left page, the page he was on.
        var target: ReadingAnchor? = held
        if case let .jump(anchor) = action { target = anchor }
        if columns == 2, let target {
            placingGeneration = generation
            let moved = await keepOnLeft(target, purpose: .restore, current: current)?.visible
            if let moved { after = moved }
            if LaunchOptions.screenLagsPlace, current(), let scroll = Self.webViewOnScreen(in: navigator.view)?.scrollView,
               scroll.contentOffset.x >= scroll.bounds.width {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x - scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
                readerLog.notice("UI test: the scroll view left on the spread before his after the restore's moves (GatefoldScreenLagsPlace)")
            }
            // The moves are judged by the page's script; the screen is the scroll view's. Real unfold at 0.47 (main run
            // 47455350788): the script answered his spread while the scroll view stayed a spread before, and the page
            // was called placed and swung open there, his words off it until the scroll view caught up 0.75 s later.
            if current(), let shown = await wordsOnScreen(target, stillWanted: current) { after = shown }
            if placingGeneration == generation { placingGeneration = -1 }
        }
        // One page, after a new look: the page starts with his words, as a spread's left page does.
        if columns == 1, newLookUnsettled, preferences.scroll != true, let target {
            placingGeneration = generation
            let moved = await keepOnTop(target, current: current)
            if placingGeneration == generation { placingGeneration = -1 }
            if let moved { after = moved }
        }
        // UI tests: whether the screen (the scroll view, not the page's script) shows his words as the restore calls
        // the page placed, for Real unfold's verdict. Numbers only.
        if LaunchOptions.isUITest, columns == 2, current(),
           let text = target?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           let at = await progression(of: text), current(), let now = screenNow() {
            let shows = ScreenPageGeometry.holds(progression: at, scrollWidth: now.scrollWidth, scrollLeft: now.scrollLeft,
                                                 viewportWidth: now.viewportWidth)
            readerLog.notice("restore: the scroll view shows his words' spread \(shows, privacy: .public) (his words at \(at, privacy: .public), the scroll view at \(Int(now.scrollLeft), privacy: .public) of \(Int(now.scrollWidth), privacy: .public) pt)")
        }
        reflowStage("placed", generation: generation)
        restoresPlacedForTest += 1
        guard current() else { return }
        // Tests only: the page goes to its file's start just after the restore placed it, as it did in #780's reds,
        // whatever moved it there. Once a launch.
        if LaunchOptions.slipToFileStart, !slippedForTest, let shown = navigator.currentLocation {
            slippedForTest = true
            _ = await navigator.go(to: shown.copy(locations: { $0.progression = 0 }, text: { $0 = Locator.Text() }),
                                   options: .init(animated: false))
            readerLog.notice("UI test: the page went to its file's start after the restore placed it (GatefoldSlipToFileStart)")
            guard current() else { return }
        }
        if let picture = restorePicture {
            if settlePicture === picture { await releaseSettlePicture(current: current) }
            restorePicture = nil
        }
        guard current() else { return }
        // Tests only: the held columns reach Readium now that the restore has placed the page.
        releaseLateColumns()
        // A page judged before its new columns had landed: the restore isn't complete until they have, and his words
        // have been looked for in them (gatefold#482: back upright, the restore read two narrow columns, and the
        // reader called the reflow settled with his words 115 characters down a page about to be laid out again).
        // The reflow stays open until then (`finishRestore`).
        let finished = await model.finishRestore(visible: after) { [weak self] in
            guard let self else { return nil }
            let late = await self.columnsLandedLate(generation: generation)
            return current() && !Task.isCancelled ? late : nil
        }
        guard finished, generation == reflowGeneration, !Task.isCancelled else { return }
        reflowStage("columns", generation: generation)
        let shownNumber = model.reflowNumber
        // Settled now, not when the swing below has played: the 12 s watchdog took a slow, finished
        // restore whose swing was still running for a stalled one and started it again.
        settledGeneration = generation
        newLookUnsettled = false
        reflowRetries = 0
        disablePanningIfNeeded()
        var cover = reflowCover
        reflowCover = nil
        if unfolding, columns == 2, !pageShown {
            // Still behind the opening cover: the spread is simply there when the cover lifts.
            readerLog.notice("unfold: behind a cover (the opening one or a reopen picture); no swing")
            unfolding = false
            model.heldPicture = nil
            model.heldPage = nil
        }
        if unfolding, columns == 2 {
            unfolding = false
            // The swing starts from the page the reader was on, whichever screen it was drawn on.
            let choice = UnfoldCover.choose(held: model.heldPage, liveAvailable: cover != nil, book: model.bookID, now: Date())
            if choice == .held, cover?.tag != Self.heldTag, let container = navigator.view.superview,
               let held = heldCover(frame: navigator.view.frame) {
                container.insertSubview(held, aboveSubview: cover ?? navigator.view)
                cover?.removeFromSuperview()
                cover = held
                if let leaf { container.bringSubviewToFront(leaf.view) }
            }
            if choice == .none { cover?.removeFromSuperview(); cover = nil }
            model.heldPicture = nil
            model.heldPage = nil
            readerLog.notice("unfold: from \(choice == .held ? "the picture held as the hinge moved" : choice == .live ? "the live page" : "nothing (a plain reflow)", privacy: .public)")
            await swingOpen(cover: cover)
            weakModel?.reflowShown(shownNumber)
            return
        }
        await letTheStaleReportReachReadium("restore's cover")
        guard generation == reflowGeneration, !Task.isCancelled else { return }
        reflowStage("cover lifts", generation: generation)
        let shownAtLift = await notePageAgainstReport("restore's cover lifts")
        unfolding = false
        dropLeaf()
        // The new layout takes the old page's place in one frame. A fade showed both at once for a quarter second,
        // the new page ghosted through the old (the hunt at 617eeb37, gatefold#648 and #649).
        navigator.view.layer.removeAnimation(forKey: "opacity")
        UIView.performWithoutAnimation { navigator.view.alpha = 1 }
        resumeIfUncovered()
        cover?.removeFromSuperview()
        weakModel?.reflowShown(shownNumber)
        if let shownAtLift { askAgainIfReadiumNamesAnotherPage(shownAtLift, generation: generation) }
    }

    /// UI tests only (`-GatefoldLoseMoveReport <progression>`): the first cover to lift in this launch, the restore's or
    /// the open's, lifts once Readium names the stale place the hook reports, so the test has its premise whatever the
    /// runner's speed (`ReaderJS.staleReportStillOnItsWay`). The page is asked to report, which the hook turns into the
    /// stale place, and Readium's next location (`locationDidChange`) that names it ends the wait; one 3 s timer ends it
    /// otherwise, the cover lifts, and the test says its premise didn't hold. One wait, however many lifts come during
    /// it: while the restore's cover waited, the open's forced reveal checked Readium's place first and found the file's
    /// start, before any report (main run 47051996225, ipad-place-rest). Never in the app, never with the report lost,
    /// and never past the first lift.
    private func letTheStaleReportReachReadium(_ lift: String) async {
        if let staleWait { await staleWait.value; return }
        let stale = LaunchOptions.loseMoveReport.flatMap(Double.init)
        guard ReaderJS.staleReportStillOnItsWay(stale: stale, named: navigator.currentLocation?.locations.progression,
                                                firstLift: namedAtLiftProbe.isEmpty) else { return }
        let wait = Task { @MainActor [weak self] in
            guard let self else { return }
            let started = ContinuousClock.now
            let once = AnswerOnce<Bool>()
            self.staleReportArrived = { [weak self] locator in
                guard let self, !ReaderJS.staleReportStillOnItsWay(stale: stale, named: locator.locations.progression,
                                                                   firstLift: self.namedAtLiftProbe.isEmpty) else { return }
                once.resume(true)
            }
            // The let-go's delay (`staleReportLetGoAfter`) doesn't count against the 3 s.
            let letGoAfter = LaunchOptions.forceRevealDuringStaleWait ? LaunchOptions.staleReportLetGoAfter ?? 0 : 0
            let deadline = Task { @MainActor in
                try? await Task.sleep(for: .seconds(3 + letGoAfter))
                once.resume(false)
            }
            if LaunchOptions.forceRevealDuringStaleWait {
                if letGoAfter > 0 { try? await Task.sleep(for: .seconds(letGoAfter)) }
                _ = try? await self.navigator.answer(ReaderJS.staleReportLetGo)
            }
            if let stale { _ = try? await self.navigator.answer(ReaderJS.askForTheStaleReport(stale: stale)) }
            let came = await withCheckedContinuation { once.wait($0) } ?? false
            self.staleReportArrived = nil
            deadline.cancel()
            let named = self.navigator.currentLocation?.locations.progression ?? -1
            readerLog.notice("UI test: the \(lift, privacy: .public) waited \(ReaderModel.ms(since: started), privacy: .public) ms for the stale report, \(came ? "which came" : "which never came", privacy: .public); Readium names @\(named, privacy: .public) (GatefoldLoseMoveReport)")
        }
        staleWait = wait
        if LaunchOptions.forceRevealDuringStaleWait {
            readerLog.notice("UI test: the open's cover is forced ready as the \(lift, privacy: .public) waits for the stale report (GatefoldForceRevealDuringStaleWait)")
            weakModel?.forceReady()
        }
        await wait.value
        staleWait = nil
    }
    /// UI tests only: the stale-report hook's wait under way (`letTheStaleReportReachReadium`), which a second lift joins.
    private var staleWait: Task<Void, Never>?
    /// UI tests only: while the restore's first cover waits for the stale-report hook's place, each location Readium names.
    private var staleReportArrived: ((Locator) -> Void)?

    /// Whether the page was still laid out in other columns than the reader's when the restore judged it. If so,
    /// waits (8 s at most) for the new columns to land and the page to stand still in them, with the reflow still
    /// open. Meanwhile the 12 s watchdog waits too, as it does for a restore placing his words.
    private func columnsLandedLate(generation: Int) async -> Bool {
        func answer() async -> Any? { try? await navigator.answer(ReaderJS.columnsLaidOut) }
        func inColumns(_ answer: Any?) -> Bool? {
            ColumnsLanded.landed(answer, wanted: columnsLaidOut, width: Double(navigator.view.bounds.width))
        }
        let first = await answer()
        guard inColumns(first) == false else { return false }
        placingGeneration = generation
        defer { if placingGeneration == generation { placingGeneration = -1 } }
        let start = ContinuousClock.now, deadline = start + .seconds(8)
        func waiting() -> Bool { generation == reflowGeneration && !Task.isCancelled && ContinuousClock.now < deadline }
        var landed = false
        while waiting() {
            try? await Task.sleep(for: .milliseconds(250))
            if inColumns(await answer()) == true { landed = true; break }
        }
        // Readium lays the page out again once the style has changed, and moves it after: two reads that agree.
        var last = await liveVisibleRange().map { ($0.start, $0.end) }
        while landed, waiting() {
            try? await Task.sleep(for: .milliseconds(250))
            let now = await liveVisibleRange().map { ($0.start, $0.end) }
            if let now, let was = last, now == was { break }
            last = now
        }
        readerLog.notice("reflow: the restore judged the page laid out in other columns (\(ColumnsLanded.describe(first), privacy: .public)), before its \(self.columnsLaidOut, privacy: .public) landed; \(landed ? "landed" : "still not landed", privacy: .public) after \(String(format: "%.1f", (ContinuousClock.now - start) / .seconds(1)), privacy: .public) s")
        return true
    }

    /// One page after a new look (a font, the text's size, its spacing, the margins): the restore finds the page
    /// that holds his words, but the look cut the chapter into new pages, and that page began 5 to 174 words before
    /// them on CI's Duo and iPad (FineTunePlaceUITests, App run 45056180041). A column break before his first word
    /// starts a page with them, and the page goes to it. Returns what's on screen after the move; nil when no break
    /// was needed (his words already open the page) or the page went away under it.
    private func keepOnTop(_ anchor: ReadingAnchor, current: () -> Bool) async -> VisibleRange? {
        guard let text = anchor.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let saved = weakModel?.locator(for: anchor) else { return nil }
        // A move on a page he can see is held behind a picture of it and shown as one change.
        var picture: UIView?
        let seen = !pageCovered && settlePicture == nil
        if seen, holdSettlePicture() { picture = settlePicture }
        defer { if let picture, settlePicture === picture { dropSettlePicture() } }
        let pinned = ((try? await navigator.answer(ReaderJS.pinPage(text))) as? NSNumber)?.intValue == 1
        guard pinned, current() else { return nil }
        if seen, picture == nil { noteVisibleMove("column break, one page") }
        let beat: () async -> Void = { try? await Task.sleep(for: .milliseconds(160)) }
        // Where the words are in the page as it is laid out now, not where the place was saved.
        let words = await self.progression(of: text) ?? saved.locations.progression
        guard current() else { return nil }
        _ = await navigator.go(to: saved.copy(locations: { $0.progression = words }), options: .init(animated: false))
        var (visible, reads) = await LaidOutPage.read({ await self.liveVisibleRange() }, beat: beat, current: current)
        if current(), let shown = visible, shown.text != nil, !shown.contains(anchor) {
            // Never a page without his words: the restore's own jump again.
            let landing = await RestoreLanding.land(
                go: { _ = await self.navigator.go(to: saved, options: .init(animated: false)) },
                read: { await self.liveVisibleRange() },
                beat: beat,
                arrived: { $0.contains(anchor) },
                current: { current() && !Task.isCancelled })
            visible = landing.range
            reads += landing.reads
        }
        if let picture, settlePicture === picture, current() { await releaseSettlePicture(current: current) }
        readerLog.notice("page: a column break at his words starts the page; page read \(reads, privacy: .public) times, his words \(visible?.contains(anchor) == true, privacy: .public)")
        return visible
    }

    /// Moves the spread so `anchor`'s words start its left page: a blank verso before the file's first
    /// page shifts every page one side over. Returns what's on screen after a move, and whether a column break at
    /// the words now starts the left page with them (`wordsOnTop`); nil when no move was needed.
    /// The moves are `SpreadSettler`'s: each is judged by measuring the page again once it stands still.
    private func keepOnLeft(_ anchor: ReadingAnchor, purpose: SpreadSettler.Purpose, loadReads: Int = 0,
                            current: () -> Bool) async -> (visible: VisibleRange?, wordsOnTop: Bool)? {
        guard let text = anchor.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let surface = WebSpread(host: self, anchor: anchor, text: text)
        let settled = await SpreadSettler.settleOnLeft(surface, current: current, purpose: purpose, loadReads: loadReads)
        guard settled.moved == true, current() else { return nil }
        // Judged from the page as the web view has it, once it shows text: read straight after the moves, the
        // start Readium reports can still be the layout before (gatefold#58: 1.0 on a page that was at 0.8696).
        let (visible, reads) = await LaidOutPage.read({ await self.liveVisibleRange() }, beat: { await surface.beat() }, current: current)
        // The settler also ends here when its passes run out with the words still off the left page.
        readerLog.notice("spread: words placed on the left page; \(surface.moves, privacy: .public) moves (last read side \(surface.lastSide.map { String($0.rawValue) } ?? "nil", privacy: .public)); page read \(reads, privacy: .public) times, words \(visible?.text != nil, privacy: .public); judged on the left of a page that answered \(settled.wordsOnLeft, privacy: .public)")
        // On top only from the settle's own measure of the page as it answered: words read on the left of a spread
        // still loading were put back where the jump sent them once it loaded (gatefold#29).
        return (visible, surface.pinned && settled.wordsOnLeft)
    }

    func keepWordsOnPage(_ anchor: ReadingAnchor, placing: Bool, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        // A restore placing his words, or another late look, is already moving this page: the report
        // its moves brought is not a new reason to move it.
        guard stillWanted(), !lateSettling, placingGeneration == -1 else { return nil }
        lateSettling = true
        defer { lateSettling = false }
        if columns == 2 {
            // After a restore whose columns landed late, the break the restore would have put in at his words (and
            // could not, on a page still in the old columns) goes in now, as a reopen at this size puts it in.
            let moved = await keepOnLeft(anchor, purpose: placing ? .restore : .recheck, current: stillWanted)?.visible
            if moved != nil {
                readerLog.notice("spread: a late layout had moved his words; put back on the left page")
            }
            return moved
        }
        // One page: his words are on it, or the restore's jump to them is made again. Back upright on CI's loaded
        // iPad, Readium laid the page out in one column after the restore had found his words, and kept its own
        // place, the page before his (gatefold#482). Read once the scroll stands on one page: read as it moved, the look
        // held the page before his and his own, and found his words "on screen" (gatefold#678).
        let beat: () async -> Void = { try? await Task.sleep(for: .milliseconds(160)) }
        let (shown, looks) = await LaidOutPage.readOnePage({ await self.liveVisibleRange() }, beat: beat, current: stillWanted)
        readerLog.notice("page: a late look read the page \(looks, privacy: .public) times, \(shown?.text?.count ?? -1, privacy: .public) characters, his words \(shown?.contains(anchor) == true, privacy: .public)")
        guard stillWanted(), let shown, shown.text != nil, !shown.contains(anchor),
              let locator = weakModel?.locator(for: anchor) else { return nil }
        // On a page he can see, the jump is held behind a picture of it and shown as one change, as the restore's is.
        var picture: UIView?
        if !pageCovered, settlePicture == nil {
            if holdSettlePicture() { picture = settlePicture } else { noteVisibleMove("late look, one page") }
        }
        let landing = await RestoreLanding.land(
            go: { _ = await self.navigator.go(to: locator, options: .init(animated: false)) },
            read: { await self.liveVisibleRange() },
            beat: beat,
            arrived: { $0.contains(anchor) },
            current: { stillWanted() && !Task.isCancelled })
        if let picture, settlePicture === picture {
            if stillWanted() { await releaseSettlePicture(current: stillWanted) } else { dropSettlePicture() }
        }
        readerLog.notice("page: a late layout had moved his words off the page; jumped back \(landing.jumps, privacy: .public) times, page read \(landing.reads, privacy: .public) times, his words \(landing.range?.contains(anchor) == true, privacy: .public)")
        return landing.range
    }

    /// After moves judged from the page's script, his words on the spread the scroll view shows (gatefold#793's one
    /// path). Main run 46780060763's iPad: the late look put his words "on the left page" by the script's measure, the
    /// check a millisecond later read the spread before his, and the cover lifted on it. Read once: words on the page
    /// as the script has it and the scroll view on that spread is the common case, and returns at once with no wait.
    /// Words gone are put back in the page as it is laid out now (the restore's own jump to them); then the scroll view
    /// is brought to their spread and waited for (`bringScreen`).
    func wordsOnScreen(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> VisibleRange? {
        guard let text = anchor.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let saved = weakModel?.locator(for: anchor) else { return await liveVisibleRange() }
        var visible = await liveVisibleRange()
        guard stillWanted() else { return visible }
        if let shown = visible, shown.text != nil, !shown.contains(anchor) {
            let words = await progression(of: text) ?? saved.locations.progression
            guard stillWanted() else { return visible }
            var picture: UIView?
            if !pageCovered, settlePicture == nil {
                if holdSettlePicture() { picture = settlePicture } else { noteVisibleMove("late look, words put on screen") }
            }
            let landing = await RestoreLanding.land(
                go: { _ = await self.navigator.go(to: saved.copy(locations: { $0.progression = words }), options: .init(animated: false)) },
                read: { await self.liveVisibleRange() },
                beat: { try? await Task.sleep(for: .milliseconds(160)) },
                arrived: { $0.contains(anchor) },
                current: { stillWanted() && !Task.isCancelled })
            if let picture, settlePicture === picture {
                if stillWanted() { await releaseSettlePicture(current: stillWanted) } else { dropSettlePicture() }
            }
            visible = landing.range
            readerLog.notice("late look: his words were off the page as the script read it; put back with \(landing.jumps, privacy: .public) jumps, his words \(landing.range?.contains(anchor) == true, privacy: .public)")
        }
        guard stillWanted(), let shown = visible, shown.contains(anchor) else { return visible }
        let at = await progression(of: text) ?? shown.start
        guard stillWanted() else { return visible }
        let place = saved.copy(locations: { $0.progression = at })
        // Judged on a scroll view as wide as the page: one still at a layout's width from before took his words' spread
        // for the one after it (gatefold#1079).
        await screenTakesThePagesWidth()
        guard stillWanted() else { return visible }
        screenLagsForTest()
        // In Scroll the width just waited on isn't the length the screen is read by: a web view fresh from a reopen
        // hadn't had its height asked yet, and the read was nil, costing the look its 1 s move (run 47756497090). There
        // it waits for its own length too, within 1 s.
        let first = pagesRunAcross ? screenNow() : await screenWhenSized(within: .seconds(1))
        guard stillWanted() else { return visible }
        if let now = first, ScreenPageGeometry.document(now.path, isChapter: place.href.string),
           ScreenPageGeometry.holds(progression: at, scrollWidth: now.scrollWidth, scrollLeft: now.scrollLeft, viewportWidth: now.viewportWidth) {
            readerLog.notice("late look: the scroll view shows his words' spread at once")
            return visible
        }
        // The page's script hears the scroll view's move later; read before it had, the page answered the spread before
        // his (Real unfold probe 47484995670: brought there in 3 ms, then 659 characters of the spread before). And it can
        // take the move back: on an unfold it put its own scroll from before the move back, and the scroll view followed it
        // to the spread before his as the restore called the page placed (Real unfold at 0.12, 0.31 and 0.83, main runs
        // 47602411844, 47661572439 and 47667449232). So once the page and its scroll view agree where the page is, as the
        // last resort's check waits (`scrollsAgree`), the screen is looked at again, and brought back to his words'
        // spread until it holds them, `screenMoves` times at most.
        let started = ContinuousClock.now
        defer { lateLooksEndedForTest += 1 }
        let from = Self.webViewOnScreen(in: navigator.view)?.scrollView.contentOffset.x
        var came = false, holds = false, moves = 0
        while moves < Self.screenMoves {
            // Never against him: once his drag or turn has the page, the place is his to move, and the scroll view is
            // left to it. His turn ends the restore only once it lands (`hisMoves`), and a move under a lifted leaf
            // would shift the page he's turning from.
            if hisHandOnThePage(Self.webViewOnScreen(in: navigator.view)) {
                readerLog.notice("late look: his drag or turn has the page after \(moves, privacy: .public) moves; the late look leaves his place to it")
                return visible
            }
            came = await bringScreen(to: place)
            moves += 1
            lateLookMovesForTest += 1
            guard stillWanted() else { return visible }
            guard came, let web = Self.webViewOnScreen(in: navigator.view) else { break }
            if await scrollsAgree(web, after: .scrollView) != true {
                readerLog.notice("late look: the page's script never heard the scroll view's move")
            }
            await pageTakesBackTheMoveForTest(web, to: from)
            await afterLateLookMoveForTest?(moves)
            guard stillWanted() else { return visible }
            if let now = screenNow() {
                holds = ScreenPageGeometry.holds(progression: at, scrollWidth: now.scrollWidth, scrollLeft: now.scrollLeft,
                                                 viewportWidth: now.viewportWidth)
                if !holds {
                    readerLog.notice("late look: the scroll view left his words' spread once the page agreed where it is, for \(Int(now.scrollLeft), privacy: .public) of \(Int(now.scrollWidth), privacy: .public) pt")
                }
            }
            if holds { break }
        }
        let how = holds ? "brought there" : came ? "it wouldn't stay there" : "it never came"
        readerLog.notice("late look: the scroll view was off his words' spread; \(how, privacy: .public) after \(moves, privacy: .public) moves in \(ReaderModel.ms(since: started), privacy: .public) ms")
        guard stillWanted() else { return visible }
        return await liveVisibleRange() ?? visible
    }

    /// His drag of the page or his turn is under way, or his finger is on the page's own scroll view (a slide's swipe).
    private func hisHandOnThePage(_ web: WKWebView?) -> Bool {
        dragging || isTurning || web?.scrollView.isTracking == true || web?.scrollView.isDecelerating == true
    }

    /// How many times the late look brings the scroll view to his words' spread before it lets it stand as it is.
    private static let screenMoves = 3

    /// A jump to a place with words (the Cloud's, his own offered back) lands where Readium puts its
    /// progression, which can leave the words mid-column or on the right page; a reopen of the place it
    /// keeps restores them to the top of a left page. Settled here the way that restore will, so the
    /// spread he lands on is the one every reopen shows. Behind the jump's veil when it is still up;
    /// after it lifted (`abandonVeil`), each move is held behind a picture (`SpreadSettler.keepOnLeft`).
    /// True when a column break at the words now starts the left page with them (gatefold#562).
    func settleLanding(_ anchor: ReadingAnchor, stillWanted: @escaping @MainActor () -> Bool) async -> Bool {
        guard columns == 2 else { return false }
        guard stillWanted() else {
            readerLog.notice("spread: a landing left unsettled (overtaken before it began)")
            return false
        }
        guard !lateSettling, placingGeneration == -1 else {
            readerLog.notice("spread: a landing left unsettled (a late look \(self.lateSettling, privacy: .public), a restore placing \(self.placingGeneration != -1, privacy: .public))")
            return false
        }
        lateSettling = true
        defer { lateSettling = false }
        // A spread still loading is waited for (`SpreadSettler.landingLoadReads`): judged before it loaded, the landing
        // was left where Readium's load put it, a spread from the one the same place lands on otherwise (gatefold#29).
        guard let settled = await keepOnLeft(anchor, purpose: .restore, loadReads: SpreadSettler.landingLoadReads,
                                             current: stillWanted) else { return false }
        readerLog.notice("spread: a landing settled the way a reopen of its place will (veil \(self.veil != nil, privacy: .public), its words on top \(settled.wordsOnTop, privacy: .public))")
        return settled.wordsOnTop
    }

    /// The page's layout and place, as `SpreadSettler` reads them to tell a page still moving from one standing still.
    /// Nil when the page didn't answer (a spread still loading): no answer is never a still page (gatefold#29).
    private func pageStillness() async -> String? {
        let answer: String? = await Self.onSpread { try await self.navigator.answer(ReaderJS.geometry) as? String }
        guard let geometry = answer else { return nil }
        let at = navigator.currentLocation?.locations.progression ?? -1
        return "\(geometry)@\(at)"
    }

    /// Waits until the landed page stands still, as every settle judges it (`SpreadSettler.waitUntilStill`): at most
    /// `stillReads` reads of its layout and place, 120 ms apart. True when it stood still within them.
    func waitForStillPage() async -> Bool {
        let t0 = ContinuousClock.now
        let still = await SpreadSettler.waitUntilStill(stillness: { [weak self] in await self?.pageStillness() },
                                                       beat: { try? await Task.sleep(for: .milliseconds(120)) },
                                                       current: { [weak self] in self != nil }, reads: Self.stillReads)
        readerLog.notice("still: the landed page \(still ? "stood still" : "never stood still", privacy: .public) after \(ReaderModel.ms(since: t0), privacy: .public) ms")
        return still
    }
    /// The hard limit on `waitForStillPage`: 25 reads, 3 s of beats and the scripts' own time on top.
    static let stillReads = 25

    /// The reader's page as `SpreadSettler` moves it.
    private final class WebSpread: SpreadSurface {
        private unowned let host: ReaderHostController
        private let anchor: ReadingAnchor
        private let text: String
        private(set) var moves = 0
        /// Where the words were at the last look.
        private(set) var lastSide: WordsSide?
        /// A column break went in at the words: on the left page, they start it.
        private(set) var pinned = false

        init(host: ReaderHostController, anchor: ReadingAnchor, text: String) {
            self.host = host
            self.anchor = anchor
            self.text = text
        }

        private func number(_ script: String) async -> Int? {
            await ReaderHostController.onSpread { (try await self.host.navigator.answer(script) as? NSNumber)?.intValue }
        }

        func wordsSide() async -> WordsSide? {
            let side = await number(ReaderJS.sideOf(text)).flatMap(WordsSide.init(rawValue:))
            readerLog.notice("spread: the sentence starts on side \(side.map { String($0.rawValue) } ?? "nil", privacy: .public)")
            lastSide = side
            return side
        }

        /// A move made on a page nothing covers is one he watches: counted, so a test can say there was none.
        private func moving(_ kind: String) {
            moves += 1
            guard !isCovered, host.settlePicture == nil else { return }
            host.noteVisibleMove(kind)
        }

        func pinWords() async -> Bool {
            let visible = !isCovered && host.settlePicture == nil
            // A move: never run again on a spread that replaced this one, where a newer restore owns the page.
            let pinned = ((try? await host.navigator.answer(ReaderJS.pinToTop(text))) as? NSNumber)?.intValue == 1
            if pinned {
                self.pinned = true
                moves += 1
                if visible { host.noteVisibleMove("column break") }
            }
            return pinned
        }

        func toggleVerso() async {
            moving("verso")
            _ = await host.navigator.evaluateJavaScript(ReaderJS.toggleVerso)
        }

        func goToSavedPlace() async {
            guard let locator = host.model.locator(for: anchor) else { return }
            moving("saved place")
            _ = await host.navigator.go(to: locator, options: .init(animated: false))
        }

        func goToWords() async {
            guard let saved = host.model.locator(for: anchor) else { return }
            // Where the words are in the page as it is laid out now, not where the place was saved.
            let progression = await host.progression(of: text) ?? saved.locations.progression
            moving("to his words")
            _ = await host.navigator.go(to: saved.copy(locations: { $0.progression = progression }), options: .init(animated: false))
        }

        func stepSpread(forward: Bool) async {
            moving("a spread")
            _ = forward ? await host.navigator.goForward(options: .init(animated: false))
                        : await host.navigator.goBackward(options: .init(animated: false))
        }

        func stillness() async -> String? { await host.pageStillness() }

        func beat() async { try? await Task.sleep(for: .milliseconds(120)) }

        var isCovered: Bool { host.pageCovered }

        func hold() async -> Bool { host.holdSettlePicture() }

        func release(landed: Bool, current: () -> Bool) async {
            // Overtaken by his move, a reflow or the close: nothing may stand over his page.
            guard landed else { host.dropSettlePicture(); return }
            await host.releaseSettlePicture(current: current)
        }
    }

    /// Something stands over the page (a reflow's cover, a jump's veil, the reopen picture), so a move is not seen.
    fileprivate var pageCovered: Bool {
        reflowCover != nil || veil != nil || navigator.view.alpha < 0.5 || weakModel?.reopenPicture != nil
    }

    /// Puts a picture of the page as it is over it; false when one is already up or none could be taken.
    fileprivate func holdSettlePicture() -> Bool {
        let page = navigator.view!
        guard settlePicture == nil, let container = page.superview,
              let cover = page.snapshotView(afterScreenUpdates: false) else { return false }
        cover.frame = page.frame
        cover.isUserInteractionEnabled = false
        container.insertSubview(cover, aboveSubview: page)
        settlePicture = cover
        notePicture(cover, of: cover)
        readerLog.notice("spread: held a picture over the page he is reading while his words are put back")
        return true
    }

    /// Fades the held picture onto the page as the moves left it, once that has painted: one change.
    fileprivate func releaseSettlePicture(current: () -> Bool) async {
        guard let cover = settlePicture else { return }
        let how = await SettlePicture.letGo(painted: { _ = await renderedSnapshot(afterChange: true, keeps: false, why: "the settle picture lets go", stillWanted: current) },
                                            current: current, held: { settlePicture === cover })
        guard how != .gone else { return }
        if how == .drop {
            readerLog.notice("spread: a move of his came as the page beneath the settle's picture painted; the picture goes at once")
            dropSettlePicture()
            return
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut]) {
                cover.alpha = 0
            } completion: { _ in done.resume() }
        }
        if settlePicture === cover { dropSettlePicture() }
    }

    /// The picture a correction on a spread he is reading holds over the page (`WebSpread.hold`).
    private var settlePicture: UIView? {
        didSet { signMayChange() }
    }
    /// The settle picture the landing guard holds (gatefold#780), so its release never takes another settle's.
    private var landingPicture: UIView?

    func holdLandingPicture() -> Bool {
        // Something already stands over the page: the put-back is not seen.
        guard !pageCovered, settlePicture == nil else { return false }
        if holdSettlePicture() { landingPicture = settlePicture; return true }
        noteVisibleMove("landing guard")
        return false
    }

    func releaseLandingPicture(landed: Bool, current: @escaping @MainActor () -> Bool) async {
        guard let picture = landingPicture else { return }
        landingPicture = nil
        guard settlePicture === picture else { return }
        if landed { await releaseSettlePicture(current: current) } else { dropSettlePicture() }
    }

    /// UI tests: how many times the landing guard put the page back (gatefold#780).
    func noteLandingGuard(_ count: Int) { markForTest("reader.landingGuard", "\(count)") }
    /// UI tests: up once a settle moved a page nothing covered, so a test can say every move was hidden.
    private var visibleMoveMarker: UIView?

    fileprivate func noteVisibleMove(_ kind: String) {
        readerLog.error("spread: moved a page he can see (\(kind, privacy: .public))")
        guard LaunchOptions.isUITest, visibleMoveMarker == nil else { return }
        let marker = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.accessibilityIdentifier = "reader.visibleSettleMove"
        view.addSubview(marker)
        visibleMoveMarker = marker
    }
    /// A late look for his words is running: one at a time, so two never stack pictures or undo each
    /// other's verso.
    private var lateSettling = false

    private func dropSettlePicture() {
        settlePicture?.removeFromSuperview()
        settlePicture = nil
    }


    private static let heldTag = 0x6A7E
    private var holding = false

    /// Takes a picture of the page as it is now, for the unfold to swing from. Called when the hinge
    /// starts to move, before a Duo moves the app from its cover screen to the inner screen.
    func holdPageForUnfold() {
        Task { await holdPage() }
    }

    /// Takes the picture and returns once it is held (or dropped), so a caller can let the hinge move only after.
    func holdPage() async {
        guard columns == 1, !holding, let model = weakModel, model.pageReady, navigator.view.window != nil else { return }
        // The hinge reports each new angle as it opens: a fresh picture of the page still shown is kept, never
        // taken again (each is a synchronous wait on the render server).
        let moves = model.hisMoves
        guard UnfoldCover.needsNewPicture(held: model.heldPage, book: model.bookID, moves: moves, now: Date()) else {
            readerLog.notice("unfold: kept the picture held a moment ago; the page hasn't moved")
            return
        }
        let reflowing = reflowCover != nil || navigator.view.alpha < 0.5
        let reflowsAtStart = reflowGeneration
        holding = true
        defer { holding = false }
        let picture = await snapshot()
        // A reflow redraws the page underneath; a picture taken across one would swing from a half-laid-out page.
        guard UnfoldCover.pictureIsThePage(reflowingAtStart: reflowing, reflowsAtStart: reflowsAtStart, reflowsAtEnd: reflowGeneration) else {
            readerLog.notice("unfold: a reflow was under way; no new picture taken")
            return
        }
        pictureKept(picture)
        model.heldPicture = picture
        model.heldPage = HeldPage(book: model.bookID, takenAt: Date(), moves: moves)
        readerLog.notice("unfold: held a picture of the page (\(picture.size.width, privacy: .public)x\(picture.size.height, privacy: .public))")
    }

    /// The held picture over paper, set where the left page will be; nil when none is fresh.
    private func heldCover(frame: CGRect) -> UIView? {
        guard let model = weakModel, let picture = model.heldPicture,
              UnfoldCover.choose(held: model.heldPage, liveAvailable: false, book: model.bookID, now: Date()) == .held else { return nil }
        let cover = UIView(frame: frame)
        cover.backgroundColor = model.theme.uiBackground
        cover.isUserInteractionEnabled = false
        cover.tag = Self.heldTag
        let image = UIImageView(image: picture)
        image.frame = UnfoldCover.heldFrame(picture: picture.size, in: CGRect(origin: .zero, size: frame.size))
        cover.addSubview(image)
        return cover
    }

    /// The unfold: the spread has laid out behind the old page. The left page takes the old page's
    /// place; the right page, a picture of the real one, swings open from the spine, its shadow
    /// lifting as it lies flat; then the live page is shown, pixel for pixel the same.
    private func swingOpen(cover: UIView?) async {
        let page = navigator.view!
        guard let container = page.superview else {
            page.alpha = 1
            resumeIfUncovered()
            cover?.removeFromSuperview()
            dropLeaf()
            return
        }
        let frame = page.frame
        let spine = spineOffset(in: frame)
        if let delay = LaunchOptions.unfoldPaintDelay {
            var webs: [WKWebView] = []
            func walk(_ v: UIView) { if let w = v as? WKWebView { webs.append(w) } else { v.subviews.forEach(walk) } }
            walk(page)
            webs.forEach { $0.isHidden = true }
            readerLog.notice("unfold: the spread kept unpainted for \(delay, privacy: .public) s (film)")
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(delay))
                webs.forEach { $0.isHidden = false }
            }
        }
        // The old page stays up until the spread has painted both its pages: swung from a picture
        // taken too soon (a busy device), the left page showed bare paper, then the words snapped in.
        var image = await snapshot()
        let paperLevel = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        let waitStart = ContinuousClock.now
        var waits = 0
        var previous: PageSignature?
        var loadingLooks = 0
        while waits < 60 {
            let halves = Self.paintedHalves(image, spine: spine / max(1, frame.width), paper: paperLevel)
            let signature = PageSignature(image)
            // A chapter can end on the left page: a bare right page counts once it holds still.
            let settled = signature.map { s in previous.map { s.matches($0) } ?? false } ?? true
            if halves.left && (halves.right || settled) { break }
            previous = halves.left ? signature : nil
            try? await Task.sleep(for: .milliseconds(50))
            if isLoadingPage { await unveilPlacedPages() }
            // A chapter still loading holds the old page on its own allowance, not the 60 looks for
            // painting (#38).
            if isLoadingPage, loadingLooks < Self.loadingLooks { loadingLooks += 1; previous = nil; continue }
            waits += 1
            image = await snapshot()
        }
        if waits > 0 {
            readerLog.notice("unfold: held the old page \(ReaderModel.ms(since: waitStart), privacy: .public) ms until the spread had painted (\(waits, privacy: .public) looks)")
        }
        pictureKept(image)
        let paper = weakModel?.theme.uiBackground ?? .systemBackground
        func half(_ x: CGFloat, _ w: CGFloat) -> UIView {
            let v = UIView(frame: CGRect(x: frame.minX + x, y: frame.minY, width: w, height: frame.height))
            v.backgroundColor = paper
            v.layer.contents = image.cgImage
            v.layer.contentsScale = image.scale
            v.layer.contentsRect = CGRect(x: x / frame.width, y: 0, width: w / frame.width, height: 1)
            v.isUserInteractionEnabled = false
            return v
        }
        let left = half(0, spine)
        let dark = weakModel?.theme.palette.isDark ?? false
        let reduce = weakModel?.reduceMotion ?? false
        // The leaf already rising since the bell carries on from where it is, now with the real page on it.
        let lifted = reduce ? nil : leaf
        if lifted == nil { dropLeaf() }
        let right: UIView
        let shade: CAGradientLayer
        if let lifted {
            leaf = nil
            lifted.lift.stopAnimation(true)
            right = lifted.view
            shade = lifted.shade
            right.layer.transform = right.layer.presentation()?.transform ?? right.layer.transform
            right.layer.bounds = CGRect(x: 0, y: 0, width: frame.width - spine, height: frame.height)
            right.layer.position = CGPoint(x: frame.minX + spine, y: frame.midY)
            shade.frame = right.bounds
            let words = CALayer()
            words.frame = right.bounds
            words.contents = image.cgImage
            words.contentsScale = image.scale
            words.contentsRect = CGRect(x: spine / frame.width, y: 0, width: (frame.width - spine) / frame.width, height: 1)
            right.layer.insertSublayer(words, below: shade)
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 0
            show.toValue = 1
            show.duration = 0.18
            words.add(show, forKey: "show")
            if let through = lifted.through {
                through.opacity = 0
                let hide = CABasicAnimation(keyPath: "opacity")
                hide.fromValue = 1
                hide.toValue = 0
                hide.duration = 0.18
                through.add(hide, forKey: "hide")
            }
        } else {
            right = half(spine, frame.width - spine)
            shade = Self.leafShade(bounds: right.bounds, dark: dark)
            right.layer.addSublayer(shade)
        }
        left.alpha = 0
        if lifted != nil {
            container.insertSubview(left, belowSubview: cover ?? right)
        } else if let cover {
            // The left page comes up through the old one; the leaf rises over it from the spine, so the
            // old page giving way and the leaf opening read as one gesture, with no bare half between.
            container.insertSubview(left, belowSubview: cover)
            container.insertSubview(right, aboveSubview: cover)
        } else {
            container.insertSubview(left, aboveSubview: page)
            container.insertSubview(right, aboveSubview: page)
        }
        readerLog.notice("unfold: the right page swings open (reduce motion \(reduce, privacy: .public), lifted at the bell \(lifted != nil, privacy: .public))")
        // The old page gives way to the new left page through paper, never through each other: the new
        // one starts only once the old has gone (an overlap showed both layouts at half strength).
        let out = UIViewPropertyAnimator(duration: 0.12, curve: .easeIn) { cover?.alpha = 0 }
        let into = UIViewPropertyAnimator(duration: 0.16, curve: .easeOut) { left.alpha = 1 }
        out.addCompletion { _ in
            cover?.removeFromSuperview()
            into.startAnimation()
        }
        out.startAnimation()
        if reduce {
            right.alpha = 0
            shade.opacity = 0
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                UIView.animate(withDuration: 0.25, delay: 0.1, options: .curveEaseOut) { right.alpha = 1 } completion: { _ in c.resume() }
            }
        } else {
            if lifted == nil {
                right.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
                right.layer.position = CGPoint(x: frame.minX + spine, y: frame.midY)
                right.layer.transform = Self.leafAngle(-.pi * 0.47, width: frame.width)
            }
            let flat = Self.leafAngle(0, width: frame.width)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.8
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            fade.fillMode = .both
            fade.isRemovedOnCompletion = false
            // Edge-on at first, the leaf rises as the old page starts to go.
            if lifted == nil {
                right.isHidden = true
                try? await Task.sleep(for: .milliseconds(60))
                right.isHidden = false
            }
            fade.beginTime = CACurrentMediaTime()
            shade.add(fade, forKey: "lift")
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                // A curve that lands, not a spring that settles: a spring's long tail left the words on
                // the leaf visibly keystoned (tilted) for a third of a second on the tall iPad page.
                let timing = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.3, y: 0.55), controlPoint2: CGPoint(x: 0.45, y: 1))
                let swing = UIViewPropertyAnimator(duration: 0.5, timingParameters: timing)
                swing.addAnimations { right.layer.transform = flat }
                swing.addCompletion { _ in c.resume() }
                swing.startAnimation()
            }
        }
        page.alpha = 1
        resumeIfUncovered()
        left.removeFromSuperview()
        right.removeFromSuperview()
        cover?.removeFromSuperview()
    }

    /// The page on screen, start and end from one live read of the web view, in the document it names;
    /// nil while that document is still loading or isn't the navigator's.
    func pageRange() async -> VisibleRange? {
        return await Self.onSpread {
            let navigator = self.navigator // the one on screen now, on each try
            _ = try await navigator.answer(ReaderJS.install)
            guard let location = navigator.currentLocation else { return nil }
            guard let json = try await navigator.answer(ReaderJS.pageRange) as? String,
                  let data = json.data(using: .utf8) else { return nil }
            struct Found: Decodable { var s: Double; var e: Double; var doc: String }
            guard let found = try? JSONDecoder().decode(Found.self, from: data),
                  ScreenPageGeometry.document(found.doc, isChapter: location.href.string) else { return nil }
            return VisibleRange(href: location.href.string, start: found.s, end: max(found.s, found.e))
        }
    }

    /// What's on screen now: the resource, its progression range and the visible text.
    func visibleRange() async -> VisibleRange? {
        return await Self.onSpread {
            let navigator = self.navigator // the one on screen now, on each try
            _ = try await navigator.answer(ReaderJS.install)
            guard let location = navigator.currentLocation else { return nil }
            let text = try await navigator.answer(ReaderJS.visibleText) as? String
            let start = location.locations.progression ?? 0
            let held = self.heldBeneathWords()
            let end = try await navigator.answer(ReaderJS.pageEnd) as? Double
            return VisibleRange(href: location.href.string, start: start, end: max(start, min(1, end ?? start + 0.0001)), text: held ?? text)
        }
    }

    /// The page on screen has loaded and its document has no words at all, only pictures (`ReaderJS.wordless`); false
    /// when it can't be asked.
    func pageIsWordless() async -> Bool {
        let answer = await Self.onSpread {
            try await self.navigator.answer(ReaderJS.wordless) as? Int
        }
        return answer == 1
    }

    /// UI tests: the page on screen draws a picture (`ReaderJS.visiblePicture`), nil when it can't be asked.
    func pictureMeasure() async -> Bool? {
        return await Self.onSpread {
            let navigator = self.navigator // the one on screen now, on each try
            _ = try await navigator.answer(ReaderJS.install)
            return try await navigator.answer(ReaderJS.visiblePicture) as? Bool
        }
    }

    /// UI tests: the web view's own count of the text columns on screen (`ReaderJS.columns`).
    func columnMeasure() async -> String? {
        return await Self.onSpread {
            let navigator = self.navigator // the one on screen now, on each try
            _ = try await navigator.answer(ReaderJS.install)
            return try await navigator.answer(ReaderJS.columns) as? String
        }
    }

    /// What's on screen now, with its start and end from the web view's own columns rather than Readium's last
    /// report, which lags a layout (gatefold#58); as `visibleRange` when the columns can't be read in its chapter.
    func liveVisibleRange() async -> VisibleRange? {
        guard let shown = await visibleRange() else { return nil }
        let chapter = shown.href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? shown.href
        let live: (Double, Double)? = await Self.onSpread {
            guard let json = try await self.navigator.answer(ReaderJS.geometry) as? String,
                  let data = json.data(using: .utf8) else { return nil }
            struct Columns: Decodable { var w: Double; var l: Double; var v: Double; var doc: String? }
            guard let found = try? JSONDecoder().decode(Columns.self, from: data), found.w > found.v + 1 else { return nil }
            if let doc = found.doc, !ScreenPageGeometry.document(doc, isChapter: chapter) { return nil }
            let left = abs(found.l)
            return (left / found.w, min(1, (left + found.v) / found.w))
        }
        guard let (start, end) = live else { return shown }
        return VisibleRange(href: shown.href, start: start, end: max(start, end), text: shown.text)
    }

    /// Where `quote` is in the resource on screen, as a progression; nil when it isn't there.
    func progression(of quote: String) async -> Double? {
        return await Self.onSpread {
            let navigator = self.navigator // the one on screen now, on each try
            _ = try await navigator.answer(ReaderJS.install)
            return try await navigator.answer(ReaderJS.progressionOf(quote)) as? Double
        }
    }

    func progression(ofFragment id: String) async -> Double? {
        return await Self.onSpread {
            let navigator = self.navigator // the one on screen now, on each try
            _ = try await navigator.answer(ReaderJS.install)
            return try await navigator.answer(ReaderJS.progressionOfId(id)) as? Double
        }
    }

    /// The first words on the page the reader is on.
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        await Self.onSpread { try await self.readAnchor() }
    }

    /// The first words on the page beneath a turn that has just moved, at the page's own start in its chapter (the
    /// web view's scroll, not Readium's location, which names the page before until its report comes). A turn into
    /// the next chapter, not yet reported, is named by the chapter on screen, from `chapters` (the reading order).
    func wordsBeneath(chapters: [String]) async -> Locator? {
        await Self.onSpread { () async throws -> Locator? in
            let navigator = self.navigator // the one on screen now, on each try
            guard let (_, words) = try await self.readAnchor(publish: false),
                  let json = try await navigator.answer(ReaderJS.pageRange) as? String,
                  let data = json.data(using: .utf8) else { return nil }
            struct Found: Decodable { var s: Double; var e: Double; var doc: String }
            guard let found = try? JSONDecoder().decode(Found.self, from: data) else { return nil }
            if ScreenPageGeometry.document(found.doc, isChapter: words.href.string) {
                return words.copy(locations: { $0.progression = found.s })
            }
            guard let chapter = chapters.first(where: { ScreenPageGeometry.document(found.doc, isChapter: $0) }),
                  let url = AnyURL(string: chapter) else { return nil }
            return Locator(href: url, mediaType: words.mediaType, locations: .init(progression: found.s), text: words.text)
        }
    }

    /// The page a tap's turn reaches, read before the turn moves, in the layout he turns in: its first words (as a
    /// turn's own read of them), or, turning forward from the chapter's last screen, the next chapter's start, which
    /// is the same place in any layout (`ScreenPageGeometry.chapterOpened`). Nil when the page can't say, or the
    /// layout changed under the read. A turn of the iPad straight after the tap can begin its reflow before the
    /// page beneath has answered (a slow runner, a chapter still loading): this is what the restore puts back then.
    private func pageTurnedTo(forward: Bool, width: CGFloat) async -> Locator? {
        guard let model = weakModel, model.keeper.reflowing == nil, let here = navigator.currentLocation else { return nil }
        let chapter = here.href.string.split(separator: "#", maxSplits: 1).first.map(String.init) ?? here.href.string
        _ = try? await navigator.answer(ReaderJS.install)
        let anchors = model.contents.fragments(in: here.href.string)
        struct Words: Decodable { var highlight: String; var s: Double; var w: Double; var doc: String }
        if let json = try? await navigator.answer(ReaderJS.screenWords(forward ? 1 : -1, contentsAnchors: anchors)) as? String,
           let found = json.data(using: .utf8).flatMap({ try? JSONDecoder().decode(Words.self, from: $0) }),
           abs(found.w - width) < 1, model.keeper.reflowing == nil, navigator.view.bounds.width == width,
           ScreenPageGeometry.document(found.doc, isChapter: chapter) {
            return here.copy(locations: { $0 = .init(progression: found.s) }, text: { $0 = .init(highlight: found.highlight) })
        }
        guard forward, let json = try? await navigator.answer(ReaderJS.geometry) as? String,
              let data = json.data(using: .utf8) else { return nil }
        struct Geometry: Decodable { var w: Double; var l: Double; var v: Double; var doc: String }
        guard let found = try? JSONDecoder().decode(Geometry.self, from: data),
              ScreenPageGeometry.document(found.doc, isChapter: chapter),
              let next = ScreenPageGeometry.chapterOpened(after: chapter, scrollWidth: found.w, scrollLeft: abs(found.l),
                                                          viewportWidth: found.v, readingOrder: model.readingOrderHrefs),
              let url = AnyURL(string: next) else { return nil }
        return Locator(href: url, mediaType: here.mediaType, locations: .init(progression: 0))
    }

    func wordsOnPage() async -> Locator? {
        await Self.onSpread { try await self.readAnchor(publish: false) }?.1
    }

    /// `publish`: the page's heading and Contents entry become the running head's (not for a page still
    /// under a falling leaf, which isn't his page yet).
    private func readAnchor(publish: Bool = true) async throws -> (ReadingAnchor, Locator)? {
        _ = try await navigator.answer(ReaderJS.install)
        guard let location = navigator.currentLocation else { return nil }
        let anchors = weakModel?.contents.fragments(in: location.href.string) ?? []
        let json = try await navigator.answer(ReaderJS.anchorWithGeometry(column: 0, contentsAnchors: anchors)) as? String
        struct Found: Decodable { var highlight: String; var before: String?; var heading: String?; var contents: String? }
        struct Geometry: Decodable { var w: Double; var l: Double; var v: Double; var doc: String? }
        struct Read: Decodable { var a: Found?; var g: Geometry? }
        let read = json.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Read.self, from: $0) }
        let found = read?.a
        if publish {
            weakModel?.heading = found?.heading.map(ReaderJS.tidyHeading)
            weakModel?.contentsFragment = found?.contents
        }
        readerLog.notice("anchor: heading \(found?.heading ?? "none", privacy: .public) contents \(found?.contents ?? "none", privacy: .public) in \(location.href.string, privacy: .public)")
        if LaunchOptions.isUITest {
            // UI tests only, numbers only: where the page's script stands as the words are read, beside Readium's
            // progression, so a place written at 1.0 from a chapter's first words (:466, unconfirmed: a page put a
            // screen past its end) shows its numbers if it comes back on an ordinary run.
            let at = (try? await navigator.answer(ReaderJS.whereThePageStands) as? String) ?? "unread"
            readerLog.notice("anchor numbers: [scrollWidth, scrollX, innerWidth, virtual column] \(at, privacy: .public); Readium progression \(location.locations.progression ?? -1, privacy: .public)")
        }
        // The words' place is the read's own: Readium's report only when it names the spread the words were read on. A
        // report from before the page last moved named the spread before while the script read the words on the next
        // (main run 46762668411, Words3 round 3: Readium 0.16667, the script at 8256 pt), and the two were kept as one.
        var place = location
        if let g = read?.g, g.w > 0, g.v > 0, found != nil {
            let sameFile = g.doc.map { ScreenPageGeometry.document($0, isChapter: location.href.string) } ?? true
            if sameFile, let at = ScreenPageGeometry.placeAsShown(named: location.locations.progression, inShownFile: true,
                                                                  scrollWidth: g.w, scrollLeft: g.l, viewportWidth: g.v) {
                readerLog.notice("anchor: Readium names @\(location.locations.progression ?? -1, privacy: .public), off the spread the words were read on at \(at, privacy: .public); the read's place is theirs")
                place = weakModel?.shownLocator(location, at: at)
                    ?? location.copy(locations: { $0.progression = at; $0.position = nil })
            }
        }
        let anchor = ReadingAnchor(
            href: place.href.string,
            progression: place.locations.progression ?? 0,
            text: found.map { ReaderJS.normalize($0.highlight) }
        )
        let locator = place.copy(text: {
            $0 = Locator.Text(after: nil, before: found?.before, highlight: found?.highlight)
        })
        return (anchor, locator)
    }

    /// Runs `body`'s scripts on the spread on screen. A script whose spread was replaced while it waited
    /// (a reflow, a jump), or that found no spread at all, throws `SpreadChanged` (gatefold#109): it never
    /// ran, and an answer taken from the next script, on another spread, would mix two pages. So `body` runs
    /// again from its start, on the spread that replaced it. Readium makes that spread on its next turn and
    /// each script waits for it to load, so the retry waits on the page, not on a clock. At most `attempts`
    /// runs: nil if the spread changed under every one.
    static func onSpread<T>(_ attempts: Int = 8, _ body: () async throws -> T?) async -> T? {
        for _ in 0..<attempts {
            do {
                return try await body()
            } catch is SpreadChanged {
                await Task.yield()
            } catch {
                return nil
            }
        }
        readerLog.notice("script: no spread answered in \(attempts, privacy: .public) runs (it changed each time, or there is none)")
        return nil
    }

    // MARK: EPUBNavigatorDelegate

    /// A tablet page takes Apple Books' bands above and below the words (`TabletPage`); a phone keeps
    /// Readium's own (the configured insets, or the notch's). A scrolling page that stays at the screen's top
    /// (`PageSafeArea.placing`) adds the room its first line needs below the camera to the top one.
    ///
    /// Never an inset across: a scrolling page takes this inset as its scroll view's, and one at the side (Readium's
    /// own takes the window's whole safe area, so the folded Duo's status column, or a phone on its side) gave the page
    /// room to pan sideways, cutting off the start of every line (Ari, 2026-11-27). The page's margins clear the sides.
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        let traits = self.navigator.view.traitCollection
        let clearance = weakModel?.layout.textTopClearance ?? 0
        guard traits.horizontalSizeClass == .regular, traits.verticalSizeClass == .regular,
              let bands = TabletPage.bands(pageHeight: self.navigator.view.bounds.height) else {
            if weakModel?.tabletBands != nil { weakModel?.tabletBands = nil }
            // A fixed-layout book keeps Readium's own inset: its page is a picture fitted to the screen, not a column.
            guard publication.metadata.layout != .fixed else { return nil }
            var inset = readiumPhoneInset()
            inset.top += clearance
            inset.bottom = max(inset.bottom, footRoom)
            return inset
        }
        if weakModel?.tabletBands != bands { weakModel?.tabletBands = bands }
        return UIEdgeInsets(top: bands.top + clearance, left: 0, bottom: max(bands.bottom, footRoom), right: 0)
    }

    /// Room a scrolling page keeps at its foot for the Back pill floating over it (`ReaderModel.footRoom`). A page of
    /// pages never takes it: the pill floats over the page, which keeps its size.
    private var footRoom: CGFloat {
        guard let model = weakModel, model.scrollsReflowable else { return 0 }
        return model.footRoom
    }

    /// Readium's own inset for a reflowable phone page, as `EPUBNavigatorViewController.spreadViewContentInset` works it out.
    /// Top and bottom only: see `navigatorContentInset`.
    private func readiumPhoneInset() -> UIEdgeInsets {
        let view = navigator.view!
        var inset = view.window?.safeAreaInsets ?? .zero
        inset.left = 0
        inset.right = 0
        let sizeClass = view.traitCollection.verticalSizeClass
        let configured = Self.contentInsets[sizeClass] ?? Self.contentInsets[.regular] ?? (top: 0, bottom: 0)
        inset.top = max(inset.top, configured.top)
        inset.bottom = max(inset.bottom, configured.bottom)
        return inset
    }

    /// A scrolling page's clearance changed with no new settings (the camera reported late, the Back pill came or
    /// went): Readium sets a scrolling page's inset only as settings apply, so the live pages take it now, the way
    /// Readium sets it.
    func refreshScrollInset() {
        guard let model = weakModel, model.scrollsReflowable else { return }
        let inset = navigatorContentInset(navigator) ?? readiumPhoneInset()
        func walk(_ v: UIView) {
            if let web = v as? WKWebView {
                let scroll = web.scrollView
                if scroll.contentInset != inset {
                    // A page resting at its top keeps its first line at the top of the new inset.
                    let atTop = abs(scroll.contentOffset.y + scroll.contentInset.top) < 1
                    scroll.contentInset = inset
                    if atTop { scroll.contentOffset.y = -inset.top }
                }
            } else { v.subviews.forEach(walk) }
        }
        walk(navigator.view)
    }

    /// A link in the book (a contents page, a cross-reference) jumps like the contents sheet does:
    /// the old page stays, dimmed, until the new one has loaded, and Back returns.
    func navigator(_ navigator: VisualNavigator, shouldNavigateToLink link: ReadiumShared.Link) -> Bool {
        guard let model = weakModel else { return true }
        if LaunchOptions.isUITest { linksFollowed += 1; publishTurnZoneProbe() }
        Task { await model.follow(link) }
        return false
    }

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        guard let model = weakModel else { return }
        if navigator === self.navigator { staleReportArrived?(locator); signMayChange() }
        if navigator === self.navigator, let asked = askedAgainAt {
            askedAgainAt = nil
            readerLog.notice("place: Readium reported again \(ReaderModel.ms(since: asked), privacy: .public) ms after it was asked (\(ReaderModel.placeTag(locator), privacy: .public))")
        }
        // A move lays out new spreads beside the page, each with a load of its own.
        if navigator === self.navigator { lookSoon() }
        // A page that said it didn't load says so while it is in view, and only then.
        if navigator === self.navigator, stalledLoads.anySaysItDidntLoad { showLoadMessageIfDue() }
        if LaunchOptions.isUITest, navigator === self.navigator { notePageWebView() }
        if navigator === self.navigator { jumpMayHaveMoved() }
        if let until = losingReportsUntil, ContinuousClock.now < until {
            readerLog.notice("UI test: Readium's report of \(ReaderModel.placeTag(locator), privacy: .public) lost as the leaf lays back")
            return
        }
        if model.location == nil { readerLog.notice("open: navigator reports a place after \(Date().timeIntervalSince(model.openedAt), privacy: .public) s") }
        takeReport()
        Task { await model.locationDidChange(locator, duringTurn: isTurning) }
    }

    /// What the host refreshes from a report of the page: panning, the text band, the neighbouring pages and the map of
    /// what a tap reaches. Readium's own reports come here, and so does a page the reader reports as it stands
    /// (`ReaderModel.reportPageAsItStands`), so the two can't drift apart.
    func takeReport() {
        disablePanningIfNeeded()
        publishTextBand()
        if !readyLeaf.holds(key: leafKey()) { readyLeaf.drop(.moved) }
        if !isTurning { readNeighboursSoon(); refreshHitMap() }
    }

    // MARK: Turn-zone taps

    private func turnZoneVerdict(at point: CGPoint) -> TurnZoneCatch.Verdict {
        guard let model = weakModel else { return .page(.noMap) }
        return TurnZoneCatch.verdict(at: point, viewWidth: navigator.view.bounds.width, spread: model.layout.columns == .two,
                                     map: hitMap, key: hitMapKey(), selecting: navigator.currentSelection != nil,
                                     voiceOver: UIAccessibility.isVoiceOverRunning, scrolling: model.pageTurn == .scroll)
    }

    /// The page a hit map was read on: the place, the width and the reflow (`neighbourKey`), and the highlights.
    private func hitMapKey() -> String? {
        neighbourKey(width: navigator.view.bounds.width).map { "\($0) d\(decorationSerial) m\(moveSerial)" }
    }

    /// A page on screen says its content moved: links may stand elsewhere. The page keeps every tap until a new map is
    /// read, as after a highlight's change. A page off screen (a chapter loading beside this one) changes no map.
    private func pageMoved(_ web: WKWebView) {
        guard TurnZoneTaps.isOnScreen(web, in: navigator.view) else { return }
        moveSerial += 1
        // And it may look different with nothing moved (a picture that arrived late): its leaf is made again once the
        // map is read again.
        readyLeaf.drop(.pageChanged)
        readHitMapSoon()
    }

    /// Highlights or an underline came or went: what a tap must reach has moved. The map on hand no longer matches
    /// (its key has the old serial), so the page keeps every tap until the new one is read. Readium draws the change
    /// from a task of its own; the read waits for that task's scripts to be sent, and then (in the page) for its frame.
    func decorationsChanged() {
        decorationSerial += 1
        // Highlights his or synced from another device: the leaf is made again with them once they are drawn.
        readyLeaf.drop(.highlights)
        readHitMapSoon()
    }

    /// Reads the map again once Readium's or the page's own change has been drawn.
    private func readHitMapSoon() {
        hitMapRead?.cancel()
        hitMapRead = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            self?.refreshHitMap()
        }
    }

    /// Reads where the page's links and highlights are, once the page is still, and makes each web view's single
    /// tap wait on the turn zones' (a chapter's web view is new as it comes near).
    private func refreshHitMap() {
        hitMapRead?.cancel()
        // A scrolled book's taps turn nothing, so its map is never asked for.
        guard !isTurning, weakModel?.pageTurn != .scroll, let key = hitMapKey() else { return }
        hitMapRead = Task { [weak self] in
            guard let view = self?.navigator.view else { return }
            let rects = await TurnZoneTaps.readHitMap(in: view, watch: self?.pageMoveWatch, calls: self?.pageCalls)
            guard let self, !Task.isCancelled, !self.isTurning, self.hitMapKey() == key else { return }
            self.turnZoneTaps.bindWebViews(in: self.navigator.view)
            self.hitMap = rects.map { TurnZoneCatch.HitMap(key: key, rects: $0.map(\.rect)) }
            self.inBookLinks = rects?.filter(\.inBook).map(\.rect) ?? []
            if LaunchOptions.isUITest { self.publishTurnZoneProbe() }
            // The page has laid out and been still two frames: its next turn's leaf can be made now.
            self.makeLeafIfIdle()
            if LaunchOptions.lateImage { self.lateImageStep() }
        }
    }

    /// UI tests (`-GatefoldLateImage`): 0 until the late image is placed, 1 until its picture arrives, then 2.
    private var lateImageStage = 0
    /// UI tests: the leaves kept when the late image was placed, so its picture waits for a leaf made after that.
    private var lateImageKeptAtPlace = 0

    /// UI tests: the late image's next step, on a settled page whose map was just read: placed the first time, its picture
    /// the next, once that page's leaf is ready (`ReaderJS.lateImagePlace`, `lateImageArrive`).
    private func lateImageStep() {
        guard lateImageStage < 2, !isTurning, pageSettled, let web = Self.webViewOnScreen(in: navigator.view) else { return }
        // Placed once the book is open in front and a leaf is ready, as its placing moves the page (verify run 47504200927
        // placed it in the book opened behind the shelf, and the open's last move made the leaf again after its picture
        // came). Its picture arrives once a leaf has been made since it was placed, without the picture.
        guard let model = weakModel, model.pageReady, !model.isWarming, readyLeaf.holds(key: leafKey()),
              lateImageStage == 0 || readyLeaf.counts.kept > lateImageKeptAtPlace else { return }
        let stage = lateImageStage
        lateImageStage += 1
        if stage == 0 { lateImageKeptAtPlace = readyLeaf.counts.kept }
        web.evaluateJavaScript(stage == 0 ? ReaderJS.lateImagePlace : ReaderJS.lateImageArrive) { [weak self] result, _ in
            MainActor.assumeIsolated {
                let said = result as? String ?? "nothing"
                readerLog.notice("UI test: the late image \(stage == 0 ? "placed" : "picture arrived", privacy: .public): \(said, privacy: .public)")
                self?.markForTest("reader.lateImage", said)
                // Where it is, so the log shows it in view.
                web.evaluateJavaScript(ReaderJS.lateImageWhere) { at, _ in
                    readerLog.notice("UI test: the late image is at \(at as? String ?? "?", privacy: .public) (x y w h in the view's w h, its picture complete, its width)")
                }
            }
        }
    }

    /// For UI tests: "caught <n> page <n> followed <n>", and where a link in the book sits wholly in a turn zone (the centre of
    /// the first, as fractions of the window, "x y"), so a test can tap it.
    private func publishTurnZoneProbe() {
        guard let model = weakModel, let window = navigator.view.window else { return }
        let width = navigator.view.bounds.width
        let spread = model.layout.columns == .two
        // A spot on one of the book's own links that lies in a turn zone, a few points inside the link.
        let spot: CGPoint? = hitMap == nil ? nil : inBookLinks.lazy.compactMap { r -> CGPoint? in
            guard r.width > 6, r.height > 4, self.navigator.view.bounds.contains(r) else { return nil }
            let x = stride(from: r.minX + 3, through: r.maxX - 3, by: 2).first {
                TapZones.zone(x: $0, viewWidth: width, spread: spread) != .middle
            }
            return x.map { CGPoint(x: $0, y: r.midY) }
        }.first
        let at = spot.map { navigator.view.convert($0, to: window) }
            .map { String(format: "%.4f %.4f", $0.x / window.bounds.width, $0.y / window.bounds.height) } ?? ""
        model.turnZoneProbe = "caught \(turnZoneTaps.caughtCount) page \(turnZoneTaps.pageCount) followed \(linksFollowed)"
        model.turnZoneLinkProbe = at
    }

    /// What `neighbours` were read on: the page (its chapter and place), the width, and the reflow (a new text size
    /// or a rotation lays out again). Nil while a reflow lays out.
    private func neighbourKey(width: CGFloat) -> String? {
        guard let model = weakModel, model.keeper.reflowing == nil, let here = navigator.currentLocation else { return nil }
        return "\(here.href.string)@\(here.locations.progression ?? -1) w\(width) r\(model.reflowSerial)"
    }

    /// Reads `neighbours` once the page has sat still half a second: not under a turn, a veil or a reflow, and only
    /// kept if the page and layout are still the ones read on.
    private func readNeighboursSoon() {
        neighbourRead?.cancel()
        neighbours = nil
        neighbourRead = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled, !self.isTurning, self.veil == nil else { return }
            let width = self.navigator.view.bounds.width
            guard let key = self.neighbourKey(width: width) else { return }
            let forward = await self.pageTurnedTo(forward: true, width: width)
            let back = await self.pageTurnedTo(forward: false, width: width)
            guard !Task.isCancelled, !self.isTurning, self.neighbourKey(width: width) == key else { return }
            self.neighbours = (key, forward, back)
        }
    }

    /// Readium made a spread: the reader's page-start scripts (`ReaderJS.pageStartScripts`), then its test scripts.
    func navigator(_ navigator: EPUBNavigatorViewController, setupUserScripts userContentController: WKUserContentController) {
        guard navigator === self.navigator else { return }
        for source in ReaderJS.pageStartScripts {
            userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if let lose = LaunchOptions.loseMoveReport {
            let stale = Double(lose)
            userContentController.addUserScript(WKUserScript(source: ReaderJS.loseMoveReport(stale: stale, held: LaunchOptions.forceRevealDuringStaleWait), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            readerLog.notice("UI test: this spread's first report of a place past its start is \(stale.map { "reported as @\($0)" } ?? "lost", privacy: .public) (GatefoldLoseMoveReport)")
        }
        if LaunchOptions.loseTurnReport {
            userContentController.addUserScript(WKUserScript(source: ReaderJS.loseReportsWhenAsked, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        model.errorMessage = "This page got itself in a tangle. Try turning again?"
    }

    func navigator(_ navigator: Navigator, didFailToLoadResourceAt href: RelativeURL, withError error: ReadError) {
        model.errorMessage = "Part of this book couldn't be loaded."
    }

    // MARK: Taps

    /// A tap in the margin beside the page (`ReaderScreen`'s side strips), at `point` in the page's coordinates:
    /// outside its bounds, so it never reaches the page's own tap observer (gatefold#536).
    func marginTapped(at point: CGPoint) {
        weakModel?.noteInteraction() // as a touch on the page counts (`TouchNoticer`)
        _ = handleTap(at: point)
    }

    /// Catches a tap while a reflow hides the page (`PageTap.hostCatches`).
    private weak var hiddenPageTaps: UITapGestureRecognizer?

    /// A tap that reached no page because a reflow hides it: answered as a tap on the page, at the same point in the
    /// page's coordinates. A tap at the edge turns, as a key does mid-reflow, and the restore gives way to that move.
    @objc private func hiddenPageTapped(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended else { return }
        readerLog.notice("tap: on the reader while a reflow hides the page; answered as the page's")
        weakModel?.noteInteraction() // as a touch on the page counts (`TouchNoticer`)
        _ = handleTap(at: tap.location(in: navigator.view))
    }

    private func handleTap(at point: CGPoint) -> Bool {
        let width = navigator.view.bounds.width
        let zone = TapZones.zone(x: point.x, viewWidth: width, spread: model.layout.columns == .two)
        // While a jump's veil is up the page beneath is on its way somewhere: a tap then would turn
        // from wherever the jump has got to, and the place he chose is lost.
        let answer = PageTap.answer(zone: zone, controlsUp: model.chromeVisible, scroll: model.pageTurn == .scroll,
                                    veiled: veil != nil || jumpStarting)
        guard answer != .veil else {
            // Logged, so a tap that does nothing still leaves a trace (gatefold#304's swallowed taps).
            // A veil he taps lets go onto words or Readium's spinner: the page and his taps are his again, and the jump
            // goes on behind it. The model lets go of its watch within a beat (its own record of the let-go); not while
            // the old page is still being pictured, before any veil is up, whose watch hasn't begun. Over a bare page it
            // holds (`JumpLanding.letsGo`), and his tap brings up the controls instead, or puts them away: the tap is
            // answered, and he can go elsewhere.
            let holds = veil != nil && !JumpLanding.letsGo(onto: pageShowsNow)
            readerLog.notice("tap: under a jump's veil at x \(Int(point.x), privacy: .public) of \(Int(width), privacy: .public); no turn\(self.veil == nil ? ", no controls" : holds ? "; the veil holds over a bare page, the controls \(self.model.chromeVisible ? "go" : "come up")" : "; the veil lets go", privacy: .public)")
            if veil != nil { weakModel?.veilTapped() }
            if holds { model.controlsTapped(visible: !model.chromeVisible) }
            return true
        }
        let sinceUp = model.chromeVisible ? controlsUpAt.map { ", up \(Int(Date().timeIntervalSince($0) * 1000)) ms" } ?? "" : ""
        readerLog.notice("tap: \(zone.rawValue, privacy: .public) at x \(Int(point.x), privacy: .public) y \(Int(point.y), privacy: .public) of \(Int(width), privacy: .public), controls \(self.model.chromeVisible, privacy: .public)\(sinceUp, privacy: .public)")
        switch answer {
        case .veil: break
        case .turn(let forward): turn(forward: forward)
        case .controls(let up):
            // Timed from a tap on the middle of a paged book, for the log's "up N ms".
            if up, model.pageTurn != .scroll { controlsUpAt = Date() }
            model.controlsTapped(visible: up)
        }
        return true
    }

    // MARK: Turning

    @discardableResult
    func turn(forward: Bool) -> Bool {
        turn(forward: forward, dragBegunWaiting: false)
    }

    /// `dragBegunWaiting`: the turn of a drag begun while a turn would wait (`panWaits`), now he has let go.
    @discardableResult
    private func turn(forward: Bool, dragBegunWaiting: Bool) -> Bool {
        if turnWaitsForReadium(forward: forward, dragBegunWaiting: dragBegunWaiting) { return true }
        return startTurn(forward: forward, overVeil: false)
    }

    /// A turn he asks for while Readium is busy, or while his jump is held (`TurnGate.waitsForReadium`): Readium would
    /// refuse it, and he'd see nothing or the end leaf. It replaces the held jump and goes once Readium is idle, as a
    /// refused jump does (`RefusedJumps`), within the veil's limit. True when it waits.
    private func turnWaitsForReadium(forward: Bool, dragBegunWaiting: Bool = false) -> Bool {
        let held = refusedJumps.isHolding
        guard model.pageTurn != .scroll,
              TurnGate.liftedDragWaits(begunWaiting: dragBegunWaiting, holdingHisJump: held, readiumBusy: navigator.isNavigating,
                                       turning: isTurning, veiled: veil != nil, jumpStarting: jumpStarting) else { return false }
        let why = held ? "his jump held, which it replaces" : dragBegunWaiting ? "his drag began while it waited" : "busy"
        readerLog.notice("turn: \(forward ? "forward" : "back", privacy: .public) waits for Readium (\(why, privacy: .public))")
        Task { [weak self] in
            let outcome = await self?.sendHis(.turn, limit: JumpLanding.veilLimit) { [weak self] in
                guard let self, !self.navigator.isNavigating else { return false }
                self.deferredSwipe?.add(.turn)
                // The jump it replaced lets its veil go: the turn doesn't wait on that.
                return self.startTurn(forward: forward, overVeil: true)
            }
            if outcome?.went != true { self?.endDeferredSwipe() }
        }
        return true
    }

    private func startTurn(forward: Bool, overVeil: Bool) -> Bool {
        guard TurnGate.starts(turning: isTurning, veiled: veil != nil && !overVeil, jumpStarting: jumpStarting) else { return true }
        switch model.pageTurn {
        case .scroll:
            return false
        case .slide:
            turnInput = .tap
            isTurning = true
            Task {
                let moved = await arrivalTurn { forward ? await self.navigator.goForward(options: .init(animated: true)) : await self.navigator.goBackward(options: .init(animated: true)) }
                isTurning = false
                if moved { weakModel?.userTurnedPage() } else if forward { weakModel?.reachedEnd() }
                if moved, Self.probesLanding { let drawn = liveWebFrames(); Task { await reportLanding(drawn: drawn) } }
            }
        case .curl, .fade:
            // UI tests: from his first tap's turn on, Readium hears nothing of where the page is. Sent before the turn
            // moves the page, so it reaches the page first.
            if LaunchOptions.loseTurnReport, !reportsLostForTest {
                reportsLostForTest = true
                readerLog.notice("UI test: Readium hears no more of where the page is, from this turn on (GatefoldLoseTurnReport)")
                Task { _ = await navigator.evaluateJavaScript(ReaderJS.loseReportsFromNow) }
            }
            Task { await animatedTurn(forward: forward, from: nil) }
        }
        return true
    }

    /// A whole turn without a finger: lift from the lower corner and sweep across.
    private func animatedTurn(forward: Bool, from finger: CGPoint?) async {
        guard await prepareTurn(forward: forward, startingAt: finger ?? CGPoint(x: view.bounds.width, y: view.bounds.height * 0.86), committed: true) else { return }
        // A tap's turn has let go as it starts: Readium is on the page beneath, and leaving now leaves it.
        weakModel?.turnCommitted()
        // The same leaf as a drag: the corner lifts up and in first, so the page bends as a cylinder
        // rather than folding along a flat vertical strip, then sweeps over.
        if curl.style == .curl, !(weakModel?.reduceMotion ?? false) {
            let w = curl.size.width, h = curl.size.height
            let lift = CGPoint(x: forward ? w * 0.80 : w * 0.20, y: h * 0.80)
            if curl.drawnByMetal {
                curl.fly(to: lift, along: CurlTiming.Curve(c1x: 0, c1y: 0, c2x: 0.58, c2y: 1, duration: 0.12))  // SwiftUI's easeOut
            } else {
                withAnimation(.easeOut(duration: 0.12)) { curl.finger = lift }
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        await finish(complete: true, velocity: 0)
    }

    /// Snapshots the current page, moves the navigator underneath the overlay and snapshots the
    /// destination. Returns false at the start or end of the book.
    /// `committed`: a tap's turn, which has let go as it starts. Its page's words are read as soon as Readium is on
    /// the page beneath, before it is pictured, so a turn of the iPad straight after the tap finds his turn under
    /// way and its page's words read in the layout he turned in (gatefold#534).
    private func prepareTurn(forward: Bool, startingAt point: CGPoint, committed: Bool = false) async -> Bool {
        guard !isTurning, weakModel != nil else { return false }
        if LaunchOptions.rbTurnProbe { RBTurnProbe.begin() }
        // The leaf made once the page settled, if it shows this page (`makeLeafIfIdle`). Taken before the turn begins,
        // which lets any other go; a selection shows on the page, so a page with one is pictured as it is.
        let ready = readyLeaf.take(key: navigator.currentSelection == nil ? leafKey() : nil)
        noteLeaf()
        // Whether his tap came while the leaf was pictured, for the counts: CI's turns can't say how often a reader's do.
        turnLeaf = ready != nil ? .ready : leafMaking != nil ? .making : .absent
        turnInput = committed ? .tap : .swipe
        isTurning = true
        turnsBegun += 1
        heldBeneath = nil
        liftedFrom = weakModel?.lastReport ?? navigator.currentLocation
        liftedScrollX = Self.webViewOnScreen(in: navigator.view)?.scrollView.contentOffset.x
        let t0 = ContinuousClock.now
        let size = navigator.view.bounds.size
        // The page a tap's turn reaches: read as this page sat still (`neighbours`), else now, before the turn moves,
        // while the page is pictured.
        let known = committed
            ? neighbours.flatMap { $0.key == neighbourKey(width: size.width) ? (forward ? $0.forward : $0.back) : nil } : nil
        let turnedTo = committed && known == nil ? Task {
            if let hold = LaunchOptions.holdTurnedToRead { try? await Task.sleep(for: .seconds(hold)) }
            return await pageTurnedTo(forward: forward, width: size.width)
        } : nil
        // The page on screen now; a black or bare capture (seen in spreads) is retried.
        let turnPost = turnSignposts.makeSignpostID()
        let pictureTop = turnSignposts.beginInterval("turn: picture the page", id: turnPost)
        let top: UIImage, topFrame: CGRect?
        if let ready {
            (top, topFrame) = (ready.image, ready.frame)
            if LaunchOptions.checksLeaf { await checkLeaf(ready) }
        } else {
            (top, topFrame) = (await renderedSnapshot(afterChange: false), nil)
        }
        turnSignposts.endInterval("turn: picture the page", pictureTop)
        lastTurnForward = forward
        readerLog.notice("turn: \(forward ? "forward" : "back", privacy: .public) page pictured at \(ReaderModel.ms(since: t0), privacy: .public) ms\(ready == nil ? "" : " (its leaf was ready)", privacy: .public)")
        curl.size = size
        curl.style = model.pageTurn == .fade ? .fade : .curl
        curl.isSpread = model.layout.posture == .spread
        curl.mirrored = !forward
        curl.paper = model.theme.background
        curl.ink = model.theme.text
        curl.isDark = model.theme.palette.isDark
        curl.top = top
        curl.topFrame = topFrame
        curl.beneath = nil
        curl.beneathFrame = nil
        curl.fade = 0
        let cornerY: CGFloat = point.y > size.height / 2 ? size.height : 0
        // The corner is always on the leaf's outer edge (mirrored when turning back).
        curl.corner = CGPoint(x: forward ? size.width : 0, y: cornerY)
        curl.finger = curl.corner
        if LaunchOptions.checksTopFrame { checkTopFrame() }
        if LaunchOptions.metalCurl { turnDrawnByMetal = await drawsOnMetal(top) }
        turnDrawn = turnDrawnByMetal ? .metal : curl.style == .fade ? .fade : .swiftui
        if LaunchOptions.judgesTurns { judgeTurn(forward: forward) }
        curl.isActive = true
        if turnDrawnByMetal { metalCurlView.begin() }
        if LaunchOptions.rbTurnProbe { RBTurnProbe.curlShows() }
        startFilmstrip()
        await nextFrame()

        let chapterBefore = navigator.currentLocation?.href.string.split(separator: "#").first
        var reached = known
        if reached == nil { reached = await turnedTo?.value }
        if committed {
            readerLog.notice("turn: the page it reaches read before it moves: \(reached == nil ? "none" : reached?.text.highlight != nil ? "its words" : "the next chapter's start", privacy: .public)\(known != nil ? " (read as the page sat still)" : "", privacy: .public)")
        }
        let moveBeneath = turnSignposts.beginInterval("turn: move beneath", id: turnPost)
        judgedTurn?.moveSent = true
        let moved = await arrivalTurn {
            forward
                ? await self.navigator.goForward(options: .init(animated: false))
                : await self.navigator.goBackward(options: .init(animated: false))
        }
        turnSignposts.endInterval("turn: move beneath", moveBeneath)
        readerLog.notice("turn moved=\(moved, privacy: .public) at \(ReaderModel.ms(since: t0), privacy: .public) ms")
        guard moved, weakModel != nil else {
            curl.reset()
            isTurning = false
            // Past the last page there is no page: there is the end leaf.
            if forward, let model = weakModel { model.reachedEnd() } else {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.4)
            }
            return false
        }
        // A tap's turn is his from here: Readium is on the page beneath, laid out as he turned it.
        if committed { weakModel?.turnMovedBeneath(reaching: reached) }
        if LaunchOptions.holdLayBackScroll != nil {
            let words = try? await navigator.answer(ReaderJS.visibleText) as? String
            heldBeneath = HeldBeneath(words: words, x: Self.webViewOnScreen(in: navigator.view)?.scrollView.contentOffset.x ?? 0)
        }
        // UI tests: the leaf waits before it falls, so a turn of the iPad sent straight after the tap begins while
        // the turn is under way, every time (gatefold#534).
        if committed, let hold = LaunchOptions.holdTapTurnLanding { try? await Task.sleep(for: .seconds(hold)) }
        // UI tests: the first turn's chapter loads as slowly as a cold page process on CI's simulator (gatefold#783).
        if turnsPictured == 0, let looks = LaunchOptions.holdFirstTurnLoadLooks, looks > 0 { holdLoadForTest(looks: looks) }
        // Wait until the destination has painted and stopped changing (a spread lays out two
        // columns; caught halfway it ghosts).
        let pictureBeneath = turnSignposts.beginInterval("turn: picture the page beneath", id: turnPost)
        let beneath = await turnBeneathPicture(wholeBecause: curl.isSpread ? "a spread" : nil)
        // From the tap to the page beneath pictured: until then the leaf lies flat over the page he turned.
        let beneathMs = ReaderModel.ms(since: t0)
        curl.beneathFrame = beneath.frame
        curl.beneath = beneath.image
        if turnDrawnByMetal, LaunchOptions.checksMetalCurl { checkMetalCurl("the page beneath") }
        readerLog.notice("turn: its pictures hold \(Self.pictureBytes(top), privacy: .public) (leaf) and \(Self.pictureBytes(beneath.image), privacy: .public) (beneath)")
        turnPicturedBeneath()
        turnSignposts.endInterval("turn: picture the page beneath", pictureBeneath)
        beneathFrames = lastSnapshotFrames
        // Counted from the tap, not after it: a test's tap waits for the app to go idle, which hides the wait.
        // Judged once the page beneath has painted, when the navigator mostly reports the chapter it shows: onto a
        // chapter kept ready (`prepareNextChapter`) the page can paint first, so tests judge a crossing by the file shown.
        let crossed = navigator.currentLocation?.href.string.split(separator: "#").first != chapterBefore
        turnsPictured += 1
        readerLog.notice("turn: \(self.turnsPictured, privacy: .public) waited \(self.lastSnapshotLooks, privacy: .public) looks for the page beneath, \(crossed ? "into another chapter" : "within the chapter", privacy: .public)")
        if LaunchOptions.isUITest { weakModel?.turnWaitProbe = "\(turnsPictured) \(lastSnapshotLooks) \(crossed ? 1 : 0) \(beneathMs)" }
        #if DEBUG
        if ProcessInfo.processInfo.environment["GATEFOLD_DUMP_SNAPSHOTS"] != nil || UserDefaults.standard.bool(forKey: "GatefoldDumpSnapshots") {
            let dir = URL.temporaryDirectory
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            try? top.pngData()?.write(to: dir.appending(path: "snap-\(stamp)-top.png"))
            try? curl.beneath?.pngData()?.write(to: dir.appending(path: "snap-\(stamp)-beneath.png"))
        }
        #endif
        return true
    }

    private func finish(complete: Bool, velocity: CGFloat) async {
        if complete { weakModel?.turnCommitted() }
        let landing = CurlTiming.landing(isSpread: curl.isSpread)
        let duration = complete ? landing.duration : 0.3
        let settle = complete && curl.isSpread && curl.style == .curl && Self.probesLanding ? watchSettle(forward: !curl.mirrored) : nil
        let landState = turnSignposts.beginInterval("turn: land", id: turnSignposts.makeSignpostID())
        defer { turnSignposts.endInterval("turn: land", landState) }
        if curl.style == .fade {
            withAnimation(.easeInOut(duration: 0.22)) { curl.fade = complete ? 1 : 0 }
            try? await Task.sleep(for: .milliseconds(240))
        } else {
            let target = complete ? turnedTarget() : curl.corner
            if LaunchOptions.rbTurnProbe { RBTurnProbe.landing() }
            // The overlay lifts when the leaf has landed, not on a timer: on a busy device a timer
            // can end the turn with the leaf still beside the page, and the page then snaps in.
            // A timer a little past the curve's end backs it up, in case the completion never comes
            // (the book closed or the view left the window mid-turn); whichever is first resumes.
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                var resumed = false
                let resume = { if !resumed { resumed = true; c.resume() } }
                if curl.drawnByMetal {
                    // The Metal layer flies the finger along the same curve, and says when it lands.
                    let curve = complete ? landing : CurlTiming.Curve(c1x: 0.3, c1y: 0.1, c2x: 0.25, c2y: 1, duration: duration)
                    curl.fly(to: target, along: curve) { [weak self] in
                        if complete { self?.deferredSwipe?.add(.landed); self?.judgedTurn?.frames.add(.landed) }
                        resume()
                    }
                } else {
                    withAnimation(complete ? landing.animation : .timingCurve(0.3, 0.1, 0.25, 1, duration: duration), completionCriteria: .removed) {
                        curl.finger = target
                    } completion: { [weak self] in
                        // UI tests: the landing itself, not the timer backing it up, says a deferred swipe's turn finished.
                        if complete { self?.deferredSwipe?.add(.landed); self?.judgedTurn?.frames.add(.landed) }
                        resume()
                    }
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(duration + 0.25))
                    resume()
                }
            }
        }
        if !complete {
            weakModel?.dragDidNotTurn()
            if LaunchOptions.loseLayBackReport {
                try? await Task.sleep(for: .seconds(1))
                losingReportsUntil = .now + .seconds(1)
            }
            // Put the navigator back where it was before lifting the overlay. Readium refuses a move while it is still
            // on another (`EPUBNavigatorViewController.State`); left there, the overlay lifts on the page beneath and
            // the brush has turned it. It is asked again until it goes back.
            dropArrival()
            if let hold = LaunchOptions.holdLayBackScroll, let held = heldBeneath {
                // Its offset is taken now, with Readium still on the page beneath and the leaf down. Taken as the turn
                // moved, WebKit's scroll view could still be on the page lifted from: on main's iPad (run 46736408045)
                // it reached the page beneath 269 ms after the move, so the hold said the page was back at once.
                let x = Self.webViewOnScreen(in: navigator.view)?.scrollView.contentOffset.x ?? held.x
                heldBeneath?.x = x
                heldBeneath?.until = .now + .seconds(hold)
                heldBeneath?.pageUntil = .now + .seconds(hold + (LaunchOptions.holdLayBackPage ?? 0))
                readerLog.notice("UI test: the laid-back page reads as the page beneath for \(hold, privacy: .public) s (GatefoldHoldLayBackScroll): the page beneath at \(Double(x), privacy: .public) pt (\(Double(held.x), privacy: .public) as the turn moved), lifted from \(self.liftedScrollX.map { "\(Double($0))" } ?? "unknown", privacy: .public)")
            }
            var laidBack = false
            for attempt in 1...Self.layBackTries {
                laidBack = curl.mirrored
                    ? await navigator.goForward(options: .init(animated: false))
                    : await navigator.goBackward(options: .init(animated: false))
                if laidBack { break }
                readerLog.notice("turn: the leaf laid back but Readium stayed on the page beneath (try \(attempt, privacy: .public) of \(Self.layBackTries, privacy: .public))")
                try? await Task.sleep(for: .milliseconds(150))
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        let uncovered = curl.beneath, uncoveredFrame = curl.beneathFrame
        curl.reset()
        isTurning = false
        stopFilmstrip()
        if complete, Self.probesLanding {
            let drawn = beneathFrames
            Task { await reportLanding(drawn: drawn, image: uncovered, frame: uncoveredFrame) }
        }
        settle?.landed = .now
        // Record the place once the turn has landed, not while the overlay hid it. A turn that sprang
        // back is no move: just take the anchor again from the page that's showing.
        if complete {
            weakModel?.userTurnedPage()
        } else if weakModel != nil {
            // The anchor is taken again in `remeasureLaidBack`, once the page is back: read now, it can be the page
            // beneath's words (run 46805826419), and the anchor from before the brush is his page's until then.
            let from = liftedFrom, turn = turnsBegun
            Task { await placeLaidBack(from: from, turn: turn) }
            let x = liftedScrollX
            Task { await remeasureLaidBack(scrollX: x, turn: turn) }
        }
    }

    /// Once the web view's scroll view, and then the page's own script, are back on the page the leaf lifted from, the
    /// page's words, and whether a bookmark marks it, are read again, and his anchor taken again, with no report of the
    /// page to wait for. The scroll view alone isn't enough: on main's iPad (run 46805826419) it came back 593 ms after
    /// the lay-back while the page's script still saw itself on the page beneath, and the words read were that page's. Readium's report of the page put back
    /// can be measured before WebKit's scroll view has come back: main's iPad (run 46643836298) reported his page at
    /// 0.111 with the page beneath's words, and its scroll view came back 650 ms later with no report after it. His
    /// page then kept the next page's words, and would have kept a bookmark on the next page (gatefold#855).
    private func remeasureLaidBack(scrollX lifted: CGFloat?, turn: Int) async {
        let started = ContinuousClock.now
        let back = await scrollComesBack(to: lifted)
        let scrollBack = ContinuousClock.now
        let pageBack = back ? await pageComesBack(to: lifted, within: Self.layBackScrollWait - (scrollBack - started)) : false
        await nextFrame()
        guard let model = weakModel, !isTurning, turnsBegun == turn else { return }
        if !back {
            readerLog.notice("turn: the laid-back page's scroll view did not come back within \(Self.layBackScrollWait, privacy: .public); its words, bookmark and anchor read again as it stands")
        } else if !pageBack {
            readerLog.notice("turn: the laid-back page's scroll view came back after \(ReaderModel.ms(since: started), privacy: .public) ms but its page did not within \(Self.layBackScrollWait, privacy: .public); its words, bookmark and anchor read again as it stands")
        } else if ContinuousClock.now - started > .milliseconds(50) {
            readerLog.notice("turn: the laid-back page's scroll view came back after \(ReaderModel.ms(since: started), privacy: .public) ms, its page \(ReaderModel.ms(since: scrollBack), privacy: .public) ms after that; its words, bookmark and anchor read again")
        }
        // UI tests: whether this read came while the hold still had the page read as the page beneath, which would
        // read the page beneath's words (`LaunchOptions.holdLayBackScroll`). The test fails on it, by name.
        if LaunchOptions.holdLayBackScroll != nil {
            let now = ContinuousClock.now
            let during = heldBeneath?.until.map { now < $0 } ?? false
            let duringPage = !during && (heldBeneath?.pageUntil.map { now < $0 } ?? false)
            if during { readerLog.notice("UI test: the laid-back page was read again while the hold still had it as the page beneath") }
            if duringPage { readerLog.notice("UI test: the laid-back page was read again while its script still saw itself on the page beneath") }
            markForTest("reader.layBackReread", during ? "during the hold" : duringPage ? "during the page's hold" : "after the hold")
        }
        await model.remeasureShownPage()
        guard !isTurning, turnsBegun == turn else { return }
        await model.captureAnchor()
    }

    /// True once the page's own script sees itself at `lifted`, false if it doesn't within `wait`
    /// (`ReaderJS.scrollComesBack`).
    private func pageComesBack(to lifted: CGFloat?, within wait: Duration) async -> Bool {
        guard let lifted else { return true }
        // UI tests: the page's script sees itself on the page beneath until its hold ends (`LaunchOptions.holdLayBackPage`).
        if let until = heldBeneath?.pageUntil, ContinuousClock.now < until {
            try? await Task.sleep(until: until, clock: .continuous)
        }
        guard let web = Self.webViewOnScreen(in: navigator.view) else { return true }
        let ms = max(0, Double(wait.components.seconds) * 1000 + Double(wait.components.attoseconds) / 1e15)
        // The page's own deadline is `wait`; a suspended page keeps none (`PageCalls`), so the call has a second past it.
        let back = await pageCalls.ask("scroll comes back", web, ReaderJS.scrollComesBack,
                                       arguments: ["x": Double(lifted), "ms": ms], within: wait + .seconds(1)) { $0 as? Bool }
        return back ?? false
    }

    /// True once the web view's scroll view is back at `lifted`, false if it is not back within `layBackScrollWait`.
    /// Watched on the scroll view's `contentOffset` (KVO): each move of it asks again, and nothing polls.
    private func scrollComesBack(to lifted: CGFloat?) async -> Bool {
        guard let lifted, let scroll = Self.webViewOnScreen(in: navigator.view)?.scrollView else { return true }
        let isBack: @MainActor () -> Bool = { [weak self] in
            guard let self, let x = self.shownScrollX() else { return true }
            return abs(x - lifted) <= 0.5
        }
        if isBack() { return true }
        let once = AnswerOnce<Bool>()
        let watch = scroll.observe(\.contentOffset, options: [.new]) { _, _ in
            MainActor.assumeIsolated { if isBack() { once.resume(true) } }
        }
        // UI tests: a held page's scroll view moves back as its hold ends (`LaunchOptions.holdLayBackScroll`).
        let holdEnds = heldBeneath?.until.map { until in
            Task { @MainActor in
                try? await Task.sleep(until: until, clock: .continuous)
                if isBack() { once.resume(true) }
            }
        }
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: Self.layBackScrollWait)
            once.resume(false)
        }
        let answer = await withCheckedContinuation { once.wait($0) }
        watch.invalidate()
        holdEnds?.cancel()
        deadline.cancel()
        return answer ?? false
    }

    /// How long a laid-back page's scroll view is given to come back before its words are read anyway.
    private static let layBackScrollWait: Duration = .seconds(2)

    /// Where the web view's scroll view is (UI tests: held on the page beneath, `LaunchOptions.holdLayBackScroll`).
    private func shownScrollX() -> CGFloat? {
        if let held = heldBeneath, let until = held.until, ContinuousClock.now < until { return held.x }
        return Self.webViewOnScreen(in: navigator.view)?.scrollView.contentOffset.x
    }

    /// How many times a brush's lay-back asks Readium to go back before it gives up.
    private static let layBackTries = 4
    /// Readium reports a page 0.3 s after its scroll ends (`EPUBReflowableSpreadView.setNeedsNotifyPagesDidChange`);
    /// the place laid back on is judged after that.
    private static let layBackReportWait: Duration = .milliseconds(700)
    /// Turns begun, so a judgement of a lay-back made after another turn began is dropped.
    private var turnsBegun = 0
    /// The place reported as the turn began: the page a brush's leaf lays back on.
    private var liftedFrom: Locator?
    /// Where the web view's scroll view was as the turn began: where a brush's laid-back page comes back to.
    private var liftedScrollX: CGFloat?
    /// UI tests only (`LaunchOptions.loseLayBackReport`): Readium's reports until then are lost.
    private var losingReportsUntil: ContinuousClock.Instant?
    /// UI tests only (`LaunchOptions.holdLayBackScroll`): the page beneath's words and scroll offset, read as the turn
    /// moved beneath, and until when a laid-back page still reads as that page.
    private var heldBeneath: HeldBeneath?
    /// `until`: the scroll view's hold; `pageUntil`: the page's own, as long or longer (`LaunchOptions.holdLayBackPage`).
    private struct HeldBeneath { var words: String?; var x: CGFloat; var until: ContinuousClock.Instant?; var pageUntil: ContinuousClock.Instant? }
    /// UI tests only: the page beneath's words while a laid-back page is held reading as that page.
    private func heldBeneathWords() -> String?? {
        guard let held = heldBeneath, let until = held.pageUntil ?? held.until, ContinuousClock.now < until else { return nil }
        readerLog.notice("UI test: the page's words read as the page beneath's (GatefoldHoldLayBackScroll)")
        return .some(held.words)
    }

    /// Once a brush's leaf has laid back and Readium has had time to report the page, the place is judged against the
    /// page the web view shows. Readium's report of the page put back can be lost on a starved main thread: main's iPad
    /// (run 46302878010) put the page back at 0.111 of the chapter, and the place stayed at 0.222, the page beneath,
    /// a page ahead of his words. Off the page, the place goes back to the page the leaf lifted from, when that page
    /// is the one shown.
    private func placeLaidBack(from lifted: Locator?, turn: Int) async {
        try? await Task.sleep(for: Self.layBackReportWait)
        guard let model = weakModel, !isTurning, turnsBegun == turn, veil == nil, model.keeper.reflowing == nil,
              let json = try? await navigator.answer(ReaderJS.geometry) as? String, let data = json.data(using: .utf8),
              let shown = try? JSONDecoder().decode(ShownScreen.self, from: data),
              !isTurning, turnsBegun == turn else { return }
        func shows(_ place: Locator?) -> Bool {
            guard let place, let progression = place.locations.progression,
                  ScreenPageGeometry.document(shown.doc, isChapter: place.href.string) else { return false }
            return ScreenPageGeometry.shows(progression: progression, scrollWidth: shown.w, scrollLeft: shown.l, viewportWidth: shown.v)
        }
        let reported = model.lastReport
        guard !shows(reported) else { return }
        let readium = navigator.currentLocation
        func tag(_ l: Locator?) -> String { l.map(ReaderModel.placeTag) ?? "none" }
        let putBack = shows(lifted)
        readerLog.notice("turn: the leaf laid back on a page the place is not on (place \(tag(reported), privacy: .public), Readium's own \(tag(readium), privacy: .public)\(shows(readium) ? " on the page" : " off it", privacy: .public), lifted from \(tag(lifted), privacy: .public)); \(putBack ? "the place goes back to the page lifted from" : "no known place is this page, left as it is", privacy: .public)")
        if putBack, let lifted { await model.pageLaidBack(on: lifted) }
    }

    struct ShownScreen: Decodable { var w: Double; var l: Double; var v: Double; var doc: String }

    /// Lands a turn whose leaf was lifted on the reopen picture: the live page moves on beneath the
    /// picture, the leaf's underside becomes that page, and the leaf turns away over it. Returns false
    /// (the leaf laid back down) at the start or end of the book.
    func landLiftedTurn(forward: Bool, curl lifted: CurlModel) async -> Bool {
        guard !isTurning else { return false }
        turnInput = .swipe
        isTurning = true
        defer { isTurning = false }
        lifted.holding = false
        let moved = await arrivalTurn {
            forward
                ? await self.navigator.goForward(options: .init(animated: false))
                : await self.navigator.goBackward(options: .init(animated: false))
        }
        guard moved else {
            withAnimation(.easeOut(duration: 0.25)) { lifted.finger = lifted.corner }
            try? await Task.sleep(for: .milliseconds(270))
            if forward { weakModel?.reachedEnd() }
            return false
        }
        // Readium is on the turn's page, beneath the leaf: leaving now leaves it.
        weakModel?.turnCommitted()
        // The reopen leaf is the reader's view where it was pictured, so a frame in that view places the page beneath.
        let sameSize = abs(lifted.size.width - navigator.view.bounds.width) < 0.5 && abs(lifted.size.height - navigator.view.bounds.height) < 0.5
        let beneath = await turnBeneathPicture(wholeBecause: lifted.isSpread ? "a spread" : sameSize ? nil : "a reopen leaf of another size")
        lifted.beneathFrame = beneath.frame
        lifted.beneath = beneath.image
        turnPicturedBeneath()
        let t = lifted.turnedFinger
        let target = lifted.mirrored ? CGPoint(x: lifted.size.width - t.x, y: t.y) : t
        let landing = CurlTiming.landing(isSpread: lifted.isSpread)
        let flight = lifted.isSpread ? landing.duration : 0.42
        withAnimation(lifted.isSpread ? landing.animation : .timingCurve(0.3, 0.1, 0.25, 1, duration: 0.42)) { lifted.finger = target }
        try? await Task.sleep(for: .seconds(flight + 0.02))
        return true
    }

    private var beneathFrames: [CGRect] = []

    private func turnedTarget() -> CGPoint {
        let t = curl.turnedFinger
        return curl.mirrored ? CGPoint(x: curl.size.width - t.x, y: t.y) : t
    }

    // MARK: Pan

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let model = weakModel else { return }
        guard model.pageTurn == .curl || model.pageTurn == .fade else { return }
        let point = pan.location(in: view)
        switch pan.state {
        case .began:
            dragBegan(at: point, forward: pan.velocity(in: view).x < 0, finger: { [weak self, weak pan] in
                guard let self, let pan else { return point }
                return pan.location(in: self.view)
            })
        case .changed:
            updateFinger(point)
        case .ended, .cancelled:
            let v = pan.velocity(in: view).x
            let travel = point.x - panTouchDown.x
            // A quick brush shorter than a fingertip turns nothing (gatefold#536).
            let complete = pan.state != .cancelled
                && PageSwipe.turns(forward: panForward, travel: travel, velocity: v, width: view.bounds.width)
            readerLog.notice("swipe: \(self.panForward ? "forward" : "back", privacy: .public) travelled \(Int(travel), privacy: .public) pt at \(Int(v), privacy: .public) pt/s; turns \(complete, privacy: .public)")
            dragLifted(complete: complete, velocity: v)
        default:
            break
        }
    }

    /// His drag of the page (curl or fade) begins at `point`; `finger`: where his finger is now.
    private func dragBegan(at point: CGPoint, forward: Bool, finger: @escaping @MainActor () -> CGPoint) {
        guard let model = weakModel else { return }
        dragging = true
        panForward = forward
        panStart = point
        if model.chromeVisible { model.setChrome(false) }
        panEnded = nil
        // Readium busy, or his jump held: the drag lifts no leaf. If it turns when he lets go, the turn waits for
        // Readium as a tap's does (`turnWaitsForReadium`).
        panWaits = TurnGate.waitsForReadium(holdingHisJump: refusedJumps.isHolding, readiumBusy: navigator.isNavigating,
                                            turning: isTurning, veiled: veil != nil, jumpStarting: jumpStarting)
        // Under a jump's veil, nothing held: the drag lifts no leaf either, and its turn waits for the veil to lift.
        panWaitsForVeil = TurnGate.dragWaitsForVeil(waitsForReadium: panWaits, veiled: veil != nil)
        if panWaits || panWaitsForVeil {
            if LaunchOptions.isUITest { watchDeferredSwipe(forward: panForward) }
            return
        }
        Task {
            guard await prepareTurn(forward: panForward, startingAt: point) else { return }
            updateFinger(finger())
            // The finger lifted while the destination was still being prepared.
            if let ended = panEnded { await finish(complete: ended, velocity: 0) }
        }
    }

    /// His drag lets go of the page: `complete`, it turns.
    private func dragLifted(complete: Bool, velocity: CGFloat) {
        dragging = false
        if panWaits {
            panWaits = false
            deferredSwipe?.add(.lift)
            if complete { turn(forward: panForward, dragBegunWaiting: true) } else { endDeferredSwipe() }
            return
        }
        if panWaitsForVeil {
            panWaitsForVeil = false
            deferredSwipe?.add(.lift)
            if complete { turnOnceVeilLifts(forward: panForward) } else { endDeferredSwipe() }
            return
        }
        guard curl.isActive, curl.top != nil, curl.beneath != nil else {
            panEnded = complete
            return
        }
        Task { await finish(complete: complete, velocity: velocity) }
    }

    private func updateFinger(_ point: CGPoint) {
        guard curl.isActive, curl.style == .curl else {
            if curl.isActive, curl.style == .fade {
                curl.fade = min(1, abs(point.x - panStart.x) / max(1, view.bounds.width * 0.5))
            }
            return
        }
        let delta = CGPoint(x: point.x - panStart.x, y: point.y - panStart.y)
        // The corner follows the finger; a little vertical travel tilts the fold like paper.
        if curl.drawnByMetal { curl.flight = nil }
        curl.finger = CGPoint(x: curl.corner.x + delta.x, y: curl.corner.y + delta.y * 0.6 - (curl.corner.y > 0 ? min(40, abs(delta.x) * 0.08) : -min(40, abs(delta.x) * 0.08)))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Only a touch that landed on no page while a reflow hides it: any other is the page's own, or the controls'.
        if gestureRecognizer === hiddenPageTaps, let page = navigator.viewIfLoaded {
            return PageTap.hostCatches(landedOnPage: touch.view?.isDescendant(of: page) == true, pageHidden: page.alpha < 0.01)
        }
        // The page's own swipe: note where each finger goes down, for how far a swipe has travelled when it lifts.
        if gestureRecognizer === pagePan, gestureRecognizer.numberOfTouches == 0 {
            panTouchDown = touch.location(in: view)
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is TouchNoticer { return true }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        guard model.pageTurn == .curl || model.pageTurn == .fade, !isTurning,
              TurnGate.dragBegins(holdingHisJump: refusedJumps.isHolding, veiled: veil != nil, jumpStarting: jumpStarting) else { return false }
        let v = pan.velocity(in: view)
        return abs(v.x) > abs(v.y) * 1.2
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // A curl owns the swipe: a scroll view moving the page at the same time shifts what lifts.
        if gestureRecognizer is UIPanGestureRecognizer, other.view is UIScrollView,
           let model = weakModel, model.pageTurn == .curl || model.pageTurn == .fade {
            return false
        }
        return true
    }

    /// The glass's first finger lifted at `time`: if it was a long press, the page is asked whether it holds a selection,
    /// and the press is counted (`LongPresses`). Asked after the lift, the page's answer comes after any selection
    /// WebKit's press sent it: both go to the page's process in order, and its press ends on main before the lift does.
    private func noteLongPress(liftedAt time: TimeInterval) {
        guard let down = pressDown else { return }
        pressDown = nil
        let liftLate = ProcessInfo.processInfo.systemUptime - time
        let heldMs = Int((time - down.time) * 1000)
        guard LongPresses.isPress(heldFor: time - down.time, dragged: down.dragged),
              let page = navigator.viewIfLoaded else { return }
        var under = page.hitTest(down.point, with: nil)
        while let v = under, !(v is WKWebView) { under = v.superview }
        guard let web = under as? WKWebView else { return }
        let first = !Self.longPressSeen
        Self.longPressSeen = true
        let press = pressSerial
        let heard = hearsSelectionPress(on: web)
        if !heard {
            longPresses.recognizersNotFound()
            readerLog.notice("long press: none of WebKit's selection recognizers was found on the page")
        }
        let at = web.convert(down.point, from: page)
        Task { @MainActor [weak self] in
            let answer = try? await web.evaluateJavaScript(ReaderJS.pressEnding(x: at.x, y: at.y)) as? String
            guard let self else { return }
            let ending = answer.flatMap(LongPresses.Ending.init(rawValue:)) ?? .offWords
            self.longPresses.add(ending, firstSinceLaunch: first)
            switch ending {
            case .selected: self.longPressesProbe.total += 1
            case .dropped: self.longPressesProbe.total += 1; self.longPressesProbe.dropped += 1
            case .offWords: self.longPressesProbe.offWords += 1
            }
            let webKitBegan: Bool? = heard ? self.webKitPressAt >= down.time : nil
            readerLog.notice("long press: held \(heldMs, privacy: .public) ms, its lift heard \(Int(liftLate * 1000), privacy: .public) ms late, \(ending.rawValue, privacy: .public)\(first ? " (the first since launch)" : "", privacy: .public); WebKit's press \(webKitBegan.map { $0 ? "began" : "not heard to begin" } ?? "unheard (no recognizer)", privacy: .public)")
            self.recover(ending, at: at, in: web, press: press, pressedAt: down.time, webKitBegan: webKitBegan, waited: false,
                         liftLate: liftLate)
            if ending != .offWords { self.postcheck(at: at, in: web, press: press, pressedAt: down.time) }
        }
    }

    /// The last look at a press on words (`PressRecovery.postcheck`), due `PressRecovery.postcheckWait` after its
    /// answer, whatever `recover` did: if the page holds a selection, no menu came since the press began (WebKit's or
    /// the reader's, as each said it was about to show, or one being offered now: `menuOffers`), and the scene is still,
    /// the reader offers its menu. One scheduled look per press; the next touch cancels it (`pressDown`'s `onFirstDown`).
    private func postcheck(at point: CGPoint, in web: WKWebView, press: Int, pressedAt: TimeInterval) {
        lastLook?.cancel()
        lastLook = Task { @MainActor [weak self, weak web] in
            guard (try? await Task.sleep(for: .seconds(PressRecovery.postcheckWait))) != nil else { return } // a touch came
            guard let self, let web, self.pressSerial == press, self.pressDown == nil else { return }
            let answer = try? await web.evaluateJavaScript(ReaderJS.pressEnding(x: point.x, y: point.y)) as? String
            guard self.pressSerial == press, self.pressDown == nil else { return }
            let holds = answer == LongPresses.Ending.selected.rawValue
            // A menu another path is offering this press now has come (`MenuOffers`).
            let came = self.menuOffers.menuCame(press: press, pressedAt: pressedAt)
            let scene = self.pressScene()
            guard PressRecovery.postcheck(pageHoldsSelection: holds, menuCame: came, scene: scene) else {
                if holds, !came {
                    readerLog.notice("long press: last look: a selection with no menu, left as \(Self.describe(scene), privacy: .public)")
                }
                // Measured, never acted on (`PressRecovery.announcedMenuMissing`): the one look on screen is taken only
                // when only WebKit's menu was announced and the selection is still there.
                if holds, scene.isStill, self.menuOffers.onlyWebKitAnnounced(press: press, pressedAt: pressedAt),
                   PressRecovery.announcedMenuMissing(pageHoldsSelection: holds, webKitAnnounced: true,
                                                      menuOnScreen: Self.editMenuShowing(in: self.view.window), scene: scene) {
                    self.longPresses.announcedMenuMissingAtLastLook()
                    readerLog.notice("long press: last look: WebKit's menu was announced and none is up, the selection still there; counted, left as it is")
                }
                return
            }
            // WebKit's event is the answer; this one look on screen is a net under it, should an iOS stop sending
            // the event, so two menus never show.
            if Self.editMenuShowing(in: self.view.window) {
                readerLog.notice("long press: last look: an edit menu is up that no event told of; none offered")
                return
            }
            // Nothing awaited since `came`, so the claim holds; the other paths now stand down for this press.
            guard self.menuOffers.claim(press: press, pressedAt: pressedAt) else { return }
            let found = await self.recoveredPress.recover(at: point, in: web, clearsOnDismiss: false, clickToCome: false)
            self.menuOffers.finish(press: press, offeredAt: found == nil ? nil : ProcessInfo.processInfo.systemUptime)
            guard let word = found else {
                readerLog.notice("long press: last look: a selection with no menu, and no word under the press to offer it for")
                return
            }
            guard self.pressSerial == press, self.pressDown == nil else { self.recoveredPress.giveWay(); return }
            self.longPresses.menuOfferedByPostcheck()
            if LaunchOptions.isUITest { self.recoveredWordProbe = word; self.postcheckMenusProbe += 1 }
            readerLog.notice("long press: last look: a selection with no menu \(Int(PressRecovery.postcheckWait * 1000), privacy: .public) ms on; the reader's menu offered")
        }
    }

    /// The last look due for the newest press (`postcheck`), cancelled by the next touch.
    private var lastLook: Task<Void, Never>?

    /// The menus that came, WebKit's (`navigator(_:willPresentEditMenu:)`) and the reader's own
    /// (`RecoveredPress.presented`), and the press a path is offering the reader's menu for now, so one press's menu is
    /// offered by one path only (`PressRecovery.MenuOffers`).
    private var menuOffers = PressRecovery.MenuOffers()

    /// WebKit's edit menu is about to show on a page: Readium hears it as the web view's UI delegate
    /// (ourostack/swift-toolkit#33), for the last look at a long press (`postcheck`).
    func navigator(_ navigator: EPUBNavigatorViewController, willPresentEditMenu animator: any UIEditMenuInteractionAnimating) {
        guard navigator === self.navigator else { return }
        readerLog.notice("edit menu: WebKit's is about to show")
        menuOffers.came(at: ProcessInfo.processInfo.systemUptime, webKit: true)
    }

    /// What stands on screen, for the log.
    private static func describe(_ scene: PressRecovery.Scene) -> String {
        var on: [String] = []
        if scene.voiceOver { on.append("VoiceOver on") }
        if scene.controlsUp { on.append("the controls up") }
        if scene.panelOver { on.append("a panel over the page") }
        if scene.turning { on.append("a turn under way") }
        return on.isEmpty ? "a still page" : on.joined(separator: ", ")
    }

    /// A dropped press on words is recovered: the reader selects the word under it and offers its menu
    /// (`PressRecovery`, `RecoveredPress`). If WebKit's own press began, its selection is given `webKitWait` to come
    /// first, and the page asked again. A press WebKit selected whose lift reached the app `liftLate` seconds late has
    /// WebKit's own menu offered for its selection.
    private func recover(_ ending: LongPresses.Ending, at point: CGPoint, in web: WKWebView, press: Int,
                         pressedAt: TimeInterval, webKitBegan: Bool?, waited: Bool, liftLate: TimeInterval) {
        guard pressSerial == press, pressDown == nil else {
            readerLog.notice("long press: \(ending.rawValue, privacy: .public), and another touch came before the reader decided")
            return
        }
        let scene = pressScene()
        switch PressRecovery.decide(ending, webKitBegan: webKitBegan, waited: waited, liftLate: liftLate, scene: scene) {
        case .leave:
            if ending != .offWords {
                readerLog.notice("long press: \(ending.rawValue, privacy: .public)\(waited ? " after the wait" : "", privacy: .public), left to WebKit: its press \(webKitBegan.map { $0 ? "began" : "not heard to begin" } ?? "unheard", privacy: .public), lift \(Int(liftLate * 1000), privacy: .public) ms late, \(Self.describe(scene), privacy: .public)")
            }
            return
        case .waitForWebKit:
            readerLog.notice("long press: WebKit's press began; its selection gets \(Int(PressRecovery.webKitWait * 1000), privacy: .public) ms")
            DispatchQueue.main.asyncAfter(deadline: .now() + PressRecovery.webKitWait) { [weak self, weak web] in
                guard let self, let web else { return }
                guard self.pressSerial == press, self.pressDown == nil else {
                    readerLog.notice("long press: another touch came while WebKit's selection was waited for")
                    return
                }
                Task { @MainActor [weak self] in
                    let answer = try? await web.evaluateJavaScript(ReaderJS.pressEnding(x: point.x, y: point.y)) as? String
                    let again = answer.flatMap(LongPresses.Ending.init(rawValue:)) ?? .offWords
                    self?.recover(again, at: point, in: web, press: press, pressedAt: pressedAt, webKitBegan: webKitBegan,
                                  waited: true, liftLate: liftLate)
                }
            }
        case .recover:
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.menuOffers.claim(press: press, pressedAt: pressedAt) else {
                    readerLog.notice("long press: dropped, and a menu came for it or is being offered; none recovered")
                    return
                }
                let found = await self.recoveredPress.recover(at: point, in: web, clearsOnDismiss: true, clickToCome: true)
                self.menuOffers.finish(press: press, offeredAt: found == nil ? nil : ProcessInfo.processInfo.systemUptime)
                guard let word = found else {
                    readerLog.notice("long press: dropped, and no word to recover under it")
                    return
                }
                guard self.pressSerial == press, self.pressDown == nil else {
                    readerLog.notice("long press: another touch came as its word was recovered; its menu gave way")
                    self.recoveredPress.giveWay()
                    return
                }
                self.longPresses.recovered()
                self.longPressesProbe.recovered += 1
                if LaunchOptions.isUITest { self.recoveredWordProbe = word }
                readerLog.notice("long press: recovered, its word selected and its menu offered")
            }
        case .offerMenu:
            // WebKit's own menu is given `webKitMenuWait` to come first; presenting WebKit's own interaction once it
            // has lost its menu brings none (probe run 47131634798), so the reader offers its own.
            DispatchQueue.main.asyncAfter(deadline: .now() + PressRecovery.webKitMenuWait) { [weak self, weak web] in
                guard let self, let web else { return }
                guard self.pressSerial == press, self.pressDown == nil else {
                    readerLog.notice("long press: another touch came while WebKit's menu was waited for")
                    return
                }
                let scene = self.pressScene()
                guard scene.isStill else {
                    readerLog.notice("long press: no menu offered for its late lift, as \(Self.describe(scene), privacy: .public)")
                    return
                }
                // A menu that came since the press began, WebKit's or the last look's, or one being offered now.
                guard self.menuOffers.claim(press: press, pressedAt: pressedAt) else {
                    readerLog.notice("long press: its lift came \(Int(liftLate * 1000), privacy: .public) ms late, and a menu came for it")
                    return
                }
                if Self.editMenuShowing(in: self.view.window) {
                    self.menuOffers.finish(press: press, offeredAt: ProcessInfo.processInfo.systemUptime)
                    readerLog.notice("long press: its lift came \(Int(liftLate * 1000), privacy: .public) ms late, and an edit menu is up that no event told of")
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let found = await self.recoveredPress.recover(at: point, in: web, clearsOnDismiss: false, clickToCome: false)
                    self.menuOffers.finish(press: press, offeredAt: found == nil ? nil : ProcessInfo.processInfo.systemUptime)
                    guard let word = found else {
                        readerLog.notice("long press: its lift came late and no menu came, and no word under it to offer one for")
                        return
                    }
                    guard self.pressSerial == press, self.pressDown == nil else {
                        readerLog.notice("long press: another touch came as the reader's menu was offered; it gave way")
                        self.recoveredPress.giveWay()
                        return
                    }
                    self.longPresses.lateMenuOffered()
                    if LaunchOptions.isUITest { self.recoveredWordProbe = word }
                    readerLog.notice("long press: its lift came \(Int(liftLate * 1000), privacy: .public) ms late, and no menu came; the reader's menu offered")
                }
            }
        }
    }

    /// What stands on screen as a press lifts (`PressRecovery.Scene`).
    private func pressScene() -> PressRecovery.Scene {
        PressRecovery.Scene(voiceOver: UIAccessibility.isVoiceOverRunning, controlsUp: model.chromeVisible,
                            panelOver: panelOverPage, turning: isTurning)
    }

    /// A panel over the page: Contents, Search, a note, Settings.
    private var panelOverPage: Bool {
        var top = view.window?.rootViewController
        while let shown = top?.presentedViewController { top = shown }
        guard let top else { return true }
        return !view.isDescendant(of: top.view)
    }

    /// In curl and fade modes the page must not also slide under the finger. Readium's row of chapters
    /// slides only where it can scroll at all: in scroll mode it can't (`disablePageTurnsWhileScrolling`),
    /// and a pan switched back on here would let a sideways swipe change chapter again (Ari, build 39).
    /// No page scrolls to its top on a tap on the status bar, in any mode (Ari, build 39: "tapping top
    /// of screen goes to start of chapter? when would i ever want that"). Each chapter's own scroll view
    /// gets the pull past its end or start that turns the chapter in scroll mode (`pagePanned`).
    /// UI tests: a touch on the page that no web view would take is logged with what stands in its way, so a red where
    /// his swipes moved nothing says why. Main's starved iPad (run 46300269134) scrolled nothing in six swipes after a
    /// switch to Scroll's watchdog restart, and logged nothing; a navigator whose state never returned to idle keeps
    /// every touch from its pages (Readium's `isUserInteractionEnabled`, or ourostack/swift-toolkit#9's
    /// `blocksTouches` in its pagination view's `hitTest`), and holds back every location report.
    private func noteTouchReach(at point: CGPoint) {
        let page = navigator.view!
        let hit = page.hitTest(point, with: nil)
        var reached = hit
        while let v = reached, !(v is WKWebView) { reached = v.superview }
        if let web = reached as? WKWebView {
            // In Scroll, a page with no more content than it shows, or whose scrolling or pan is off, can't move under
            // his swipe.
            let scroll = web.scrollView
            let stuck = scroll.contentSize.height <= scroll.bounds.height + 1 || !scroll.isScrollEnabled
                || !scroll.panGestureRecognizer.isEnabled
            guard preferences.scroll == true, stuck else { return }
            readerLog.notice("touch: the page under his finger can't scroll: content \(Int(scroll.contentSize.width), privacy: .public)x\(Int(scroll.contentSize.height), privacy: .public) in \(Int(scroll.bounds.width), privacy: .public)x\(Int(scroll.bounds.height), privacy: .public), scroll on \(scroll.isScrollEnabled, privacy: .public), pan on \(scroll.panGestureRecognizer.isEnabled, privacy: .public)")
            return
        }
        var blockers: [String] = []
        func walk(_ v: UIView) {
            let inside = v.convert(point, from: page)
            guard v.bounds.contains(inside) else { return }
            if !v.isUserInteractionEnabled || v.isHidden || v.alpha < 0.01 {
                blockers.append("\(type(of: v)) interaction \(v.isUserInteractionEnabled) hidden \(v.isHidden) alpha \(v.alpha)")
            } else if v !== page, v.hitTest(inside, with: nil) == nil, v.subviews.contains(where: { $0.frame.contains(inside) }) {
                blockers.append("\(type(of: v)) takes no touch of its own pages")
            }
            v.subviews.forEach(walk)
        }
        walk(page)
        readerLog.notice("touch: reached \(hit.map { "\(type(of: $0))" } ?? "nothing", privacy: .public), no web view, at \(Int(point.x), privacy: .public),\(Int(point.y), privacy: .public); in the way [\(blockers.joined(separator: "; "), privacy: .public)]")
    }

    func disablePanningIfNeeded() {
        let ownsSwipes = model.pageTurn == .curl || model.pageTurn == .fade
        func walk(_ v: UIView) {
            if let scroll = v as? UIScrollView {
                scroll.scrollsToTop = false
                scroll.panGestureRecognizer.isEnabled = !ownsSwipes && scroll.isScrollEnabled
                if scroll.superview is WKWebView, !pulledPages.contains(scroll) {
                    pulledPages.add(scroll)
                    scroll.panGestureRecognizer.addTarget(self, action: #selector(pagePanned(_:)))
                }
            }
            if Self.isPageContent(v) {
                for r in v.gestureRecognizers ?? [] where r.name.map(Self.selectionRecognizers.contains) == true {
                    // UI tests only (`-GatefoldDropLongPress unheard`): none is found, and the press is dropped.
                    if LaunchOptions.dropLongPress == .unheard { r.isEnabled = false; continue }
                    if !heardSelectionPresses.contains(r) {
                        heardSelectionPresses.add(r)
                        r.addTarget(self, action: #selector(webKitSelectionPress(_:)))
                    }
                    // UI tests only: `LaunchOptions.dropLongPress` is nil unless `-GatefoldDropLongPress` is given.
                    if LaunchOptions.dropLongPress == .dropped { r.isEnabled = false }
                }
            }
            v.subviews.forEach(walk)
        }
        walk(navigator.view)
    }

    /// The page's recognizers whose long press begins WebKit's selection: the loupe and its refinement, by the names
    /// UIKit's text interaction gives them (a press that selects begins the refinement's: probe run 47082982285, 198 of
    /// 198). Their classes are private, so names are what there is to find them by. A new iOS may rename them: then
    /// none is found, the reader can't hear WebKit's press begin, and it waits for WebKit's selection as if it had
    /// (`PressRecovery.decide`), counting the press (`LongPresses.recognizersNotFound`).
    private static let selectionRecognizers: Set<String> = ["UITextInteractionNameInteractiveRefinement", "UITextInteractionNameLoupe"]

    /// WebKit's view that holds a page's text, by what it is rather than its private class's name: the view in a web
    /// view's scroll view that takes text input.
    private static func isPageContent(_ v: UIView) -> Bool {
        v is UITextInput && v.superview is UIScrollView && v.superview?.superview is WKWebView
    }

    /// Whether an edit menu is on screen in `window`'s scene. UIKit says so through no public API, so its views are known
    /// by their type's name, which holds "EditMenu" (`_UIEditMenuContainerView` and the views in it, in probe run
    /// 47116189297). Should an iOS rename them, this says none is up, and a late press's menu is offered as before.
    private static func editMenuShowing(in window: UIWindow?) -> Bool {
        for w in window?.windowScene?.windows ?? [] where !w.isHidden {
            var stack: [UIView] = [w]
            while let v = stack.popLast() {
                if v.isHidden || v.alpha < 0.01 { continue }
                if String(describing: type(of: v)).contains("EditMenu") { return true }
                stack.append(contentsOf: v.subviews)
            }
        }
        return false
    }

    /// Whether the reader hears WebKit's selection press begin on `web`'s page: one of its selection recognizers was
    /// found there (`selectionRecognizers`).
    private func hearsSelectionPress(on web: WKWebView) -> Bool {
        guard let content = web.scrollView.subviews.first(where: Self.isPageContent) else { return false }
        return (content.gestureRecognizers ?? []).contains { heardSelectionPresses.contains($0) }
    }
    /// The page's selection recognizers already heard (`webKitSelectionPress`), held weakly.
    private let heardSelectionPresses = NSHashTable<UIGestureRecognizer>.weakObjects()

    /// WebKit's own selection press changed state.
    @objc private func webKitSelectionPress(_ recognizer: UIGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let drop = LaunchOptions.dropLongPress
        // UI tests only (`-GatefoldDropLongPress lateUnstamped`): the press's start isn't noted, so the reader's decision
        // leaves its selection to WebKit, and only the last look (`postcheck`) offers a menu.
        if drop != .lateUnstamped { webKitPressAt = ProcessInfo.processInfo.systemUptime }
        recoveredPress.giveWay()
        // UI tests only (`-GatefoldDropLongPress late`): main is held past the lift, as WebKit's take of first responder
        // held it on a loaded runner.
        if drop == .late || drop == .lateUnstamped {
            readerLog.notice("UI test: main is held \(LaunchOptions.droppedPressHoldMs, privacy: .public) ms as WebKit's press begins")
            Thread.sleep(forTimeInterval: Double(LaunchOptions.droppedPressHoldMs) / 1000)
        }
    }

    /// Chapters' scroll views already told about `pagePanned`, held weakly.
    private let pulledPages = NSHashTable<UIScrollView>.weakObjects()
    /// The edge of the chapter a scroll-mode drag began at, if it began at one.
    private var pullEdge: ScrollPull.Edge?

    /// Scroll mode's only page turn: a drag on past the chapter's end opens the next at its start, and one
    /// back past its start opens the one before at its end, where he left it. A sideways swipe never turns.
    @objc private func pagePanned(_ pan: UIPanGestureRecognizer) {
        guard let model = weakModel, model.pageTurn == .scroll, publication.metadata.layout != .fixed,
              let scroll = pan.view as? UIScrollView else { return }
        switch pan.state {
        case .began:
            // Not by a size from the page its web view held before: a turn read off it would be the wrong way.
            if let web = scroll.superview as? WKWebView, !scrollViewHasItsDocumentsSize(web) {
                pullEdge = nil
                readerLog.notice("turn: a pull not read; its scroll view doesn't have its document's length yet")
                return
            }
            pullEdge = ScrollPull.edge(offset: scroll.contentOffset.y, viewport: scroll.bounds.height,
                                       content: scroll.contentSize.height, insetTop: scroll.adjustedContentInset.top,
                                       insetBottom: scroll.adjustedContentInset.bottom)
        case .ended:
            defer { pullEdge = nil }
            guard let edge = pullEdge,
                  let forward = ScrollPull.turn(from: edge, dragged: pan.translation(in: scroll)) else { return }
            // Readium busy, or his jump held: the chapter's turn waits for Readium as a tap's does.
            if TurnGate.waitsForReadium(holdingHisJump: refusedJumps.isHolding, readiumBusy: navigator.isNavigating,
                                        turning: isTurning, veiled: veil != nil, jumpStarting: jumpStarting) {
                readerLog.notice("scroll: pulled past the chapter's \(forward ? "end" : "start", privacy: .public) while Readium is busy; the chapter's turn waits for it")
                Task { [weak self] in
                    _ = await self?.sendHis(.turn, limit: JumpLanding.veilLimit) { [weak self] in
                        guard let self, !self.navigator.isNavigating else { return false }
                        let moved = await self.arrivalTurn {
                            forward ? await self.navigator.goForward(options: .init(animated: false))
                                    : await self.navigator.goBackward(options: .init(animated: false))
                        }
                        if moved { self.weakModel?.userTurnedPage() }
                        return moved
                    }
                }
                return
            }
            guard TurnGate.starts(turning: isTurning, veiled: veil != nil, jumpStarting: jumpStarting) else { return }
            readerLog.notice("scroll: pulled past the chapter's \(forward ? "end" : "start", privacy: .public); turning the chapter")
            isTurning = true
            Task {
                let moved = await arrivalTurn {
                    forward ? await self.navigator.goForward(options: .init(animated: false))
                            : await self.navigator.goBackward(options: .init(animated: false))
                }
                isTurning = false
                if moved { weakModel?.userTurnedPage() } else if forward { weakModel?.reachedEnd() }
            }
        case .cancelled, .failed:
            pullEdge = nil
        default:
            break
        }
    }

    // MARK: Jumps

    @discardableResult
    func go(to locator: Locator) async -> Bool { await go(to: locator, correcting: false) }

    @discardableResult
    func go(correcting locator: Locator) async -> Bool { await go(to: locator, correcting: true) }

    private func go(to locator: Locator, correcting: Bool) async -> Bool {
        // A jump Readium's navigator may refuse goes by a reload (`jumpByReload`), and returns once it is swapped in.
        if jumpStarts(toward: locator, correcting: correcting) { return await reloadJump?.value ?? false }
        if LaunchOptions.holdJumpSends, weakModel?.isJumpingToPlace == true {
            holdLoadForTest(looks: 0)
            readerLog.notice("test: a jump to a place is held, never sent")
            return true
        }
        if LaunchOptions.isUITest, let sends = LaunchOptions.holdBackSends, sends > 0, weakModel?.isGoingBack == true {
            if !heldSendsArmed {
                heldSendsArmed = true; heldSends = sends; holdLoadForTest(looks: 0)
                // Kept after the hold ends: a test busy elsewhere while it was up (a starved runner's wait for
                // the app to idle, main run 46165507672) still knows it armed.
                let marker = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
                marker.isAccessibilityElement = true
                marker.isUserInteractionEnabled = false
                marker.accessibilityIdentifier = "reader.backSendsHeldOnce"
                view.addSubview(marker)
            }
            // The hold has proved its point once the trip has waited on the load for more reads than a trip may
            // make without one: it lets the rest of its sends go. A real load slow enough to spend the trip's
            // waiting reads first (100 s on CI's starved iPad, run 44152627391) left the held sends nothing to
            // wait on, and the trip ran out of reads with the hold still up.
            if heldSends > 0, let waited = weakModel?.backTripWaited, waited > JumpLanding.reads {
                readerLog.notice("test: Back's trip has waited \(waited, privacy: .public) reads on the load; the \(self.heldSends, privacy: .public) held sends left go")
                heldSends = 0
                heldLoadMarker?.accessibilityValue = "0"
                if heldLoadLooks == 0, !heldUntilCatchUp { heldLoadMarker?.removeFromSuperview(); heldLoadMarker = nil }
            }
            if heldSends > 0 {
                heldSends -= 1
                // The sends still held, for the test to read (the log stream can drop lines).
                heldLoadMarker?.accessibilityValue = "\(heldSends)"
                if heldSends == 0, heldLoadLooks == 0, !heldUntilCatchUp { heldLoadMarker?.removeFromSuperview(); heldLoadMarker = nil }
                readerLog.notice("test: a held load takes a send at its chapter's start, \(self.heldSends, privacy: .public) left")
                return await navigator.go(to: Locator(href: locator.href, mediaType: locator.mediaType), options: .init(animated: false))
            }
        }
        return await navigator.go(to: locator, options: .init(animated: false))
    }

    func go(to link: ReadiumShared.Link) async { _ = await goLink(link) }

    /// A link's jump; true when Readium took it (or a reload swapped its page in).
    private func goLink(_ link: ReadiumShared.Link) async -> Bool {
        if LaunchOptions.isUITest, LaunchOptions.hangLinkJumps {
            readerLog.notice("test: a contents jump that never comes back")
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            return false
        }
        nonisolated(unsafe) let publication = publication
        if let target = await publication.locate(link), jumpStarts(toward: target, losesLoadForTest: true) {
            return await reloadJump?.value ?? false
        }
        return await navigator.go(to: link, options: .init(animated: false))
    }

    // MARK: His jumps Readium refuses

    /// A jump of his: sent, and if Readium refuses it while its navigator is busy (another go or a turn under way), held
    /// and sent again once Readium says it is idle (`navigatorDidBecomeIdle`), within `limit` (`RefusedJumps`). Before,
    /// a refused jump did nothing at all: the veil came down and lifted on the page he was on.
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await sendHis(path, limit: limit) { await self.go(to: locator) }
    }

    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        await sendHis(path, limit: limit) { await self.goLink(link) }
    }

    /// A move of his, or the book closing: a held jump of his is dropped, never sent after it.
    func dropHeldJump(_ why: RefusedJumps.Drop) {
        refusedJumps.drop(why)
        endSettleWaits(why == .closed ? .closed : .hisMove)
    }

    func whenSettled(_ then: @escaping @MainActor () -> Void) {
        guard !closed else { return }
        if pageSettled { return then() }
        settleWaits.add(then)
        readerLog.notice("jump: waiting for a page of words before the pill says a jump didn't go")
        watchSign()
    }

    /// Waiting for a page of words (`whenSettled`): the sign's watch, which already looks on each change while a veil is
    /// up, a jump is on its way or the page is bare (`signMayChange`), lets them go on once it is settled, and keeps
    /// watching while any wait. A move of his, the close, or the page saying it didn't load drops them.
    private var settleWaits = SettleWaits<@MainActor () -> Void>()

    /// The page shows words, with no veil over it, no loading sign and no jump on its way.
    private var pageSettled: Bool {
        veil == nil && !placementWatching && loadingSign.superview == nil && pageShowsNow == .words
    }

    private func callSettleWaiters() {
        guard !settleWaits.isEmpty, pageSettled else { return }
        let waiting = settleWaits.end(.settled)
        readerLog.notice("jump: the page shows words, settled; \(waiting.count, privacy: .public) waiting for it")
        waiting.forEach { $0() }
    }

    private func endSettleWaits(_ end: SettleWaits<@MainActor () -> Void>.End) {
        guard !settleWaits.isEmpty else { return }
        _ = settleWaits.end(end)
        readerLog.notice("jump: nothing waits for a settled page any more (\(end.rawValue, privacy: .public)); a jump that gave up says nothing")
    }

    private func sendHis(_ path: RefusedJumpCounts.Path, limit: Duration, _ go: () async -> Bool) async -> RefusedJumps.Outcome {
        let began = ContinuousClock.now
        let outcome: RefusedJumps.Outcome
        if LaunchOptions.isUITest { hisSendsForTest += 1 }
        if LaunchOptions.readiumBusyForJump == hisSendsForTest {
            readerLog.notice("UI test: his jump \(self.hisSendsForTest, privacy: .public) finds Readium busy until its limit")
            outcome = await refusedJumps.send(limit: limit, go: { false }, isNavigating: { true })
        } else {
            outcome = await refusedJumps.send(limit: limit, go: go, isNavigating: { [weak self] in self?.navigator.isNavigating ?? false })
        }
        if LaunchOptions.isUITest {
            probeEnds.append("\(path.rawValue):\(outcome.counted?.rawValue ?? "taken")")
            weakModel?.hisMoveEndedForProbe()
        }
        if let end = outcome.counted {
            readerLog.notice("jump: his \(path.rawValue, privacy: .public) jump was refused by Readium, \(end.rawValue, privacy: .public) after \(ReaderModel.ms(since: began), privacy: .public) ms")
            if let batch = refusedJumpCounts.add(path, end) { GatefoldTelemetry.shared.capture(batch, sent: .batch) }
        }
        return outcome
    }

    func navigatorDidBecomeIdle(_ navigator: EPUBNavigatorViewController) {
        // A standby's navigator (out of sight) becoming idle takes no jump of his.
        guard navigator === self.navigator else { return }
        refusedJumps.navigatorBecameIdle()
        makeLeafIfIdle()
    }

    // MARK: The next turn's leaf, ready before it

    /// The next turn's leaf picture, made once the page has landed and settled (`makeLeafIfIdle`), so the turn's first
    /// frame doesn't wait for it: taken at the turn's start, it held main 21 to 67 ms of each of CI's iPad turns, inside
    /// the turn's frames, and the curl's first frame came 51 to 100 ms after the tap (probe run 47498499264). The web
    /// view's own picture and where it sits, as the turn's page beneath is (gatefold#991, #1044): drawn again as the whole
    /// screen it held main for the copy and kept a whole screen's pixels between turns.
    /// The page says when its content changes after it settled (`PageMoveWatch`: any change to its document, a picture
    /// or a font that loads, a resize), and so do highlights (`decorationsChanged`): either lets the leaf go.
    private var readyLeaf = ReadyLeaf<LeafPicture>()
    /// A leaf: the web view's own picture and where it sits on the paper, or the whole page with `frame` nil.
    struct LeafPicture {
        let image: UIImage
        let frame: CGRect?
    }
    private var leafMaking: Task<Void, Never>?
    /// One leaf made at a time, and an ask while one is made kept for when it ends (`LeafAsks`).
    private var leafAsks = LeafAsks()
    /// UI tests (`-GatefoldCheckLeaf`): ready leaves that matched the page as their turn started, and that differed.
    private var leafChecks = (matched: 0, differed: 0)
    /// UI tests (`-GatefoldCheckTopFrame`): turns whose curl drew the same at the leaf's frame as on the whole page, that
    /// differed, whose leaf was the whole page, and whose controls saw nothing (`TopFrameCheck`).
    private var topFrameChecks = (matched: 0, differed: 0, whole: 0, blind: 0)

    /// The page a leaf shows: its place, width and reflow, its highlights and the page's own word that its content
    /// changed (`hitMapKey`), the height, the scroll, the theme and the posture. Nil while a reflow lays out.
    private func leafKey() -> String? {
        guard let model = weakModel, let place = hitMapKey() else { return nil }
        let x = Self.webViewOnScreen(in: navigator.view)?.scrollView.contentOffset.x ?? -1
        return "\(place) h\(navigator.view.bounds.height) x\(x) \(model.theme.rawValue) \(model.layout.posture)"
    }

    /// Makes the next turn's leaf, once the page has landed and is still: no turn, no veil, no loading sign, words on
    /// it, Readium idle, nothing selected, and the app in front. Called when the page has laid out and been still two
    /// frames (its map read) and when Readium becomes idle; never on a timer.
    private func makeLeafIfIdle() {
        guard leafAsks.ask() else { return }
        guard !closed, !isTurning, pageSettled, !navigator.isNavigating,
              let model = weakModel, model.pageTurn == .curl || model.pageTurn == .fade,
              navigator.currentSelection == nil, UIApplication.shared.applicationState == .active,
              let key = leafKey(), !readyLeaf.holds(key: key) else { leafAsks.notMade(); return }
        leafMaking = Task { [weak self] in
            guard let self else { return }
            defer {
                self.leafMaking = nil
                if self.leafAsks.made() { self.makeLeafIfIdle() }
            }
            let before = self.pictureCost
            // Fresh: a picture of the page as last painted lacked an image that had arrived up to 2.8 s before, with no
            // event to say when it would show (run 47521415237). Off the turn's path, so the paint it waits for is
            // between turns.
            let (image, frame) = await self.renderedPicture(afterChange: false, why: "the next turn's leaf, made once the page settled",
                                                            wholeBecause: nil, fresh: true, stillWanted: { !self.isTurning })
            let picture = LeafPicture(image: image, frame: frame)
            // Main's time for the leaf, for the counts (`TurnFrames.addLeaf`).
            self.turnFrames.addLeaf(mainMs: Int(self.pictureCost.since(before).mainMs.rounded()))
            guard !self.isTurning, !self.closed, self.pageSettled, self.leafKey() == key else {
                readerLog.notice("turn: the next turn's leaf went unkept: the page changed while it was made")
                return
            }
            self.readyLeaf.keep(picture, key: key)
            // What a kept leaf holds in memory between turns, for the footprint it adds.
            readerLog.notice("turn: the next turn's leaf is ready, holding \(Self.pictureBytes(image), privacy: .public)\(frame == nil ? "" : ", kept where its web view sits", privacy: .public)")
            self.noteLeaf()
            if LaunchOptions.lateImage {
                // Whether the late image's picture had arrived in the page this leaf shows.
                if self.lateImageStage == 2, let web = Self.webViewOnScreen(in: self.navigator.view) {
                    web.evaluateJavaScript(ReaderJS.lateImageWhere) { at, _ in
                        readerLog.notice("UI test: as this leaf was kept, the late image is at \(at as? String ?? "?", privacy: .public)")
                    }
                }
                self.lateImageStep()
            }
        }
    }

    /// A picture's memory, for the log: "19.6 MB at 32 bits a pixel".
    static func pictureBytes(_ image: UIImage) -> String {
        guard let cg = image.cgImage else { return "no bitmap" }
        return String(format: "%.1f MB at %d bits a pixel", Double(cg.bytesPerRow * cg.height) / 1_000_000, cg.bitsPerPixel)
    }

    private func noteLeaf() {
        readerLog.notice("turn: leaves \(self.readyLeaf.line, privacy: .public)")
        markForTest("reader.leafReady", readyLeaf.line)
    }

    /// UI tests (`-GatefoldCheckLeaf`): the ready leaf against the page as its turn starts, before anything moves.
    private func checkLeaf(_ leaf: LeafPicture) async {
        // A leaf kept where its web view sits is checked against that part of the page.
        let now = Self.cropped(await snapshot(tallied: false), to: leaf.frame)
        let a = await PageSignature.of(leaf.image), b = await PageSignature.of(now)
        let same = a.flatMap { a in b.map { a.matches($0) } } ?? false
        if same { leafChecks.matched += 1 } else { leafChecks.differed += 1 }
        readerLog.notice("UI test: the ready leaf \(same ? "matched" : "differed from", privacy: .public) the page as its turn started")
        if !same, let a, let b {
            readerLog.notice("UI test: where the ready leaf differed: \(a.differences(from: b), privacy: .public)")
        }
        if LaunchOptions.lateImage, let web = Self.webViewOnScreen(in: navigator.view) {
            web.evaluateJavaScript(ReaderJS.lateImageWhere) { at, _ in
                readerLog.notice("UI test: as the leaf was checked, the late image is at \(at as? String ?? "?", privacy: .public)")
            }
        }
        markForTest("reader.leafChecks", "matched \(leafChecks.matched) differed \(leafChecks.differed)")
    }

    /// Whether this turn's curl is drawn on the Metal layer (`MetalCurl`): with the option, once the pipeline is made,
    /// for a curl (not a fade). Its leaf goes up as a texture off main first; a turn whose texture can't be made is drawn
    /// by SwiftUI. The counts say which drew each turn (`reader.metalCurlTurns`), so a first turn drawn by SwiftUI shows.
    private func drawsOnMetal(_ top: UIImage) async -> Bool {
        guard LaunchOptions.metalCurl else { return false }
        var bytes: Int?
        if MetalCurl.draws(curl.style, wideScreen: view.window?.traitCollection.displayGamut == .P3), let renderer = MetalCurl.renderer {
            bytes = await metalCurlView.prepare(top: top, renderer: renderer)
        }
        let metal = bytes != nil
        curl.drawnByMetal = metal
        curl.metal = metal ? metalCurlView : nil
        if metal { metalCurlTurns.metal += 1 } else { metalCurlTurns.swiftUI += 1 }
        readerLog.notice("metal curl: turn \(self.turnsBegun, privacy: .public) drawn by \(metal ? "Metal" : "SwiftUI", privacy: .public)\(metal ? ", its leaf's texture holding \(String(format: "%.1f MB", Double(bytes ?? 0) / 1_000_000))" : MetalCurl.renderer == nil ? " (the pipeline isn't made yet)" : MetalCurl.remaking ? " (its pipeline is being made again for this screen's colour)" : "", privacy: .public)")
        markForTest("reader.metalCurlTurns", "\(metalCurlTurns.metal) \(metalCurlTurns.swiftUI)")
        if metal, LaunchOptions.checksMetalCurl { checkMetalCurl("its leaf") }
        return metal
    }

    private var metalCurlChecks = (matched: 0, differed: 0, blind: 0)

    /// UI tests (`-GatefoldCheckMetalCurl`): the Metal curl against SwiftUI's drawing of it (`MetalCurlCheck`), once
    /// with the turn's leaf alone, before the curl shows, and once with the page beneath, while it shows. The second
    /// holds main mid-turn: a run that times turns leaves the check off.
    private func checkMetalCurl(_ moment: String) {
        guard let renderer = MetalCurl.renderer,
              let check = MetalCurlCheck(curl, renderer: renderer, scale: navigator.view.traitCollection.displayScale) else {
            metalCurlChecks.blind += 1
            readerLog.notice("UI test: the Metal curl with \(moment, privacy: .public) went unchecked: no texture")
            return
        }
        if !check.sees { metalCurlChecks.blind += 1 } else if check.matched { metalCurlChecks.matched += 1 } else { metalCurlChecks.differed += 1 }
        readerLog.notice("UI test: the Metal curl with \(moment, privacy: .public)\(self.curl.isSpread ? " (a spread)" : "", privacy: .public)\(self.curl.mirrored ? " (backward)" : "", privacy: .public)\(self.curl.isDark ? " (dark)" : "", privacy: .public) \(check.sees ? check.matched ? "matched" : "differed from" : "went unchecked against", privacy: .public) SwiftUI's: \(check.line, privacy: .public)")
        let c = metalCurlChecks
        markForTest("reader.metalCurlChecks", "\(c.matched) \(c.differed) \(c.blind)")
    }

    /// UI tests (`-GatefoldCheckTopFrame`): the turn's curl, as its first frame draws it, drawn at its leaf's frame and
    /// as the whole page (`TopFrameCheck`). Drawn before the turn shows, so the check's time is in no frame it measures.
    private func checkTopFrame() {
        if let top = curl.top, let frame = curl.topFrame {
            let whole = drawnOnPaper([(top, frame)], bounds: CGRect(origin: .zero, size: curl.size))
            let check = TopFrameCheck(curl, whole: whole, scale: navigator.view.traitCollection.displayScale)
            if !check.sees { topFrameChecks.blind += 1 } else if check.matched { topFrameChecks.matched += 1 } else { topFrameChecks.differed += 1 }
            readerLog.notice("UI test: the curl at its leaf's frame \(check.sees ? check.matched ? "matched" : "differed from" : "went unchecked against", privacy: .public) the whole page\(self.curl.isSpread ? " (a spread)" : "", privacy: .public): \(check.line, privacy: .public)")
        } else {
            topFrameChecks.whole += 1
            readerLog.notice("UI test: the curl's leaf was the whole page\(self.curl.isSpread ? " (a spread)" : "", privacy: .public)")
        }
        let c = topFrameChecks
        markForTest("reader.topFrameChecks", "\(c.matched) \(c.differed) \(c.whole) \(c.blind)")
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        readyLeaf.drop(.memory)
    }

    // MARK: A chapter that never places

    /// A jump to another chapter begins. In UI tests (`-GatefoldLoseChapterLoad`), the first link jump's spread
    /// (Contents, `losesLoadForTest`) loses its script's load messages. A launch jump goes to a place and is left
    /// alone, so the opened page shows first (gatefold run 46354763577 lost the launch jump's and never showed it).
    /// While another chapter's jump is watched, Readium's own place is stale (it moves only once a jump returns), so a
    /// jump elsewhere is watched whatever that place says.
    /// True when the jump is taken by a reload instead of the navigator (`jumpByReload`, `goesByReload`).
    @discardableResult
    private func jumpStarts(toward target: Locator, losesLoadForTest: Bool = false, correcting: Bool = false) -> Bool {
        let file = Self.fileName(target.href.string)
        jumpsStartedForTest += 1
        // The model's correction of the jump on its way (`go(correcting:)`) is that jump: its target stays the one
        // watched, reloaded or shown by the last resort, and its sends wait on its reload as its own do.
        if correcting {
            if reloadJumping { return true }
            if placementWatching { return false }
            if let shown = lastResortPage, shown.navigator === navigator { return false }
        }
        newestJump = target
        // Its own sends again while its reload loads (the Contents trip's) are the same jump.
        if reloadJumping, Self.sameJump(watchedTarget, target) { return true }
        // A resend of the jump being watched leaves its watch be. Rebuilt, its judge would start again at each send and
        // never reach its verdict: Readium refuses a jump at once while its go hangs, and the model sends it again
        // every 2 s.
        if placementWatching, Self.sameJump(watchedTarget, target) { return false }
        if goesByReload(target, file: file) {
            jumpByReload(to: target)
            return true
        }
        let elsewhere = placementWatching && watchedFile != file
        guard elsewhere || file != navigator.currentLocation.map({ Self.fileName($0.href.string) }) else { return false }
        if losesLoadForTest, loseNextChapterLoad || (LaunchOptions.isUITest && LaunchOptions.loseChapterLoad), !chapterLoadLost {
            loseNextChapterLoad = false
            loseLoadMessages(of: file)
        }
        watchPlacement(toward: target, reloads: true)
        return false
    }

    /// Whether Readium's navigator may refuse the jump, so it goes by a reload. Its go into a spread that never heard its
    /// load never returns, and it refuses every jump and turn meanwhile. Two pages may stand on such a go:
    /// - the last resort's page: any jump but to its own place again;
    /// - a page still hidden under another chapter's jump that is watched: a jump to another chapter, so the jump
    ///   elsewhere ends the wait at once rather than waiting out its own verdict.
    private func goesByReload(_ target: Locator, file: String) -> Bool {
        if let shown = lastResortPage, shown.navigator === navigator { return !Self.sameJump(shown.target, target) }
        // Another jump while one goes by a reload: the page in front is one of the two above.
        if reloadJumping { return true }
        guard placementWatching, let watchedFile, watchedFile != file,
              let web = navigator.viewIfLoaded.flatMap({ Self.webViewOnScreen(in: $0) }) else { return false }
        return web.scrollView.alpha < 0.01
    }

    /// A jump Readium's navigator may refuse (`goesByReload`): a reload at its place, as a chapter that never placed
    /// gets (`prepareStandby`, `promoteStandby`), without waiting for a verdict. `reloadJump` is true once swapped in.
    /// One that doesn't load in `LastResort.reloadLimit` (its load lost too) is swapped in as it stands and shown at his anchor by the last
    /// resort, as a chapter that never placed is (`showAtAnchor`). With no page made at all, the page in front keeps
    /// the loading sign (`updateSign`).
    private func jumpByReload(to target: Locator) {
        let file = Self.fileName(target.href.string)
        readerLog.notice("place: a jump to \(file, privacy: .public) goes by a reload: Readium's navigator may refuse it")
        placementWatch?.cancel()
        placementWatch = nil
        let watched = navigator
        placementGeneration += 1
        let generation = placementGeneration
        placementWatching = true
        watchedFile = file
        watchedTarget = target
        reloadJumping = true
        watchSign()
        markScreen()
        // Tests (`chapterLoadsToLose`): this jump's reload loses its load too, after the chapter's own.
        if !lostLoads.isEmpty, lostLoads.count < chapterLoadsToLose { loseLoadMessages(of: file) }
        reloadJump = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer { if self.placementGeneration == generation { self.placementWatching = false; self.reloadJumping = false } }
            let wanted = { [weak self] in self.map { !$0.closed && Self.sameJump($0.newestJump, target) && $0.navigator === watched } ?? false }
            self.prepareStandby(at: target)
            let made = self.standby?.locator == target
            let limit = self.reloadLimit
            let promotion = await self.promote(for: target, within: limit, stillWanted: wanted, keepsUnloaded: true)
            guard promotion == .swapped else {
                guard wanted() else {
                    readerLog.notice("place: the reload for the jump to \(file, privacy: .public) was dropped: a newer jump of his took over")
                    if self.standby?.locator == target { self.dropStandby() }
                    return false
                }
                let miss = LastResort.ReloadMiss(made: made, stillInSlot: promotion == .notLoaded)
                guard self.swapInUnloadedStandby(for: target) else {
                    readerLog.notice("place: the reload for the jump to \(file, privacy: .public) \(miss.said(limit: limit), privacy: .public), and left no page of its own; the page in front keeps its sign")
                    return false
                }
                readerLog.notice("place: the reload for the jump to \(file, privacy: .public) \(miss.said(limit: limit), privacy: .public); its page is shown as it stands")
                await self.showAtAnchor(target, on: self.navigator)
                return self.lastResortPage.map { Self.sameJump($0.target, target) } ?? false
            }
            self.jumpedByReloadForTest = file
            if self.placementGeneration == generation { self.watchPlacement(toward: target, reloads: false) }
            return true
        }
    }
    /// A jump is on its way by a reload (`jumpByReload`), and its task.
    private var reloadJumping = false { didSet { slotMayBeFree() } }
    private var reloadJump: Task<Bool, Never>?

    /// The watch on the newest jump to another chapter, until its page is shown.
    private var placementWatch: Task<Void, Never>?
    /// The newest jump: a reload or a last resort for another is his no longer (`sameJump`).
    private var newestJump: Locator?
    /// The chapter the placement watch is on, and its jump, while it watches (`placementWatching`).
    private var watchedFile: String?
    private var watchedTarget: Locator?

    /// Whether two jumps are the same: in the same file, to the same anchor, or both with no anchor to the same place.
    /// A resend is the same jump; another chapter in the same file, or a place in it, is not. The model's correction
    /// of a jump to its measured place says so itself (`go(correcting:)`).
    private static func sameJump(_ a: Locator?, _ b: Locator) -> Bool {
        guard let a, fileName(a.href.string) == fileName(b.href.string) else { return false }
        switch (anchorID(of: a), anchorID(of: b)) {
        case let (x?, y?): return x == y
        case (nil, nil): return a.locations.progression == b.locations.progression && a.locations.position == b.locations.position
        default: return false
        }
    }
    /// A jump to another chapter is watched until its page shows (`watchPlacement`).
    private var placementWatching = false {
        didSet { if placementWatching != oldValue { signMayChange() } }
    }
    private var placementGeneration = 0
    /// Whether the watch on now reloads a chapter that never places (`watchPlacement`'s `reloads`), so a watch handed
    /// over and back (`replaceStalled`) comes back as it was.
    private var placementReloads = false

    /// Watches the page until the jump's chapter is shown. One that loads but never places its page (`NeverPlaced`)
    /// is reloaded once, in a new navigator at the jump's place; one the reload doesn't bring either is shown where it
    /// stands. Either way the page is never left blank. A newer jump, another navigator (a reflow's, a standby page
    /// swapped in) or the book closing ends the watch.
    private func watchPlacement(toward target: Locator, reloads: Bool) {
        placementWatch?.cancel()
        let watched = navigator
        var judge = NeverPlaced(file: Self.fileName(target.href.string))
        placementGeneration += 1
        let generation = placementGeneration
        placementWatching = true
        placementReloads = reloads
        reloadJumping = false
        watchedFile = Self.fileName(target.href.string)
        watchedTarget = target
        watchSign()
        markScreen()
        placementWatch = Task { @MainActor [weak self] in
            defer { if let self, self.placementGeneration == generation { self.placementWatching = false } }
            // On the host's deadline clock, so a test can skip a wait in which nothing happens (`DeadlineClock`).
            guard let deadlines = self?.deadlines else { return }
            let ends = deadlines.now + .seconds(120)
            while !Task.isCancelled, deadlines.now < ends {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, !self.closed, self.navigator === watched else { return }
                guard let look = self.placementLook() else { continue }
                let verdict = judge.note(look, at: deadlines.now)
                if verdict == .placed { return }
                guard verdict == .neverPlaced else { continue }
                self.neverPlacedAt = .now
                self.arrivalRecovering()
                if reloads {
                    await self.reloadNeverPlaced(at: target, look: look, generation: generation)
                } else {
                    await self.showAtAnchor(target, on: watched)
                }
                return
            }
        }
    }

    /// The page in view as `NeverPlaced` judges it.
    private func placementLook() -> NeverPlaced.Look? {
        guard let page = navigator.viewIfLoaded, let web = Self.webViewOnScreen(in: page) else { return nil }
        let scroll = web.scrollView
        return NeverPlaced.Look(
            file: web.url?.lastPathComponent, hidden: scroll.alpha < 0.01, spinner: readiumSpinner != nil,
            loading: web.isLoading, progress: web.estimatedProgress,
            width: Double(scroll.contentSize.width), height: Double(scroll.contentSize.height),
            x: Double(scroll.contentOffset.x), y: Double(scroll.contentOffset.y),
            webView: ObjectIdentifier(web).hashValue,
            place: navigator.currentLocation.map { "\(Self.fileName($0.href.string)) @\($0.locations.progression ?? -1)" },
            reflowing: weakModel?.keeper.reflowing != nil || reflowCover != nil)
    }

    /// Reloads a jump's chapter that never placed its page: a new navigator at the jump's place, swapped in once it
    /// has loaded (`prepareStandby`, `promoteStandby`). One that doesn't load within `LastResort.reloadLimit` is shown at his anchor by the
    /// last resort (`showAtAnchor`). A newer jump of his to another chapter drops it unswapped.
    private func reloadNeverPlaced(at target: Locator, look: NeverPlaced.Look, generation: Int) async {
        neverPlacedReloading = true
        defer { neverPlacedReloading = false }
        let file = Self.fileName(target.href.string)
        let limit = look.spinner ? NeverPlaced.spinnerLimit : NeverPlaced.blankLimit
        readerLog.notice("place: a chapter that never placed was reloaded: \(look.file ?? "none", privacy: .public) hidden\(look.spinner ? " under its spinner" : ", its spinner gone", privacy: .public), unchanged for \(limit.components.seconds, privacy: .public) s, at \(look.place ?? "no place", privacy: .public)")
        markForTest("reader.neverPlaced", "reloading \(file)")
        let watched = navigator
        let wanted = { [weak self] in self.map { !$0.closed && Self.sameJump($0.newestJump, target) && $0.navigator === watched } ?? false }
        if !reloadFailsForTest { prepareStandby(at: target) }
        let made = standby?.locator == target
        if holdReloadForTest, !reloadHolding { await holdReload(for: target) }
        // Its arrival says it was reloaded before the swap can show the reload's words: set after, a report sent as the
        // new page reported itself (the swap's own location report) would go without it.
        let wait = reloadLimit
        let promotion = await promote(for: target, within: wait, stillWanted: wanted,
                                      beforeSwap: { [weak self] in self?.arrival.recovered(.reload) })
        guard promotion == .swapped else {
            guard wanted() else {
                readerLog.notice("place: the reload of a chapter that never placed was dropped: a newer jump of his took over")
                if standby?.locator == target { dropStandby() }
                return
            }
            let miss = LastResort.ReloadMiss(made: made, stillInSlot: promotion == .notLoaded)
            readerLog.notice("place: the reload of a chapter that never placed \(miss.said(limit: wait), privacy: .public)")
            await showAtAnchor(target, on: watched, recovered: miss.recovered)
            return
        }
        markForTest("reader.neverPlaced", "reloaded \(file)")
        reloadedForTest = file
        // His jump's own go may have given up before this swap and landed where the old page stood: this is its landing.
        weakModel?.landedBySwap(at: target)
        markReloadShown(target)
        reloadedAnchorForTest = Self.anchorID(of: target)
        // Watched again only while no newer watch began meanwhile.
        if placementGeneration == generation { watchPlacement(toward: target, reloads: false) }
    }

    /// UI tests: `reader.reloadShown`, what the reload's page showed as it was swapped in: "anchor" when the page in
    /// view at the swap held the jump's anchor, else "elsewhere" with that page's range and the anchor's place. The
    /// page is the web view's own scroll offset, read at once as the swap returns, before the jump's landing or
    /// Readium's own late move can shift it; only the anchor's place is asked of the page after. A read taken later
    /// called a page swapped in at its file's head "anchor": probe run 46656728508's scroll view moved from 0 to the
    /// anchor 231 ms after the swap, and its page read came 193 ms after (gatefold#847).
    private func markReloadShown(_ target: Locator) {
        guard LaunchOptions.isUITest, let id = Self.anchorID(of: target) else { return }
        let shownNavigator = navigator
        guard let page = shownNavigator.viewIfLoaded, let scroll = Self.webViewOnScreen(in: page)?.scrollView,
              scroll.contentSize.width > 0 else {
            markForTest("reader.reloadShown", "elsewhere: no web view at the swap")
            return
        }
        let width = Double(scroll.contentSize.width)
        let start = Double(scroll.contentOffset.x) / width
        let end = (Double(scroll.contentOffset.x) + Double(scroll.bounds.width)) / width
        Task { @MainActor [weak self] in
            guard let self, self.navigator === shownNavigator else { return }
            let place = await self.progression(ofFragment: id)
            let value: String
            if let place, place >= start - 0.0001, place < end - 0.0001 {
                value = "anchor"
            } else {
                value = "elsewhere: page \(String(format: "%.4f-%.4f", start, end)), anchor \(place.map { String(format: "%.4f", $0) } ?? "none")"
            }
            self.markForTest("reader.reloadShown", value)
            readerLog.notice("UI test: the reload's page as swapped in: \(value, privacy: .public)")
        }
    }

    // MARK: The last resort

    /// The page the last resort showed, its navigator and chapter, while it is in front: jumps from it to another
    /// chapter go by a reload (`jumpByReload`).
    private var lastResortPage: (navigator: EPUBNavigatorViewController, file: String, target: Locator)?

    /// The last resort for a chapter that never placed and that its reload didn't bring: its page shown at `target`
    /// (his anchor), words rather than nothing. The page's own scripts measure where his anchor is, and its scroll view is
    /// moved there natively (#1097: Readium's own scroll, asked first until then, moved the page in its process while the
    /// scroll view stayed at the chapter's head); if they don't answer within `LastResort.scriptWait`, the scroll view is
    /// moved to the anchor's share of the chapter's text. Before the page is revealed it is measured again, and a miss is
    /// moved away until a look finds his anchor on screen (`LastResort.checkMoves` at most), and what is left logged in
    /// pages.
    /// Readium's navigator under it may still be `.jumping` (its go into the chapter never returned): it may refuse his
    /// turns there, and his place there isn't saved (gatefold#831). A jump from it goes by a reload (`goesByReload`).
    /// `recovered`: how its chapter's arrival reports it (`LastResort.ReloadMiss`).
    private func showAtAnchor(_ target: Locator, on watched: EPUBNavigatorViewController,
                              recovered: ChapterArrival.Recovered = .lastResort) async {
        let file = Self.fileName(target.href.string)
        guard navigator === watched, let page = navigator.viewIfLoaded, let web = Self.webViewOnScreen(in: page),
              web.scrollView.alpha < 0.01 else { return }
        // Still the page this jump watched, in front, with no newer jump of his: each wait below may outlive it.
        func current() -> Bool {
            !closed && Self.sameJump(newestJump, target) && navigator === watched
                && navigator.viewIfLoaded.flatMap({ Self.webViewOnScreen(in: $0) }) === web
        }
        let id = Self.anchorID(of: target)
        let past = lastResortPagePast ?? Self.pagePast(web, as: "the page in view")
        lastResortPagePast = nil
        readerLog.notice("place: the last resort's page is \(past, privacy: .public)")
        // Landed and measured only once the page's layout has what it is laid out from (`ReaderJS.layoutSettled`): its
        // load, its stylesheets and its fonts, heard on their events, never on frames, which a hidden page may not get.
        // Measured before its stylesheets came, the check found his anchor on screen, and the page, laid out again as they
        // came, was revealed with it 2 pages on (run 47676665399).
        // Probe (#1097): what the page does around its load, heard from a load listener added after Readium's, so the
        // order shows whether Readium's own load handling lays the page out again after the wait below ends.
        if !scriptsDeadForTest {
            let began: String
            do { began = "\(try await web.evaluateJavaScript(Self.loadProbe(id)) ?? "nil")" } catch { began = "unanswered: \(error)" }
            readerLog.notice("place: the last resort's load probe began with the document \(began, privacy: .public)")
        }
        layoutSettleBeganForTest?()
        let settle = await layoutSettles(web, within: LastResort.settleLimit)
        let settleText = settle.map { $0.settled ? "settled in \($0.ms) ms" : "still owed \($0.waiting.joined(separator: ", ")) at its \($0.ms) ms limit; landed as it stands" } ?? "didn't answer; landed as it stands"
        readerLog.notice("place: the last resort's page layout \(settleText, privacy: .public)")
        lastLayoutSettleForTest = settle
        guard current() else { return }
        scrollViewMovesUnheardForTest(web)
        // Landed by the scroll view alone; the page only measures (#1097). Readium's `scrollToId` used to land it, and
        // the page's own scripts were asked first (#950). On this hidden page, in a web view used for other pages before,
        // Readium's scroll moved the page in its own process while the scroll view stayed at the chapter's head, and the
        // page's own numbers stopped agreeing: its scrollX said 0 with his anchor's box at 24 one run, and with
        // scrollLeft at 4194 and the box at 279 the next (runs 47699752864 attempt 2 and 47707428802). The check said
        // on screen both times, and the page was revealed at the head, his anchor 9 pages on. A native move is what the
        // check's own moves already were, and the page hears those. So the page is measured once it and the scroll view
        // agree where it is (`anchorMiss`), and the scroll view is moved by the pages it measured, as the check moves a
        // miss away. If the page doesn't answer (`LastResort.scriptWait`), the scroll view lands on an estimate.
        lastAnchorMissChecked = false
        var how = "its measure"
        var miss: Int?
        if scriptsSlowForTest {
            try? await Task.sleep(for: LastResort.scriptWait)
        } else {
            miss = await anchorMiss(web, id: id, chapter: file)
        }
        guard current() else { return }
        if miss == nil {
            how = "an estimate"
            guard await landByEstimate(web, target: target, id: id, stillCurrent: current) else { return }
            // Scripts that answered too late to land it can still answer this.
            miss = await anchorMiss(web, id: id, chapter: file)
            guard current() else { return }
        }
        lastLandingMissForTest = miss
        // A miss is moved away, page by page, and looked at again once the page and its scroll view agree where it is
        // (`anchorMiss`); the page is revealed only when a look finds his anchor on screen, or at `LastResort.checkMoves`.
        // One move and a look weren't enough: a late scroll from the page's process put the page back at its head after
        // the move, the look said 9 pages off, and the page was revealed there (run 47660625696).
        let first = miss
        var moves = 0
        while true {
            while let off = miss, off != 0, moves < LastResort.checkMoves {
                scrollPages(web, by: off)
                moves += 1
                await pageScrollsBackForTest(web)
                miss = await anchorMiss(web, id: id, chapter: file)
                guard current() else { return }
            }
            // A fresh look just before the reveal, so the page is never shown on a look taken before something else
            // ran in it (run 47715240032: one look found him on screen, and 4 ms on he was 9 pages away).
            guard miss == 0, moves < LastResort.checkMoves else { break }
            let fresh = await anchorMiss(web, id: id, chapter: file)
            guard current() else { return }
            guard let fresh, fresh != 0 else { break }
            readerLog.notice("place: the last resort's look before the reveal found his anchor \(fresh, privacy: .public) pages off")
            miss = fresh
        }
        if moves > 0, let first {
            let held = miss == 0 ? "on screen after \(moves) moves" : "still \(miss.map(String.init) ?? "unchecked") pages off after \(moves) moves, the limit; shown as it stands"
            readerLog.notice("place: the last resort's page was \(first, privacy: .public) pages from his anchor; its scroll view moved it before it was shown, his anchor \(held, privacy: .public)")
        }
        lastCheckMovesForTest = moves
        guard current(), web.scrollView.alpha < 0.01 else { return }
        // The reader's to see from now on: its load is no longer watched.
        if let loadID = navigator.spreadLoads.first(where: { $0.webView === web })?.id,
           let shown = chapterLoads.shownAsItStands(loadID, ms: ReaderModel.ms(since: loadsClock)) {
            logLoads([shown])
        }
        lastResortRevealedAtForTest = web.scrollView.contentOffset
        web.scrollView.alpha = 1
        if let spread = web.superview { Self.stopSpinners(in: spread) }
        signMayChange()
        lastResortPage = (watched, file, target)
        lastResortShown = (.now, how)
        arrival.recovered(recovered)
        updateSign()
        readerLog.notice("place: a chapter that never placed is shown at his place in it, landed by \(how, privacy: .public)")
        markForTest("reader.neverPlaced", "shown at its anchor \(file)")
        lastAnchorMiss = miss
        lastAnchorMissChecked = true
        let missText = miss.map { $0 == 0 ? "on screen" : "missed by \($0) pages" } ?? "unchecked: the page's scripts didn't answer"
        readerLog.notice("place: the last resort's anchor is \(missText, privacy: .public)")
        markForTest("reader.anchorMiss", miss.map(String.init) ?? "unchecked")
        revealedForTest?()
        // The load probe's looks, at the reveal and 500 ms on: where the anchor was at each, in order.
        Task { @MainActor [weak self] in
            for when in ["revealed", "revealed +500 ms"] {
                if when != "revealed" { try? await Task.sleep(for: .milliseconds(500)) }
                guard let self else { return }
                let seen = await self.ask(web, "(window.__gatefoldLoadLook ? window.__gatefoldLoadLook(\(Self.jsString(when))) : null)", within: .seconds(1))
                if when != "revealed" {
                    readerLog.notice("place: the last resort's load probe saw \(seen ?? "unanswered", privacy: .public)")
                    self.loadProbeForTest = seen
                }
            }
        }
    }

    /// The load probe (#1097): a look at his anchor's box, the page's scroll and its width, now, inside a load listener
    /// added after Readium's (if the page hasn't loaded), a task and a frame after that load, on each resize of its body
    /// and on its scrolls, kept in order in the page. Answers the document's state as it began.
    private static func loadProbe(_ id: String?) -> String {
        """
        (function(id){
          var seen = [];
          function look(when) {
            if (seen.length >= 40) return seen;
            var e = id ? document.getElementById(id) : null;
            var r = e ? e.getBoundingClientRect() : null;
            var root = document.scrollingElement;
            seen.push(when + ': box ' + (r ? Math.round(r.left) : 'none') + ', scrollX ' + Math.round(window.scrollX)
              + ', across ' + (root ? root.scrollWidth : -1) + ', at ' + Math.round(performance.now()) + ' ms');
            return seen;
          }
          window.__gatefoldLoadLook = function(when) { look(when); return seen.join(' | '); };
          look('asked (' + document.readyState + ', ' + (document.URL.split('/').pop()) + ' from ' + performance.timeOrigin.toFixed(1) + ')');
          if (document.readyState !== 'complete') {
            window.addEventListener('load', function() {
              look('load, after Readium');
              setTimeout(function() { look('a task after load'); }, 0);
              requestAnimationFrame(function() { look('a frame after load'); });
            });
          }
          if (window.ResizeObserver && document.body) {
            new ResizeObserver(function() { look('body resized'); }).observe(document.body);
          }
          window.addEventListener('scroll', function() { look('scroll'); });
          return document.readyState;
        })(\(jsString(id ?? "")))
        """
    }

    /// The id his anchor names in its file, if any: a Contents entry's or a link's fragment.
    private static func anchorID(of target: Locator) -> String? {
        if let fragment = target.locations.fragments.first(where: { !$0.isEmpty && !$0.contains("=") }) { return fragment }
        let href = target.href.string
        guard let hash = href.firstIndex(of: "#") else { return nil }
        let fragment = String(href[href.index(after: hash)...]).removingPercentEncoding ?? ""
        return fragment.isEmpty ? nil : fragment
    }

    /// `s` as a JavaScript string literal (JSON's, which JavaScript reads as its own).
    private static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]), let array = String(data: data, encoding: .utf8) else { return "''" }
        return String(array.dropFirst().dropLast())
    }

    /// Runs `expression` in `web`, its value as JSON, or nil when it fails or doesn't answer within `limit`.
    private func ask(_ web: WKWebView, _ expression: String, within limit: Duration) async -> String? {
        if scriptsDeadForTest {
            try? await Task.sleep(for: limit)
            return nil
        }
        let once = AnswerOnce<String>()
        web.evaluateJavaScript("JSON.stringify((function(){ return \(expression); })()) || 'null'") { result, error in
            once.resume(error == nil ? (result as? String ?? "null") : nil)
        }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: limit)
            once.resume(nil)
        }
        let answer = await withCheckedContinuation { once.wait($0) }
        timer.cancel()
        return answer ?? nil
    }

    /// Scrolls the page natively to the anchor's share of the chapter's text (`LastResort.textPlace`), or to the
    /// target's progression when it names no id the file has. A right-to-left book's pages run from the right.
    /// False, without scrolling, when the page is no longer this jump's once the text is counted (`stillCurrent`).
    private func landByEstimate(_ web: WKWebView, target: Locator, id: String?, stillCurrent: () -> Bool) async -> Bool {
        nonisolated(unsafe) let book = publication
        let fraction = await Self.textShare(of: id, at: target.href, in: book) ?? target.locations.progression ?? 0
        guard stillCurrent() else { return false }
        let scroll = web.scrollView
        let width = scroll.bounds.width, height = scroll.bounds.height
        if pagesRunAcross {
            let pages = Int((scroll.contentSize.width / max(1, width)).rounded())
            var page = LastResort.page(at: fraction, of: pages)
            if navigator.settings.readingProgression == .rtl { page = max(0, pages - 1 - page) }
            scroll.setContentOffset(CGPoint(x: CGFloat(page) * width, y: scroll.contentOffset.y), animated: false)
        } else {
            let y = max(0, (scroll.contentSize.height - height) * fraction)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
        readerLog.notice("place: the page's scripts didn't answer; scrolled natively to \(String(format: "%.3f", fraction), privacy: .public) of its chapter's text")
        return true
    }

    /// The share of its chapter's text before the element with `id`, read and counted off the main thread.
    nonisolated private static func textShare(of id: String?, at href: AnyURL, in publication: Publication) async -> Double? {
        guard let id, let data = try? await BookOpener.appReading.withValue(true, operation: { try await publication.get(href)?.read().get() }),
              let html = String(data: data, encoding: .utf8),
              let place = LastResort.textPlace(ofID: id, inHTML: html), place.total > 0 else { return nil }
        return Double(place.offset) / Double(place.total)
    }

    /// How many pages the anchor is from the page the scroll view shows (0 is on screen): across, by its left edge,
    /// where pages run across; down, by its top, in scroll mode. Its place in the page is the page's own (its box plus the
    /// page's scroll), the page in view the scroll view's (`LastResort.miss(box:pageScroll:shownFrom:pageWidth:)`). Nil
    /// when its scripts don't answer, or there is no anchor to look for.
    /// Measured only once three agree where the page is: its `scrollX` (`scrollY` down the page), its scrolling element's
    /// `scrollLeft` (`scrollTop`), and the scroll view. A hidden page's own numbers can disagree: in #1097's run
    /// 47707428802 the check read his anchor's box at 279, scrollX 0, scrollLeft 4194, with the scroll view at 0, and
    /// found him on screen. While they disagree, the page is looked at again once it has heard where its scroll view is
    /// (`scrollsAgree`), at most `LastResort.checkMoves` times; still apart then, it is measured as it stands, and the log
    /// says so.
    /// A look counts only when the next look, a script call later, finds the same box, scroll and width. All three
    /// scrolls agreed in run 47715240032 and the look read his anchor's box at 279, while the load probe read 4218 on the
    /// same element a task before and 4 ms after, with no scroll or resize between: the page was laid out otherwise for a
    /// moment, and the one look took that as where he was. A look that doesn't hold is looked at again, within the same
    /// limit, and logged with both looks' page time so it can be placed among the load probe's.
    private func anchorMiss(_ web: WKWebView, id: String?, chapter: String) async -> Int? {
        guard let id else { return nil }
        let rect = "(function(){var e=document.getElementById(\(Self.jsString(id)));if(!e)return null;var r=e.getBoundingClientRect();var se=document.scrollingElement||document.documentElement, vv=window.visualViewport;return {n:[r.left, window.scrollX, r.top, window.scrollY, se.scrollLeft, se.scrollTop, vv?vv.pageLeft:-1, se.scrollWidth, se.scrollHeight, performance.now()], doc:document.URL, origin:performance.timeOrigin};})()"
        // Which document each look read: its URL and `performance.timeOrigin`, which each document gets as its
        // navigation starts, so two looks with the same origin read the same document (the load probe logs its own).
        var docs: [String] = []
        func look() async -> [Double]? {
            guard let json = await ask(web, rect, within: .seconds(1)), let data = json.data(using: .utf8),
                  let got = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let at = got["n"] as? [Double], at.count == 10 else { return nil }
            let doc = "\((got["doc"] as? String).map { ($0 as NSString).lastPathComponent } ?? "?") from \(String(format: "%.1f", (got["origin"] as? Double) ?? -1))"
            if docs.last != doc { docs.append(doc) }
            return at
        }
        // The web view's committed document, against the chapter's.
        let committed = web.url?.lastPathComponent ?? "none"
        defer {
            readerLog.notice("place: the last resort's looks read \(docs.joined(separator: ", then "), privacy: .public); the web view's committed document \(committed, privacy: .public)\(committed == chapter ? ", the chapter's" : ", not the chapter's \(chapter)", privacy: .public)")
        }
        let scroll = web.scrollView
        let across = pagesRunAcross, rtl = navigator.settings.readingProgression == .rtl
        var looks = 0
        while true {
            if await scrollsAgree(web, after: .scrollView) == false {
                readerLog.notice("place: the page's script and its scroll view didn't agree where the page is within 1 s of a move by the scroll view")
            }
            guard let first = await look(), let at = await look() else { return nil }
            let held = zip(first.prefix(9), at.prefix(9)).allSatisfy { abs($0 - $1) <= 0.5 }
            if !held {
                readerLog.notice("place: the last resort's look didn't hold: his anchor's box \(String(format: "%.0f", first[0]), privacy: .public) then \(String(format: "%.0f", at[0]), privacy: .public), the page's scroll \(String(format: "%.0f", first[1]), privacy: .public) then \(String(format: "%.0f", at[1]), privacy: .public), \(String(format: "%.0f", first[7]), privacy: .public) then \(String(format: "%.0f", at[7]), privacy: .public) across, at \(String(format: "%.0f", first[9]), privacy: .public) and \(String(format: "%.0f", at[9]), privacy: .public) ms")
                if looks >= LastResort.checkMoves { return nil }
                looks += 1
                continue
            }
            let box: Double, pageScroll: Double, elementScroll: Double, shown: Double, size: Double
            if across {
                size = Double(scroll.bounds.width)
                box = at[0]
                pageScroll = LastResort.scrollViewOffset(ofPageScroll: at[1], rightToLeft: rtl, contentWidth: Double(scroll.contentSize.width), pageWidth: size)
                elementScroll = LastResort.scrollViewOffset(ofPageScroll: at[4], rightToLeft: rtl, contentWidth: Double(scroll.contentSize.width), pageWidth: size)
                shown = Double(scroll.contentOffset.x)
            } else {
                // Down the page, WebKit's own scroll is the scroll view's below its top inset.
                size = Double(scroll.bounds.height)
                box = at[2]
                pageScroll = at[3]
                elementScroll = at[5]
                shown = Double(scroll.contentOffset.y + scroll.adjustedContentInset.top)
            }
            let miss = LastResort.miss(box: box, pageScroll: pageScroll, shownFrom: shown, pageWidth: size)
            let pageLength = across ? at[7] : at[8]
            let content = Double(across ? scroll.contentSize.width : scroll.contentSize.height)
            let sized = abs(content - pageLength) <= 1
            let agree = abs(pageScroll - elementScroll) <= 0.5 && abs(pageScroll - shown) <= 0.5 && sized
            readerLog.notice("place: the last resort's check measured his anchor's box at \(String(format: "%.0f", box), privacy: .public), the page's scroll \(String(format: "%.0f", pageScroll), privacy: .public), its scrolling element's \(String(format: "%.0f", elementScroll), privacy: .public), pageLeft \(String(format: "%.0f", at[6]), privacy: .public), the scroll view at \(String(format: "%.0f", shown), privacy: .public), \(across ? "across" : "down", privacy: .public) the page \(String(format: "%.0f", pageLength), privacy: .public) long and the scroll view's content \(String(format: "%.0f", content), privacy: .public), at \(String(format: "%.0f", at[9]), privacy: .public) ms: \(miss, privacy: .public) pages off, \(agree ? "the three agreeing" : "the three apart", privacy: .public)")
            if agree { return miss }
            // A native move is bounded by the scroll view's content, so it must have the page's length first.
            if !sized { await scrollViewTakesThePagesLength(web, across: across, within: .seconds(1)) }
            if looks >= LastResort.checkMoves {
                readerLog.notice("place: the last resort's check: the page's scroll, its scrolling element's and the scroll view still apart after \(looks, privacy: .public) looks, the limit; measured as it stands")
                return miss
            }
            looks += 1
        }
    }

    /// Waits until the page's layout has its load, its stylesheets and its fonts (`ReaderJS.layoutSettled`), or `limit`.
    /// Its answer, or nil when its scripts don't answer within half a second past that.
    private func layoutSettles(_ web: WKWebView, within limit: Duration) async -> ReaderJS.LayoutSettle? {
        if scriptsDeadForTest { return nil }
        let ms = Int(limit / .milliseconds(1))
        let once = AnswerOnce<ReaderJS.LayoutSettle>()
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: limit + .milliseconds(500))
            once.resume(nil)
        }
        defer { deadline.cancel() }
        web.callAsyncJavaScript(ReaderJS.layoutSettled, arguments: ["ms": ms], in: nil, in: .page) { result in
            once.resume(ReaderJS.settleAnswer(try? result.get()))
        }
        return await withCheckedContinuation { once.wait($0) }
    }

    /// Which side of a page last moved it: its scroll view (a native scroll) or its script (Readium's own scroll).
    private enum ScrollMover { case scrollView, page }

    /// True once the page's script and its scroll view see the page at the same place, false if they don't within a
    /// second, nil if the script doesn't answer at all. Each waits on its own event, as a laid-back page does (`remeasureLaidBack`), with nothing polled: after
    /// a native scroll, the script on its scroll events (`ReaderJS.scrollReaches`), since WebKit tells the page later;
    /// after the script's, the scroll view on its `contentOffset` (KVO), since the scroll view hears of it later.
    private func scrollsAgree(_ web: WKWebView, after moved: ScrollMover) async -> Bool? {
        if scriptsDeadForTest { return nil }
        let scroll = web.scrollView
        let across = pagesRunAcross, rtl = navigator.settings.readingProgression == .rtl
        // The scroll view's offset in the page's own terms: right to left, WebKit's scrollX runs from 0 at the right.
        let inPageTerms: @MainActor () -> Double = {
            across
                ? Double(scroll.contentOffset.x) - (rtl ? max(0, Double(scroll.contentSize.width - scroll.bounds.width)) : 0)
                : Double(scroll.contentOffset.y + scroll.adjustedContentInset.top)
        }
        let once = AnswerOnce<Bool>()
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            once.resume(false)
        }
        defer { deadline.cancel() }
        switch moved {
        case .scrollView:
            web.callAsyncJavaScript(ReaderJS.scrollReaches, arguments: ["axis": across ? "x" : "y", "to": inPageTerms(), "ms": 1000],
                                    in: nil, in: .page) { result in
                once.resume((try? result.get()) as? Bool)
            }
            return await withCheckedContinuation { once.wait($0) }
        case .page:
            guard let json = await ask(web, across ? "window.scrollX" : "window.scrollY", within: .seconds(1)),
                  let to = Double(json) else { return nil }
            return await scrollViewReaches(web, pageScroll: to)
        }
    }

    /// True once the scroll view shows the page at `to`, the page's own scroll (`window.scrollX` or `scrollY`, as its
    /// pages run), heard on its `contentOffset` (KVO); false if it doesn't within a second.
    private func scrollViewReaches(_ web: WKWebView, pageScroll to: Double) async -> Bool {
        let scroll = web.scrollView
        let across = pagesRunAcross, rtl = navigator.settings.readingProgression == .rtl
        // The scroll view's offset in the page's own terms: right to left, WebKit's scrollX runs from 0 at the right.
        let inPageTerms: @MainActor () -> Double = {
            across
                ? Double(scroll.contentOffset.x) - (rtl ? max(0, Double(scroll.contentSize.width - scroll.bounds.width)) : 0)
                : Double(scroll.contentOffset.y + scroll.adjustedContentInset.top)
        }
        let agree: @MainActor () -> Bool = { abs(inPageTerms() - to) <= 0.5 }
        if agree() { return true }
        let once = AnswerOnce<Bool>()
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            once.resume(false)
        }
        defer { deadline.cancel() }
        let watch = scroll.observe(\.contentOffset, options: [.new]) { _, _ in
            MainActor.assumeIsolated { if agree() { once.resume(true) } }
        }
        defer { watch.invalidate() }
        return await withCheckedContinuation { once.wait($0) } ?? false
    }

    /// Whether the page's pages run across (columns) rather than down (scroll mode), as Readium lays them out. Not from
    /// the scroll view's content size: a reused, hidden web view's scroll view can still have the size of the page it
    /// showed before (a one-page cover), and the last resort then measured his anchor down the page, by its top, and
    /// found him on screen with his anchor 9 pages across (run 47718999012: "box at 279", its top, while its left was
    /// 4218).
    private var pagesRunAcross: Bool { !navigator.settings.scroll }

    /// The columns the page is laid out in: the reader's, in pages; one, in Scroll, whose page runs down in a single
    /// column however many the reader's pages have. Waiting on two in Scroll held the switch's cover 8 s for columns
    /// that never come (main run 47729087291: "style 0 columns, paragraphs up to 987 pt wide, on a page 1376 pt wide,
    /// before its 2 landed; still not landed after 8.1 s").
    private var columnsLaidOut: Int { pagesRunAcross ? columns : 1 }

    /// Moves the page by `pages` whole pages, across or down as its pages run, within its content.
    private func scrollPages(_ web: WKWebView, by pages: Int) {
        let scroll = web.scrollView
        let width = scroll.bounds.width, height = scroll.bounds.height
        if pagesRunAcross {
            let x = min(max(0, scroll.contentOffset.x + CGFloat(pages) * width), max(0, scroll.contentSize.width - width))
            scroll.setContentOffset(CGPoint(x: x, y: scroll.contentOffset.y), animated: false)
        } else {
            let y = min(max(0, scroll.contentOffset.y + CGFloat(pages) * height), max(0, scroll.contentSize.height - height))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
    }

    // MARK: The loading sign

    /// A quiet loading sign over the page: over a veil held past a second, so he can tell his tap took, and over a page
    /// left bare under a jump still on its way (`LastResort.showsSign`).
    private lazy var loadingSign: UIActivityIndicatorView = {
        let sign = UIActivityIndicatorView(style: .medium)
        sign.hidesWhenStopped = true
        sign.isUserInteractionEnabled = false
        sign.isAccessibilityElement = true
        sign.accessibilityLabel = String(localized: "Loading the page")
        sign.accessibilityIdentifier = "reader.loadingSign"
        return sign
    }()
    /// Whether the sign is watched: from a veil going up, a jump setting out or a wait for a settled page
    /// (`whenSettled`), until none is left, no page is bare and the sign is down.
    private var signWatching = false
    private var signLookQueued = false
    /// The sign's one deadline: when a veil held or a page left bare brings it up with nothing else changing.
    private var signDeadline: Task<Void, Never>?
    /// Since when the page has been bare under a jump on its way, with no veil over it.
    private var bareSince: ContinuousClock.Instant?

    /// The sign is watched from now on, and looked at once.
    private func watchSign() {
        signWatching = true
        signMayChange()
    }

    /// Something the sign or a settled page reads changed: a veil, a jump on its way, a picture over the page, a
    /// spread's load or its showing (`spreadLoadChanged`), the page's own alpha. While the sign is watched, it is
    /// looked at once, on the main actor's next turn, however many changes came together. Nothing looks on a timer
    /// but its one deadline (gatefold#1000: it looked every 100 ms).
    private func signMayChange() {
        guard signWatching, !signLookQueued, !closed else { return }
        signLookQueued = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.signLookQueued = false
            self.lookAtSign()
        }
    }

    /// One look: the sign up or down, a settled page's waiters let go, and the deadline set again.
    private func lookAtSign() {
        signDeadline?.cancel()
        signDeadline = nil
        guard signWatching, !closed else { return }
        let on = updateSign()
        callSettleWaiters()
        if !on, veil == nil, !placementWatching, bareSince == nil, settleWaits.isEmpty {
            signWatching = false
            return
        }
        guard !on, let due = LastResort.signDue(veilHeld: veil == nil ? nil : veilTappedAt.map { ContinuousClock.now - $0 },
                                                bareFor: bareSince.map { ContinuousClock.now - $0 },
                                                underAJump: placementWatching), due > .zero else { return }
        signDeadline = Task { @MainActor [weak self] in
            try? await Task.sleep(for: due)
            guard !Task.isCancelled, let self else { return }
            self.signDeadline = nil
            self.lookAtSign()
        }
    }

    @discardableResult
    private func updateSign() -> Bool {
        let page = pageShowsNow
        // A bare page with no veil gets the sign whether or not a jump is on its way: a jump whose reload made no page
        // leaves one with nothing watching it. A picture over the page (a reflow's, a settle's) is not bare.
        if veil == nil, page == .bare, reflowCover == nil, settlePicture == nil { bareSince = bareSince ?? .now } else { bareSince = nil }
        let veilHeld = veil == nil ? nil : veilTappedAt.map { ContinuousClock.now - $0 } ?? .zero
        let on = LastResort.showsSign(veilHeld: veilHeld, bareFor: bareSince.map { ContinuousClock.now - $0 }, underAJump: placementWatching)
        if on {
            if loadingSign.superview == nil {
                loadingSign.alpha = 0
                view.insertSubview(loadingSign, belowSubview: curlHost.view)
                UIView.animate(withDuration: 0.2) { self.loadingSign.alpha = 1 }
                readerLog.notice("veil: the loading sign shows (\(veilHeld != nil ? "a veil held past 1 s" : self.placementWatching ? "a bare page under a jump on its way" : "a bare page, nothing on its way", privacy: .public))")
            }
            if let veil, let v = view.subviews.firstIndex(of: veil), let s = view.subviews.firstIndex(of: loadingSign), s < v {
                view.insertSubview(loadingSign, aboveSubview: veil)
            }
            // Over a veil, the sign sits on paper: the wash covers the old page's words first, so the sign never reads
            // as a stray glyph in the text (gatefold#997). The veil's page comes back with the new page's cross-fade.
            if veil != nil, let wash = veilWash, wash.alpha < 1 {
                UIView.animate(withDuration: 0.2) { wash.alpha = 1 }
            }
            loadingSign.center = CGPoint(x: navigator.view.frame.midX, y: navigator.view.frame.midY)
            loadingSign.startAnimating()
        } else if loadingSign.superview != nil {
            loadingSign.stopAnimating()
            loadingSign.removeFromSuperview()
        }
        return on
    }

    /// A resource's file name, as its web view's URL ends: no folders, no fragment.
    private static func fileName(_ href: String) -> String {
        let path = href.split(separator: "#").first.map(String.init) ?? href
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    /// UI tests: the page's spread for `file` loses its script's load messages, once
    /// (`EPUBNavigatorViewController.losesSpreadLoadMessages`). A counter's or the standby page's spread never does.
    private func loseLoadMessages(of file: String) {
        EPUBNavigatorViewController.losesSpreadLoadMessages = { [weak self] navigator, href in
            // The jump's navigator, then its reload's (`chapterLoadsToLose`), each once.
            guard let self, navigator === self.navigator || navigator === self.standby?.navigator, Self.fileName(href) == file,
                  !self.lostLoads.contains(ObjectIdentifier(navigator)) else { return false }
            self.lostLoads.append(ObjectIdentifier(navigator))
            self.chapterLoadLost = true
            if self.lostLoads.count >= self.chapterLoadsToLose { EPUBNavigatorViewController.losesSpreadLoadMessages = nil }
            self.markForTest("reader.chapterLoadLost", file)
            readerLog.notice("UI test: the jump's chapter \(file, privacy: .public) loses its load messages")
            return true
        }
    }
    private var chapterLoadLost = false
    /// The navigators that lost the chapter's load messages.
    private var lostLoads: [ObjectIdentifier] = []

    // MARK: Tests' seams for a chapter that never places

    /// Tests: the next jump's chapter loses its load messages, as `-GatefoldLoseChapterLoad` makes it in UI tests.
    var loseNextChapterLoad = false
    /// Tests: how many navigators lose it: 1, the jump's own; 2, its reload's too, so the reload never places either.
    var chapterLoadsToLose = 1
    /// Tests: the reload's page is never made, so the reload fails at once.
    var reloadFailsForTest = false
    /// Tests: the next reload of a chapter that never placed waits, its page made and loaded but not swapped in, until
    /// this is set false again (one at a time: a later reload meanwhile goes on). Let go onto a page already loaded,
    /// it is swapped in or dropped at once: no limit of its own runs out first, however long the test's next jump takes.
    /// Let go onto a page still loading, a test of a newer jump passed on its bug when the reload's wait ran out first,
    /// or another page took its slot (probe run 46720832123).
    var holdReloadForTest = false {
        didSet {
            guard !holdReloadForTest, let held = reloadHeld else { return }
            reloadHeld = nil
            held.resume()
        }
    }
    private var reloadHeld: CheckedContinuation<Void, Never>?
    /// A reload is held (`holdReloadForTest`), from its page's load on.
    private var reloadHolding = false
    /// Tests: the held reload's page has loaded, or left the slot unloaded (dropped, or another took it).
    private(set) var heldReloadLoadedForTest = false

    private func holdReload(for target: Locator) async {
        reloadHolding = true
        defer { reloadHolding = false }
        if let made = standby, made.locator == target { await made.ready.value }
        heldReloadLoadedForTest = true
        readerLog.notice("UI test: the held reload's page has loaded; it waits to be let go")
        guard holdReloadForTest else { return }
        await withCheckedContinuation { reloadHeld = $0 }
    }

    /// The clock the reader's deadlines run on (`DeadlineClock`): the real one, unless a test skips it past a deadline
    /// in which nothing happens.
    let deadlines = DeadlineClock()
    /// The place the page is being built again at, while it is (`rebuildPage`): a page that stopped answering, or whose
    /// web content process ended.
    private(set) var rebuildingAt: Locator?
    /// The times the page has been built again (`rebuildPage`).
    private(set) var pageRebuilds = 0
    /// Tests: a recovery holds the standby slot (as a jump's reload, a chapter that never placed, Try again or a stalled
    /// load's fresh page does), until set back.
    var recoverySlotHeldForTest = false { didSet { slotMayBeFree() } }
    /// How long a reload waits on its page before the last resort. It runs on `deadlines`, so a test whose reload never
    /// loads skips past it rather than waiting it out (gatefold#1062).
    private var reloadLimit: Duration { LastResort.reloadLimit }
    /// Tests: when a reload's wait on its standby page's load (`promote`, within `reloadLimit`) began on `deadlines`,
    /// while it waits.
    private(set) var reloadWaitForTest: ContinuousClock.Instant?
    /// Tests: the last reload's wait as it ended: how long it waited on `deadlines`, and whether its page loaded.
    private(set) var lastReloadWaitForTest: (waited: Duration, loaded: Bool)?
    /// Tests: a reload is waiting on a standby page whose web view has its file and has finished loading it (only its
    /// load messages lost), so a skip past its limit shows that page, words and headings in, as it stands
    /// (`swapInUnloadedStandby`). Its file alone isn't enough: a web view takes its URL as it starts the load, and a page
    /// shown then has none of the file's headings (gatefold#1066's first CI run).
    var reloadWaitHasItsPageForTest: Bool {
        guard reloadWaitForTest != nil, let next = standby, let page = next.navigator.viewIfLoaded,
              let web = Self.web(on: next.locator, in: page) else { return false }
        return !web.isLoading
    }
    /// Tests: the last resort's page doesn't answer scripts, so it lands by the estimate.
    var scriptsDeadForTest = false
    /// Tests: the page's scripts answer too late to land it (after `LastResort.scriptWait`), so it lands by the
    /// estimate, but answer the check after it.
    var scriptsSlowForTest = false
    /// Tests: just after the landing's check scrolls a miss away, the page scrolls itself back to its head, and the scroll
    /// view follows it there, as a late scroll from the page's process did in run 47660625696 (a probe that scrolled the
    /// page and put it back): the check's re-measure still said 9 pages off, and the page was revealed anyway.
    var pageScrollsBackAfterTheCheckForTest = false
    /// Tests: just before the last resort's script lands, its scroll view is moved two pages on natively, and the page is
    /// asked at once, before it can have heard of the move (#1097).
    var scrollViewMovesUnheardForTest = false
    private func scrollViewMovesUnheardForTest(_ web: WKWebView) {
        guard scrollViewMovesUnheardForTest else { return }
        scrollViewMovesUnheardForTest = false
        let scroll = web.scrollView
        scroll.contentOffset.x = min(scroll.contentOffset.x + 2 * scroll.bounds.width, max(0, scroll.contentSize.width - scroll.bounds.width))
        readerLog.notice("test: the last resort's scroll view moved to \(Int(scroll.contentOffset.x), privacy: .public) before its script, unheard")
    }
    /// Tests: how many times the last resort's check scrolled a miss away before its page was revealed.
    private(set) var lastCheckMovesForTest = 0
    /// Once, when `pageScrollsBackAfterTheCheckForTest`: once the page has heard of the check's move, it scrolls itself
    /// to its head, and the scroll view follows. Asked before the page hears of the move, its scroll to 0 is no move at
    /// all, and nothing follows (run 47664068895: revealed at 4194, the anchor on screen, the test green without a fix).
    private func pageScrollsBackForTest(_ web: WKWebView) async {
        guard pageScrollsBackAfterTheCheckForTest else { return }
        pageScrollsBackAfterTheCheckForTest = false
        _ = await scrollsAgree(web, after: .scrollView)
        _ = await ask(web, "(window.scrollTo(0, 0), true)", within: .seconds(1))
        _ = await scrollViewReaches(web, pageScroll: 0)
    }
    /// Tests: the scroll view is a spread before his as the late look looks at the screen, as
    /// `LaunchOptions.screenLagsPlace` leaves it in UI tests, so the late look must bring the screen to his words. Moved
    /// just before that look, after the late look's read of the page's script: moved as the restore's moves end, the
    /// script could hear the move before that read, and the late look's own jump to his words put the scroll view back on
    /// his spread, with no move left for the test to see (App runs 47695807388 and 47693060881).
    var screenLagsPlaceForTest = false
    private func screenLagsForTest() {
        guard screenLagsPlaceForTest, let scroll = Self.webViewOnScreen(in: navigator.view)?.scrollView,
              scroll.contentOffset.x >= scroll.bounds.width else { return }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x - scroll.bounds.width, y: scroll.contentOffset.y), animated: false)
        readerLog.notice("test: the scroll view left on the spread before his as the late look looks at the screen")
    }
    /// Tests: once the page has heard the late look's move of its scroll view onto his words' spread, the page scrolls
    /// itself back to where it was before the move, and the scroll view follows, as the page's stale scroll did on Real
    /// unfold (main runs 47602411844, 47661572439 and 47667449232: brought there, then back on the spread before his as
    /// the restore called the page placed). Once.
    var pageTakesBackTheMoveForTest = false
    /// Tests: how many restores have placed the page.
    private(set) var restoresPlacedForTest = 0
    /// Tests: how many times the late look has brought the scroll view to his words' spread, and how many late looks
    /// have ended.
    private(set) var lateLookMovesForTest = 0
    private(set) var lateLooksEndedForTest = 0
    /// Tests: asked after each of the late look's moves, once the page has agreed where it is, with the moves so far.
    var afterLateLookMoveForTest: (@MainActor (Int) async -> Void)?
    /// Tests: his finger goes down on the page and drags it, `forward`, from the page's middle, and stays there.
    func beginDragForTest(forward: Bool) {
        let point = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        dragBegan(at: point, forward: forward, finger: { point })
    }
    /// Tests: his finger lifts without turning, and the page springs back.
    func liftDragForTest() {
        dragLifted(complete: false, velocity: 0)
    }
    /// Once, when `pageTakesBackTheMoveForTest`: the page scrolls itself back to `from` once it agrees with its scroll
    /// view where it is, so its scroll is a move the scroll view follows (asked before the page has heard of the
    /// move, a scroll to where the page still is would be no move at all).
    private func pageTakesBackTheMoveForTest(_ web: WKWebView, to from: CGFloat?) async {
        guard pageTakesBackTheMoveForTest, let from else { return }
        pageTakesBackTheMoveForTest = false
        _ = await scrollsAgree(web, after: .scrollView)
        _ = await ask(web, "(window.scrollTo(\(Double(from)), window.scrollY), true)", within: .seconds(1))
        let back = await scrollViewReaches(web, pageScroll: Double(from))
        readerLog.notice("test: the page took back the late look's move to \(Int(from), privacy: .public); the scroll view followed \(back, privacy: .public)")
    }
    /// Tests: how many jumps have begun (`jumpStarts`), resends included.
    private(set) var jumpsStartedForTest = 0
    /// Tests: the anchor id of the jump whose reload was last swapped in.
    private(set) var reloadedAnchorForTest: String?
    /// Tests: when the judge last called a chapter that never placed.
    private(set) var neverPlacedAt: ContinuousClock.Instant?
    /// Tests: the chapter whose reload was last swapped in.
    private(set) var reloadedForTest: String?
    /// Tests: who took each jump's chapter load that stood still (`replaceStalled`): "watch", its placement watch, for
    /// a web view that loaded but never placed; "jump", the fresh page as the jump's reload, for one still loading.
    private(set) var stalledJumpOwnersForTest: [String] = []
    /// Tests: the chapter a jump from a last resort's page last reached by its reload.
    private(set) var jumpedByReloadForTest: String?
    /// Tests: when the last resort showed a chapter, and how it landed.
    private(set) var lastResortShown: (at: ContinuousClock.Instant, how: String)?
    /// Tests: where the last resort's page was scrolled, as its scroll view stood the moment it was revealed.
    private(set) var lastResortRevealedAtForTest: CGPoint?
    /// Tests: how many pages the last resort's landing missed his anchor by (0 on screen), nil when unchecked.
    private(set) var lastAnchorMiss: Int?
    /// Tests: how many pages the landing itself (its script's or the estimate's) missed his anchor by, before the check
    /// scrolled a miss away; nil when unchecked.
    private(set) var lastLandingMissForTest: Int?
    /// Tests: the last resort's page's wait for its layout to settle, as it ended (`layoutSettles`).
    private(set) var lastLayoutSettleForTest: ReaderJS.LayoutSettle?
    /// UI and host tests: the last resort's load probe's looks, in order, read 500 ms after its reveal (#1097).
    private(set) var loadProbeForTest: String?
    /// Tests: called as the last resort reveals its page.
    var revealedForTest: (() -> Void)?
    /// Tests: called as the last resort's page begins its wait for its layout to settle, before its landing.
    var layoutSettleBeganForTest: (() -> Void)?
    /// Tests: the last landing's check has run (its miss may still be nil: unchecked).
    private(set) var lastAnchorMissChecked = false
    /// Tests: the page count's counters are made and counting.
    var countingForTest: Bool { counter != nil }
    /// Tests: when the chapter beside the page was asked for (`prepareNextChapter`), each a web view and a page process.
    private(set) var chapterAsksForTest: [ContinuousClock.Instant] = []
    /// Tests: this book counts its pages or waits its turn to.
    var countHeldForTest: Bool { Self.countingTurns.holds(self) }
    /// Tests: a turn paused the count, which takes up again once turns are quiet.
    var countPausedForTest: Bool { countPausedForTurns }
    /// Tests: a turn is under way.
    var isTurningForTest: Bool { isTurning }
    /// Tests: the counters this host has made, each a web view with its own web content process.
    private(set) var countersMadeForTest = 0
    /// Tests: chapters counted, and each counter's web views' content processes as it counted its first chapter.
    private(set) var chaptersCountedForTest = 0
    private(set) var firstChapterProcessesForTest: [ObjectIdentifier: Set<Int32>] = [:]
    /// Tests: each counter made, in order, by identity. A count's counters are let go as it ends, so a test reads what
    /// they did from these and `firstChapterProcessesForTest`, which outlive them, not from the counters it holds now.
    private(set) var countersMadeIDsForTest: [ObjectIdentifier] = []
    /// Tests: when each web view behind the page that started a page process of its own was made: a counter or the
    /// standby page made with no kept web view for its first spread to take (`EPUBNavigatorViewController.hasWarmWebView`).
    private(set) var launchesForTest: [ContinuousClock.Instant] = []
    /// Notes a navigator behind the page made now, `takesKept` when its first spread takes the kept web view.
    private func noteBehindThePage(takesKept: Bool) {
        if !takesKept { launchesForTest.append(.now) }
    }
    private func noteMadeForTest(_ counting: EPUBNavigatorViewController) {
        let id = ObjectIdentifier(counting)
        countersMadeIDsForTest.append(id)
        // A counter let go frees its identity for the next one made: its first chapter is its own.
        firstChapterProcessesForTest[id] = nil
    }
    private func noteCountedForTest(by counting: EPUBNavigatorViewController) {
        chaptersCountedForTest += 1
        let id = ObjectIdentifier(counting)
        if firstChapterProcessesForTest[id] == nil {
            firstChapterProcessesForTest[id] = Set(Self.webViews(in: counting.view).compactMap(Self.webProcess))
        }
    }
    /// Tests: the web content processes of the counters this host holds now.
    var counterProcessesForTest: Set<Int32> { Set(counterProcessesByCounterForTest.values.flatMap { $0 }) }
    /// Tests: each counter this host holds now, by identity, with its web views' content processes (a counter loads
    /// each chapter in a web view of its own).
    var counterProcessesByCounterForTest: [ObjectIdentifier: Set<Int32>] {
        Dictionary(((counter?.counters.navigators ?? []) + (pausedCounters?.navigators ?? [])).map {
            (ObjectIdentifier($0), Set(Self.webViews(in: $0.view).compactMap(Self.webProcess)))
        }, uniquingKeysWith: { a, b in a.union(b) })
    }

    private static func webViews(in view: UIView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(webViews)
    }

    /// A web view's web content process (WebKit's own `_webProcessIdentifier`), or nil where WebKit has none to give.
    static func webProcess(_ web: WKWebView) -> Int32? {
        let key = "_webProcessIdentifier"
        guard web.responds(to: NSSelectorFromString(key)), let pid = (web.value(forKey: key) as? NSNumber)?.int32Value,
              pid > 0 else { return nil }
        return pid
    }
    /// Tests: this host counts pages at all (`counterLimit` above 0): its test's `countersInTests`, a UI test's
    /// launch setting or `counters`, as it read them when it was made.
    var countsPagesForTest: Bool { counterLimit > 0 }
    /// Tests: the web view in view.
    var webOnScreenForTest: WKWebView? { navigator.viewIfLoaded.flatMap { Self.webViewOnScreen(in: $0) } }
    /// Tests: what the screen shows now: the page, the loading sign, a veil.
    var screenForTest: (page: PageShows, sign: Bool, veil: Bool) {
        (pageShowsNow, loadingSign.superview != nil && loadingSign.isAnimating, veil != nil)
    }
    /// Tests: a tap on the reader at `point`, in the page's coordinates.
    func tapForTest(at point: CGPoint) { _ = handleTap(at: point) }

    /// UI tests: a 1-point marker `id`, its value `value`, kept from then on.
    /// UI tests: the open's cover cap first fired this many ms after the open (`ReaderModel.forceReady`); kept at the first.
    func markCoverCapFired(afterMs: Int) {
        guard testMarkers["reader.coverCapFired"] == nil else { return }
        markForTest("reader.coverCapFired", "\(afterMs)")
    }

    private func markForTest(_ id: String, _ value: String) {
        guard LaunchOptions.isUITest else { return }
        let marker = testMarkers[id] ?? {
            let marker = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            marker.isAccessibilityElement = true
            marker.isUserInteractionEnabled = false
            marker.accessibilityIdentifier = id
            view.addSubview(marker)
            testMarkers[id] = marker
            return marker
        }()
        marker.accessibilityValue = value
    }
    private var testMarkers: [String: UIView] = [:]

    /// UI tests: where the load of the chapter kept beside the page stands (`reader.keptChapter`): "loading" from the ask
    /// (`prepareNextChapter`), then "shown" once Readium shows it (its spinner stopped), or how else it ended. The kept
    /// chapter's spread is the first to begin after the ask: the page in view is already loaded.
    private enum KeptChapterLoad { case none, asked, loading(Int) }
    private var keptChapterLoadForTest = KeptChapterLoad.none

    private func noteKeptChapterForTest(_ load: EPUBNavigatorViewController.SpreadLoad,
                                        _ event: EPUBNavigatorViewController.SpreadLoadEvent) {
        guard LaunchOptions.isUITest else { return }
        switch (keptChapterLoadForTest, event) {
        case (.asked, .began): keptChapterLoadForTest = .loading(load.id)
        case (.loading(let id), .shown) where id == load.id:
            keptChapterLoadForTest = .none
            markForTest("reader.keptChapter", "shown")
        case (.loading(let id), .spinnerStopped), (.loading(let id), .failed), (.loading(let id), .cleared),
             (.loading(let id), .terminated):
            guard id == load.id else { return }
            keptChapterLoadForTest = .none
            markForTest("reader.keptChapter", "ended: \(event)")
        default: break
        }
    }
    /// UI tests: each page load's wait for its document request to reach the server, in ms (gatefold#94).
    private var requestWaitsForTest: [Int] = []

    #if DEBUG
    /// UI tests: `reader.searchClose`, whether the search sheet's newest close found its field still editing
    /// (`SearchClose.probe`), on the reader, which stays up after the sheet has gone. And who holds the keys:
    /// `reader.keysHolder` now, `reader.keysBeforeSearch` as the newest search sheet opened, and `reader.keysAtArrival`
    /// as its jump was done (`KeysHolder`).
    /// And `reader.copies`: how many times the pasteboard has changed in this launch; in a UI test, `reader.lastCopy`,
    /// what the newest copy was. And `reader.recoveredWord`, the word the newest recovered press selected.
    private static var copiesForTest = 0
    /// UI tests on synthetic books: what the newest copy put on the pasteboard (`reader.lastCopy`).
    private static var lastCopyForTest = ""
    private var copiesWatch: NSObjectProtocol?
    private func markSearchCloseForTest() {
        let reads: [(String, () -> String)] = [
            ("reader.searchClose", { SearchClose.probe }),
            ("reader.keysHolder", { [weak self] in self?.keysHolder().rawValue ?? "" }),
            ("reader.keysBeforeSearch", { [weak self] in self?.keysBeforePanel?.rawValue ?? "" }),
            ("reader.keysAtArrival", { [weak self] in self?.keysAtArrivalProbe ?? "" }),
            ("reader.longPresses", { [weak self] in
                self.map {
                    let p = $0.longPressesProbe
                    return "\(p.total) on words, \(p.dropped) dropped, \(p.recovered) recovered, \(p.offWords) off words"
                } ?? ""
            }),
            ("reader.recoveredWord", { [weak self] in self?.recoveredWordProbe ?? "" }),
            ("reader.postcheckMenus", { [weak self] in String(self?.postcheckMenusProbe ?? 0) }),
            ("reader.copies", { String(Self.copiesForTest) }),
            ("reader.lastCopy", { Self.lastCopyForTest }),
        ]
        copiesWatch = NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification, object: nil,
                                                             queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.copiesForTest += 1
                if LaunchOptions.isUITest { Self.lastCopyForTest = UIPasteboard.general.string ?? "" }
            }
        }
        for (id, read) in reads {
            let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            marker.isAccessibilityElement = true
            marker.isUserInteractionEnabled = false
            marker.accessibilityIdentifier = id
            marker.read = read
            view.addSubview(marker)
        }
    }

    /// UI tests: the times the app stopped being active (`TouchCount.resignedActive`), on a marker that stays up with the
    /// reader, so a test reads it after Contents has closed as well as before. A swipe iOS takes for its own (a pull from
    /// the screen's top edge) makes the app resign active, whether or not Contents also closed (App run 46762668411).
    /// Kept current by observing the count, not by reading it on a timer.
    private func markResignedActiveForTest() {
        withObservationTracking {
            markForTest("reader.resignedActive", String(TouchCount.shared.resignedActive))
        } onChange: { [weak self] in
            Task { @MainActor in self?.markResignedActiveForTest() }
        }
    }

    /// UI tests: the last drag the app saw (`TouchCount.lastDrag`), on a marker that stays up with the reader, so a swipe
    /// test can say what became of its swipe in the app whether Contents closed or not.
    private func markLastDragForTest() {
        withObservationTracking {
            markForTest("reader.lastDrag", TouchCount.shared.lastDrag)
        } onChange: { [weak self] in
            Task { @MainActor in self?.markLastDragForTest() }
        }
    }
    #endif

    /// UI tests (`-GatefoldHoldBackSends`): Back's sends still to be taken at their chapter's start, the
    /// load held meanwhile; armed by the first.
    private var heldSendsArmed = false, heldSends = 0

    // MARK: Jumps

    /// The veil's wash of paper over the old page's picture (`veiledJump`).
    private weak var veilWash: UIView?
    private var veil: UIView? {
        didSet {
            if veil == nil { veilTappedAt = nil; signMayChange() } else { watchSign() }
            if veil == nil, let forward = turnAfterVeil {
                turnAfterVeil = nil
                // Once whoever lifted it has finished taking it down.
                Task { @MainActor [weak self] in self?.turnKeptForVeil(forward: forward) }
            }
        }
    }

    /// His swipe under a jump's veil turns once the veil lifts (gatefold#1159); the newest swipe's direction wins.
    private func turnOnceVeilLifts(forward: Bool) {
        guard veil != nil else { return turnKeptForVeil(forward: forward) }
        readerLog.notice("turn: \(forward ? "forward" : "back", privacy: .public) waits for the jump's veil to lift (his swipe under it)")
        turnAfterVeil = forward
    }

    private func turnKeptForVeil(forward: Bool) {
        guard !closed else { return endDeferredSwipe() }
        readerLog.notice("turn: \(forward ? "forward" : "back", privacy: .public) goes, the veil it waited for lifted")
        deferredSwipe?.add(.turn)
        turn(forward: forward)
    }
    /// When the jump under the veil was asked for: a veil held `LastResort.veilSignAfter` from then shows the loading
    /// sign, so he can tell his tap took.
    private var veilTappedAt: ContinuousClock.Instant? {
        didSet { signMayChange() }
    }
    /// A jump has begun (its old page is being pictured for the veil): no tap or swipe turns meanwhile.
    private var jumpStarting = false {
        didSet {
            // A jump he makes after his swipe is his newest move: the swipe's kept turn gives way to it.
            guard jumpStarting, let forward = turnAfterVeil else { return }
            turnAfterVeil = nil
            readerLog.notice("turn: \(forward ? "forward" : "back", privacy: .public) kept for the veil gives way to a newer jump")
            endDeferredSwipe()
        }
    }

    // MARK: Chapter arrival (gatefold#94)

    /// The turn or jump whose chapter is on its way, timed from his ask to its words (`ChapterArrival`).
    private var arrival = ChapterArrival()
    private var arrivalAsked = ContinuousClock.now
    private var arrivalWatch: Task<Void, Never>?
    /// How often the page is looked at while a chapter is on its way.
    private static let arrivalLookEvery = Duration.milliseconds(50)

    /// The page as the chapter watch sees it: the web view in view, its document, how many it has had, and whether
    /// the page shows words.
    private func arrivalLook() -> ChapterArrival.Look {
        let ms = ReaderModel.ms(since: arrivalAsked)
        guard let page = navigator.viewIfLoaded, let web = Self.webViewOnScreen(in: page) else {
            return .init(ms: ms, view: nil, document: nil, documents: 0, words: false)
        }
        let list = web.backForwardList
        return .init(ms: ms, view: ObjectIdentifier(web), document: list.currentItem.map(ObjectIdentifier.init),
                     documents: list.backList.count + (list.currentItem == nil ? 0 : 1), words: pageShows() == .words)
    }

    /// Tests: every arrival sent, in order.
    private(set) var arrivalReportsForTest: [ChapterArrival.Report] = []

    /// No turn or jump in this process has moved into another chapter yet: the next is the first since launch, so
    /// devices' numbers for it can be told from the rest.
    private static var noArrivalYet = true
    /// The chapter on its way (or just arrived) is the first since launch.
    private var arrivalIsFirst = false

    private func sendArrival(_ report: ChapterArrival.Report?, ms: Int) {
        guard let report else { return }
        arrivalReportsForTest.append(report)
        let first = arrivalIsFirst
        readerLog.notice("chapter arrival: \(report.via.rawValue, privacy: .public) from \(report.from?.rawValue ?? "-", privacy: .public) showed its words \(report.bucket, privacy: .public) (\(ms, privacy: .public) ms), web view \(report.webView.rawValue, privacy: .public), first since launch \(first, privacy: .public), recovered by \(report.recovered?.rawValue ?? "-", privacy: .public), \(report.outcome.rawValue, privacy: .public)")
        GatefoldTelemetry.shared.capture("gatefold_chapter_arrival",
                                         properties: GatefoldTelemetry.chapterArrivalProperties(report, firstSinceLaunch: first))
    }

    /// He asked for a page by `via`. A chapter still on its way is ended first.
    private func askArrival(_ via: ChapterArrival.Via, from: ChapterArrival.From? = nil) {
        arrivalWatch?.cancel()
        arrivalWatch = nil
        let ms = ReaderModel.ms(since: arrivalAsked)
        // The chapters kept ready beside his (gatefold#1142): a chapter that comes in one of these was in before he asked.
        let look = arrivalLook()
        let kept = Set(navigator.spreadLoads.filter { $0.isLoaded && ObjectIdentifier($0.webView) != look.view }
            .map { ObjectIdentifier($0.webView) })
        let ended = arrival.ask(via, from: from, look: look, kept: kept)
        sendArrival(ended, ms: ms)
        arrivalAsked = .now
    }

    /// The navigator has moved. Into another chapter, the page is looked at until its words show. Once per ask: a jump
    /// judged never placed has already moved (`arrivalRecovering`).
    private func arrivalMoved() {
        guard arrival.awaitsMove else { return }
        let report = arrival.moved(arrivalLook())
        if report != nil || arrival.isWatching {
            arrivalIsFirst = Self.noArrivalYet
            Self.noArrivalYet = false
        }
        sendArrival(report, ms: ReaderModel.ms(since: arrivalAsked))
        watchArrival()
    }

    /// A jump's chapter was judged never to place, and its recovery begins. The verdict is the jump's move: one whose go
    /// never returns was never said to have moved, and reported nothing at all.
    private func arrivalRecovering() {
        let starts = arrival.awaitsMove
        arrival.recovering(arrivalLook())
        guard starts, arrival.isWatching else { return }
        arrivalIsFirst = Self.noArrivalYet
        Self.noArrivalYet = false
        watchArrival()
    }

    /// Looks at the page while a chapter is on its way, until its report.
    private func watchArrival() {
        arrivalWatch?.cancel()
        guard arrival.isWatching else { arrivalWatch = nil; return }
        arrivalWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.arrivalLookEvery)
                guard !Task.isCancelled, let self, self.arrival.isWatching else { return }
                let look = self.arrivalLook()
                self.sendArrival(self.arrival.look(look), ms: look.ms)
            }
        }
    }

    /// A turn, `go` its move: timed when it moves into another chapter.
    private func arrivalTurn(_ go: () async -> Bool) async -> Bool {
        askArrival(.turn)
        let moved = await go()
        if moved { arrivalMoved() } else { dropArrival() }
        return moved
    }

    /// A jump from where he tapped for it, `body` its move. A Cloud place's landing goes, settles, then puts his words on
    /// top of the left page and records them; timed to the end of all that, main's App run 46568767335 (ipad-place-late)
    /// said 28196 ms for a landing whose words were on screen at 15.8 s. So while the move runs, each report of the page
    /// (`jumpMayHaveMoved`) asks whether it has left the page he asked from, and from then on it is watched for its words
    /// as a turn's is.
    private func arrivalJump(from: ChapterArrival.From, _ body: @escaping () async -> Void) -> () async -> Void {
        { [weak self] in
            self?.askArrival(.jump, from: from)
            self?.jumpMoving += 1
            await body()
            self?.jumpMoving -= 1
            self?.arrivalMoved()
        }
    }
    /// Jumps whose moves are still running.
    private var jumpMoving = 0

    /// Readium reported the page (a standby page swapped in reports too): if a jump's move is still running and the page
    /// has left the one he asked from, the jump has moved. Asked on that callback, not on a timer. A jump judged never
    /// placed has its move from the verdict (`arrivalRecovering`).
    private func jumpMayHaveMoved() {
        guard jumpMoving > 0, arrival.awaitsMove, arrival.leftAsked(arrivalLook()) else { return }
        arrivalMoved()
    }

    /// The move was taken back: nothing to count.
    private func dropArrival() {
        arrivalWatch?.cancel()
        arrivalWatch = nil
        arrival.drop()
    }

    /// The book closed, or he left the app: a chapter still on its way past 5 s, or still recovering, is sent as left.
    private func endArrival() {
        arrivalWatch?.cancel()
        arrivalWatch = nil
        let ms = ReaderModel.ms(since: arrivalAsked)
        sendArrival(arrival.end(ms: ms), ms: ms)
    }

    // MARK: Chapter loads (gatefold#94)

    /// Where each spread still loading stands, by Readium's id for its spread (`ChapterLoads`), for the log: a load that
    /// never ends leaves its page blank for minutes, and this says whether it is stuck before its document's request
    /// reached the navigator's server, at the server, or after its answer. Nothing is loaded again.
    private var chapterLoads = ChapterLoads<Int>()
    /// The same for the standby page behind this one, while there is one: a reload's page that never loads says how
    /// far its request got (main run 46568767335's waited 30 s and said nothing).
    private var standbyLoads = ChapterLoads<Int>()
    /// The page's own loads' name in the log; only theirs give the UI tests' still marks.
    private static let pageLoads = "chapter load"
    private let loadsClock = ContinuousClock.now
    /// The app is out of the foreground: its loads are throttled, not stalled, so none is looked at.
    private var loadsPaused = UIApplication.shared.applicationState == .background
    /// Each still mark told, as the UI test reads it: "still ms:request:answer:looks", with 1, 0 or ? (not followed).
    private var stillMarks: [String] = []
    private var foregroundObservers: [NSObjectProtocol] = []
    /// A look is on its way: one, on the main actor's next turn, however many moves ask for it.
    /// The pages a look is queued for.
    private var lookQueued: Set<LoadsPage> = []
    /// The page in front, or the standby page behind it: which one's loads a look reads.
    private enum LoadsPage { case front, standby }
    /// The next look when nothing moves first: the earliest still mark of any load watched (`ChapterLoads.nextDueMs`).
    private var loadsDeadline: Task<Void, Never>?
    /// Each watched spread's web view, followed for a change to its load that Readium tells no event for: whether it
    /// is loading, its progress, its document.
    private var webViewWatches: [ObjectIdentifier: [NSKeyValueObservation]] = [:]
    /// Tests: how many times the spreads' loads have been looked at.
    private(set) var loadLooksForTest = 0

    /// Looks at the spreads' loads on the main actor's next turn: a load moved, or spreads may be laid out anew
    /// (gatefold#859). Nothing looks on a timer: a load that stands still is looked at when its next still mark is due.
    /// `pages`, the ones whose loads moved or may have: a move of the standby page behind looks at its loads only.
    private func lookSoon(_ pages: Set<LoadsPage> = [.front, .standby]) {
        if foregroundObservers.isEmpty, !closed { watchForeground() }
        guard !closed, !pages.isSubset(of: lookQueued) else { return }
        let first = lookQueued.isEmpty
        lookQueued.formUnion(pages)
        guard first else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let pages = self.lookQueued
            self.lookQueued = []
            self.lookNow(pages)
        }
    }

    /// One look at `pages`' loads, then the web views to follow and the next deadline.
    private func lookNow(_ pages: Set<LoadsPage> = [.front, .standby]) {
        guard !closed, !loadsPaused else { return }
        loadLooksForTest += 1
        if pages.contains(.front) { lookAtLoads() }
        if pages.contains(.standby), let standby = standby?.navigator {
            lookAtLoads(of: standby, into: &standbyLoads, as: "standby load")
            freshPageSteps(of: standby)
        }
        followWebViews()
        armLoadsDeadline()
    }

    /// Follows the web view of each spread still loading, and lets go of the rest.
    private func followWebViews() {
        let pages: [(EPUBNavigatorViewController, LoadsPage)] = [(navigator, .front)] + (standby.map { [($0.navigator, .standby)] } ?? [])
        let loading = pages.flatMap { page, which in page.spreadLoads.filter { !$0.isLoaded }.map { ($0.webView, which) } }
        let keep = Set(loading.map { ObjectIdentifier($0.0) })
        for id in webViewWatches.keys where !keep.contains(id) { webViewWatches[id] = nil }
        for (web, which) in loading where webViewWatches[ObjectIdentifier(web)] == nil {
            let moved: @Sendable () -> Void = { [weak self] in Task { @MainActor [weak self] in self?.lookSoon([which]) } }
            webViewWatches[ObjectIdentifier(web)] = [
                web.observe(\.isLoading) { _, _ in moved() },
                web.observe(\.estimatedProgress) { _, _ in moved() },
                web.observe(\.url) { _, _ in moved() },
            ]
        }
    }

    /// The one deadline: a look when the next still mark of any load watched is due.
    private func armLoadsDeadline() {
        loadsDeadline?.cancel()
        loadsDeadline = nil
        guard !closed, let due = [chapterLoads.nextDueMs, standbyLoads.nextDueMs].compactMap({ $0 }).min() else { return }
        let wait = max(due - ReaderModel.ms(since: loadsClock), 0)
        loadsDeadline = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.loadsDeadline = nil
            // The page whose mark is due: a standby's mark doesn't look at the page in front, nor the other way round.
            let now = ReaderModel.ms(since: self.loadsClock)
            var pages: Set<LoadsPage> = []
            if let front = self.chapterLoads.nextDueMs, front <= now { pages.insert(.front) }
            if let behind = self.standbyLoads.nextDueMs, behind <= now { pages.insert(.standby) }
            self.lookNow(pages.isEmpty ? [.front, .standby] : pages)
        }
    }

    /// Off the foreground, loads are throttled: their still time starts again on the way out and on the way back.
    private func watchForeground() {
        // As it is now: a host made off the foreground may have missed the way back.
        loadsPaused = UIApplication.shared.applicationState == .background
        let center = NotificationCenter.default
        let leave: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.loadsPaused = true
                self.chapterLoads.restartStillTime(ms: ReaderModel.ms(since: self.loadsClock))
                self.standbyLoads.restartStillTime(ms: ReaderModel.ms(since: self.loadsClock))
            }
        }
        foregroundObservers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: leave),
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: leave),
            // He left the app: a chapter still on its way is sent as left, not lost if iOS ends the app meanwhile.
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A leaf is a whole screen's pixels: none is kept while he is away.
                    self.readyLeaf.drop(.background)
                    self.endArrival()
                    // Kept, not sent: iOS may end the app before a send finishes. Sent at the next launch or return.
                    GatefoldTelemetry.shared.captureLater(self.turnFrames.take(), sent: .left, pipeline: MetalCurl.pipeline)
                    GatefoldTelemetry.shared.captureLater(self.longPresses.take(), sent: .left)
                    GatefoldTelemetry.shared.captureLater(self.serverWaits.take(), sent: .left)
                    GatefoldTelemetry.shared.captureLater(self.shownWaits.take(), sent: .left)
                    GatefoldTelemetry.shared.captureLater(self.refusedJumpCounts.take(), sent: .left)
                }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.loadsPaused = false
                    self.chapterLoads.restartStillTime(ms: ReaderModel.ms(since: self.loadsClock))
                    self.standbyLoads.restartStillTime(ms: ReaderModel.ms(since: self.loadsClock))
                    self.lookSoon()
                }
            },
        ]
    }

    /// One look at the navigator's spreads, logged. False while the navigator has no spread laid out.
    @discardableResult
    private func lookAtLoads() -> Bool { lookAtLoads(of: navigator, into: &chapterLoads, as: Self.pageLoads) }

    /// One look at `page`'s spreads, kept in `loads` and logged as `what`. False while it has no spread laid out.
    @discardableResult
    private func lookAtLoads(of page: EPUBNavigatorViewController, into loads: inout ChapterLoads<Int>, as what: String) -> Bool {
        let laidOut = page.spreadLoads
        if LaunchOptions.isUITest { laidOut.forEach { _ = webViewNumber($0.webView) } }
        let looks = laidOut.map { spread in
            let web = spread.webView, list = web.backForwardList
            return ChapterLoads<Int>.Look(
                id: spread.id, loaded: spread.isLoaded,
                state: .init(loading: web.isLoading, progress: web.estimatedProgress,
                             document: list.currentItem.map { ObjectIdentifier($0).hashValue },
                             documents: list.backList.count + (list.currentItem == nil ? 0 : 1),
                             requested: spread.requestReached, answered: spread.responseFinished,
                             serve: spread.serve.map(Self.requestServe)))
        }
        let events = loads.look(looks, ms: ReaderModel.ms(since: loadsClock))
        if what == Self.pageLoads {
            if case let .asked(before) = openNeighbour {
                let shown = page.viewIfLoaded.flatMap { Self.webViewOnScreen(in: $0) }
                if let load = laidOut.first(where: { !before.contains($0.id) && $0.webView !== shown }) {
                    openNeighbour = .seen(load.id)
                }
            }
            for event in events where event.what == .requestReached {
                let kind: ServerWaits.Kind = loads.isFirstDocument(event.id) == false ? .later : .first
                if case let .seen(id) = openNeighbour, id == event.id {
                    openNeighbour = .counted(id)
                    serverWaits.openNeighbour(ms: event.ms)
                    readerLog.notice("chapter load: load \(id, privacy: .public) is the open's first chapter kept beside the page, counted apart (gatefold#94)")
                }
                if let batch = serverWaits.add(kind, ms: event.ms) { GatefoldTelemetry.shared.capture(batch, sent: .batch) }
            }
            // When he could first turn into the open's chapter kept beside the page: once it has loaded, from his ask
            // and from his page showing (gatefold#94). Its request's wait above starts when its load is first seen, so
            // a load held back before its web view is made would shorten that wait without readying it any sooner.
            if let id = openNeighbour?.load, let model = weakModel, laidOut.first(where: { $0.id == id })?.isLoaded == true {
                openNeighbour = .ready
                let fromOpen = Int(Date().timeIntervalSince(model.askedAt) * 1000)
                let fromShown = model.firstPageShownAt.map { Int(Date().timeIntervalSince($0) * 1000) }
                readerLog.notice("chapter load: load \(id, privacy: .public), the open's first chapter kept beside the page, is ready to turn into \(fromOpen, privacy: .public) ms after the open, \(fromShown ?? -1, privacy: .public) ms after his page showed (gatefold#94)")
                markForTest("reader.openNeighbourReady", "\(fromOpen),\(fromShown ?? -1)")
            }
            // A request at the server that stands still unanswered, counted once a load by how far the server got.
            for event in events {
                guard case .stoodStill = event.what, event.requested == true, event.answered == false,
                      let serve = event.serve, unansweredCounted.insert(event.id).inserted else { continue }
                serverWaits.unanswered(serve)
            }
            // A load whose request still hadn't reached the server at its first still mark, counted once a load by
            // kind: the stall before the server (gatefold#94).
            for event in events {
                guard case .stoodStill = event.what, event.requested == false,
                      unreachedCounted.insert(event.id).inserted else { continue }
                serverWaits.unreached(loads.isFirstDocument(event.id) == false ? .later : .first)
            }
        }
        logLoads(events, as: what)
        return !laidOut.isEmpty
    }

    /// How far the navigator's server got with a spread's document request, as the reader keeps it, with when it
    /// reached each step (gatefold#94).
    static func requestServe(_ serve: DocumentServe) -> RequestServe {
        func kept(_ stage: DocumentServe.Stage) -> RequestServe.Stage {
            switch stage {
            case .started: .started
            case .resourceReady: .resourceReady
            case .lengthRead: .lengthRead
            case .fileOpened: .fileOpened
            case .bodyRead: .bodyRead
            case .readDone: .readDone
            case .responseSent: .responseSent
            }
        }
        let times = Dictionary(uniqueKeysWithValues: serve.msSinceStart.map { (kept($0.key), $0.value) })
        return RequestServe(stage: kept(serve.stage), cacheHit: serve.cacheHit, stopped: serve.stopped, msSinceStart: times)
    }

    private func logLoads(_ events: [ChapterLoads<Int>.Event], as what: String = pageLoads) {
        let marks = what == Self.pageLoads
        func said(_ known: Bool?, _ yes: String, _ no: String) -> String { known.map { $0 ? yes : no } ?? "not followed" }
        for event in events {
            let id = event.id, ms = event.ms
            switch event.what {
            case .requestReached:
                readerLog.notice("\(what, privacy: .public): load \(id, privacy: .public)'s document request reached the server \(ms, privacy: .public) ms after it was first seen (gatefold#94)")
                // UI tests: how long the page's requests waited, so a test whose every open was forced at the cover's
                // cap can say the runner was too slow to judge, with the waits (OpenLiftUITests).
                if marks, LaunchOptions.isUITest {
                    requestWaitsForTest.append(ms)
                    markForTest("reader.requestWaits", requestWaitsForTest.map(String.init).joined(separator: ","))
                }
            case .responseFinished:
                readerLog.notice("\(what, privacy: .public): load \(id, privacy: .public)'s document request was answered \(ms, privacy: .public) ms after it was first seen (gatefold#94)")
            case let .stoodStill(still, looks):
                let request = said(event.requested, "at the server", "not at the server")
                let answer = said(event.answered, "answered", "not answered")
                let serve = RequestServe.said(event.serve)
                readerLog.notice("\(what, privacy: .public): load \(id, privacy: .public) stood still \(still, privacy: .public) ms over \(looks, privacy: .public) looks, \(ms, privacy: .public) ms after it was first seen; its request \(request, privacy: .public), \(answer, privacy: .public); \(serve, privacy: .public) (gatefold#94)")
                guard LaunchOptions.isUITest, marks else { continue }
                func mark(_ known: Bool?) -> String { known.map { $0 ? "1" : "0" } ?? "?" }
                stillMarks.append("\(still):\(mark(event.requested)):\(mark(event.answered)):\(looks)")
                markForTest("reader.chapterLoadStills", stillMarks.joined(separator: ","))
            case let .ended(outcome):
                let how = switch outcome {
                case .loaded: "loaded"
                case .gone: "was taken down still loading"
                case .shown: "was shown where it stands"
                }
                readerLog.notice("\(what, privacy: .public): load \(id, privacy: .public), which stood still, \(how, privacy: .public) \(ms, privacy: .public) ms after it was first seen (gatefold#94)")
            }
        }
    }

    /// The book closed: a last look, and the loads still under way that stood still are told taken down.
    private func endLoadsWatch() {
        loadsDeadline?.cancel()
        loadsDeadline = nil
        webViewWatches = [:]
        foregroundObservers.forEach(NotificationCenter.default.removeObserver)
        foregroundObservers = []
        lookAtLoads()
        logLoads(chapterLoads.end(ms: ReaderModel.ms(since: loadsClock)))
        endStalledLoads()
    }

    // MARK: Loads that stand still after their answer (gatefold#858)

    /// Loads whose document request reached the server and that haven't loaded yet, and what is due for each
    /// (`StalledLoads`). A load that stands still `StalledLoads.replaceAfter` past its request at the server is replaced, once, by a fresh page for the same
    /// place (`replaceStalled`); one that, with its fresh page, stands still as long and a further
    /// `StalledLoads.messageAfter` has its page say it didn't load, in place of Readium's spinner with no end. Waited on by the load's own events (`spreadLoadChanged`), never by looking again.
    private var stalledLoads = StalledLoads<Int>()
    private var stalledWaits: [Int: Task<Void, Never>] = [:]
    /// Main's frames are followed (`HeldMain`) while any load is waited on: a wait counts only the time main answered.
    private var followingHolds = false
    /// The page's words that it didn't load and its Try again button, while a page in view says so, and whose load it is.
    private var loadMessage: UIView?
    private var loadMessageFor: Int?
    private var loadMessageCoverSaid: String?
    /// UI tests: when the load message came up under a turn still under way (`reader.loadMessageCovered`).
    private var loadMessageUnderTurnSince: ContinuousClock.Instant?
    /// UI tests: the turn under way has let go of its veil and pictured the page beneath (`turnPicturedBeneath`).
    private var turnBeneathPictured = false

    /// UI tests: the turn let go of its veil and pictured the page beneath. When the didn't-load message showed under
    /// it first, how long the old page was held over the message before the turn let go (`reader.loadMessagePictured`):
    /// what the app owns. The curl's finish after it is the animation's, logged beside it on landing. On verify run
    /// 46840788101 the turn hunted 40 looks for a usable picture and held the old page over the message 8.4 s.
    private func turnPicturedBeneath() {
        guard LaunchOptions.isUITest else { return }
        turnBeneathPictured = true
        guard let since = loadMessageUnderTurnSince else { return }
        let ms = ReaderModel.ms(since: since)
        frames.markFinish()
        markForTest("reader.loadMessagePictured", "\(ms)")
        readerLog.notice("UI test: the turn let go and pictured the didn't-load message \(ms, privacy: .public) ms after it showed")
    }
    /// Try again is loading the chapter in a new page.
    private var tryingAgain = false { didSet { slotMayBeFree() } }
    /// A chapter that never placed is being reloaded (`reloadNeverPlaced`): the standby slot is its jump's.
    private var neverPlacedReloading = false { didSet { slotMayBeFree() } }
    /// The load being replaced by a fresh page in the standby slot (`replaceStalled`), and that page's place.
    private var stallStandby: (id: Int, target: Locator)? { didSet { slotMayBeFree() } }
    /// The picture of the page laid over a fresh page's swap, until the new page has drawn.
    private var swapPicture: UIView?

    /// Told of each move of the page's spreads' loads (`untilSpreadInView`).
    private var spreadWaiters: [Int: @MainActor () -> Void] = [:]
    private var spreadWaitersMade = 0

    /// The page's spreads Readium has shown (`SpreadLoadEvent.shown`): each one's load and its own move to the place
    /// are done. Kept by spread, as a spread is shown once.
    private var shownSpreads: Set<Int> = []

    /// The spread in view: the one whose web view most of the page shows, or, before one shows, the first laid out
    /// (Readium lays out the spread it goes to before its neighbours).
    private var spreadInView: EPUBNavigatorViewController.SpreadLoad? {
        let loads = navigator.spreadLoads
        let first = loads.min { $0.id < $1.id }
        guard let view = navigator.viewIfLoaded, let web = Self.webViewOnScreen(in: view) else { return first }
        return loads.first { $0.webView === web } ?? first
    }

    /// Waits until `reached` holds for the spread in view, heard from its load's moves, at most `limit`; whether it did.
    /// True with no spread laid out, or once the reader has closed: there is nothing to wait for.
    private func untilSpreadInView(within limit: Duration,
                                   _ reached: @escaping @MainActor (EPUBNavigatorViewController.SpreadLoad) -> Bool) async -> Bool {
        let holds: @MainActor () -> Bool = { [weak self] in
            guard let self, !self.closed, let load = self.spreadInView else { return true }
            return reached(load)
        }
        guard !holds() else { return true }
        let once = AnswerOnce<Bool>()
        spreadWaitersMade += 1
        let id = spreadWaitersMade
        spreadWaiters[id] = { if holds() { once.resume(true) } }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: limit)
            once.resume(false)
        }
        let done = await withCheckedContinuation { once.wait($0) } ?? false
        timer.cancel()
        spreadWaiters[id] = nil
        return done
    }

    func untilSpreadShown(within limit: Duration) async -> Bool {
        await untilSpreadInView(within: limit) { [weak self] in self?.shownSpreads.contains($0.id) ?? true }
    }

    /// A spread's load moved on (Readium's `spreadLoadChanged`). Only the page in front's loads are waited on.
    private func spreadLoadMoved(_ load: EPUBNavigatorViewController.SpreadLoad, _ event: EPUBNavigatorViewController.SpreadLoadEvent,
                                 in page: EPUBNavigatorViewController) {
        guard page === navigator, !closed else { return }
        lookSoon()
        signMayChange()
        let ms = ReaderModel.ms(since: loadsClock)
        noteShownWait(load, event, ms: ms)
        noteKeptChapterForTest(load, event)
        noteChapterLaunch(load, event)
        switch event {
        case .shown: shownSpreads.insert(load.id)
        case .began, .cleared, .terminated: shownSpreads.remove(load.id)
        default: break
        }
        spreadWaiters.values.forEach { $0() }
        switch event {
        case .began, .shown, .spinnerStopped: break
        // WebKit ended the page's web content process: it answers nothing more, so it is built again at once.
        // Readium doesn't load it again too (`reloadsSpreadsOnProcessEnd`, off for the page in front): it loads once. Always,
        // whatever the missed replies' allowance (`silentRebuilds`): the end is a fact, not a timeout.
        case .terminated: if let place = hisPlace() { rebuildPage(.processEnded, at: place) }
        // The wait begins once the request is at the server: one the server never answers stands still too (run
        // 46790996619). An answer to a request already waited on keeps that wait.
        case .requested:
            guard !load.isLoaded, let wait = stalledLoads.reached(load.id, ms: ms) else { return }
            waitOnStalled(load.id, for: wait)
        case .answered:
            guard !load.isLoaded, let wait = stalledLoads.answered(load.id, ms: ms) else { return }
            waitOnStalled(load.id, for: wait)
        case .loaded: endStalled(load.id, .loaded, ms: ms)
        case .failed: endStalled(load.id, .failed, ms: ms)
        case .cleared: endStalled(load.id, .gone, ms: ms)
        }
    }

    /// A page load's wait from its start until it was shown, counted by whether it was its web view's first document
    /// (`ShownWaits`): a turn's crossing into the next chapter loads in the web view handed on from the spread before.
    private func noteShownWait(_ load: EPUBNavigatorViewController.SpreadLoad, _ event: EPUBNavigatorViewController.SpreadLoadEvent,
                               ms: Int) {
        let id = load.id
        switch event {
        // Its web view's documents as it begins, as `ChapterLoads` judges a first one.
        case .began:
            let list = load.webView.backForwardList
            shownWaits.began(id, kind: list.currentItem == nil && list.backList.isEmpty ? .first : .later, ms: ms)
        case .shown:
            if let batch = shownWaits.shown(id, ms: ms) { GatefoldTelemetry.shared.capture(batch, sent: .batch) }
        case .cleared, .failed, .terminated: shownWaits.ended(id)
        case .requested, .answered, .loaded, .spinnerStopped: break
        }
    }

    private func waitOnStalled(_ id: Int, for wait: Duration) {
        stalledWaits[id]?.cancel()
        stalledWaits[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.stalledWaits[id] = nil
            self.stalledWaitRanOut(id)
            self.followHoldsWhileWaiting()
        }
        followHoldsWhileWaiting()
    }

    private func followHoldsWhileWaiting() {
        guard followingHolds == stalledWaits.isEmpty else { return }
        followingHolds.toggle()
        if followingHolds { HeldMain.shared.follow() } else { HeldMain.shared.unfollow() }
    }

    /// A wait on load `id` ran out with no event to end it: its load stands still.
    private func stalledWaitRanOut(_ id: Int) {
        guard !closed else { return }
        let ms = ReaderModel.ms(since: loadsClock)
        guard let load = navigator.spreadLoads.first(where: { $0.id == id }) else { return endStalled(id, .gone, ms: ms) }
        guard !load.isLoaded else { return endStalled(id, .loaded, ms: ms) }
        // Off the foreground its load is throttled, not stalled: it is waited on again.
        if loadsPaused { return waitOnStalled(id, for: StalledLoads<Int>.replaceAfter) }
        guard let due = stalledLoads.due(id, ms: ms, heldMs: { HeldMain.shared.heldMs(fromMs: $0, toMs: $1, also: $2, nowMs: ms) }) else { return }
        let inView = navigator.viewIfLoaded.flatMap { Self.webViewOnScreen(in: $0) } === load.webView
        // UI tests (`-GatefoldLoseKeptChapterLoad`): the kept chapter that lost its load stands still beside the page
        // unreplaced, so the test's jump lands in it as a jump made within `replaceAfter` of its loss would.
        if LaunchOptions.isUITest, LaunchOptions.loseKeptChapterLoad, !inView {
            readerLog.notice("UI test: load \(id, privacy: .public) stands still beside the page, left for the jump to land in")
            return
        }
        switch due.step {
        case .wait:
            readerLog.notice("chapter load: load \(id, privacy: .public)'s wait had the main thread held more than \(StalledLoads<Int>.heldMs, privacy: .public) ms; it waits again, since only time main answered counts (gatefold#858)")
            if let next = due.next { waitOnStalled(id, for: next) }
        case .replace:
            replaceStalled(load, inView: inView)
            if let next = due.next { waitOnStalled(id, for: next) }
        case .message:
            dropStallStandby(for: id)
            let wait = StalledLoads<Int>.replaceAfter + StalledLoads<Int>.messageAfter
            readerLog.notice("chapter load: load \(id, privacy: .public) and its fresh page stood still \(wait.components.seconds, privacy: .public) s\(inView ? ", in view" : ", beside the page", privacy: .public); its page says it didn't load (gatefold#858)")
            markForTest("reader.stalledLoad", "replaced 1, still \(wait.components.seconds) s")
            showLoadMessageIfDue()
        }
    }

    /// Load `id` ended at `ms`: its wait ends, and one being replaced says how it ended. Ended any way but by its fresh
    /// page, that page is dropped.
    private func endStalled(_ id: Int, _ end: StalledLoads<Int>.End, ms: Int) {
        stalledWaits.removeValue(forKey: id)?.cancel()
        followHoldsWhileWaiting()
        if end != .replaced { dropStallStandby(for: id) }
        guard let report = stalledLoads.ended(id, end, ms: ms) else { return }
        logStalled(report)
        if loadMessageFor == id { hideLoadMessage() }
    }

    private func logStalled(_ report: StalledLoads<Int>.Report) {
        let id = report.id
        let message = report.messageShown ? ", after its page said it didn't load" : ""
        let after = report.msAfterReplacement ?? 0
        switch report.end {
        case .loaded:
            readerLog.notice("chapter load: load \(id, privacy: .public) loaded by itself \(after, privacy: .public) ms after its fresh page began; the fresh page was dropped\(message, privacy: .public) (gatefold#858)")
            markForTest("reader.stalledLoad", "replaced 1, its own loaded \(after) ms after")
        case .replaced:
            readerLog.notice("chapter load: load \(id, privacy: .public)'s fresh page was swapped in, loaded \(after, privacy: .public) ms after it began\(message, privacy: .public) (gatefold#858, #880)")
            arrival.standbyLoaded(ms: after)
            markForTest("reader.stalledLoad", "replaced 1, loaded \(after) ms after")
        case .failed:
            readerLog.notice("chapter load: load \(id, privacy: .public), being replaced, failed\(message, privacy: .public) (gatefold#858)")
            markForTest("reader.stalledLoad", "replaced 1, failed")
        case .gone:
            readerLog.notice("chapter load: load \(id, privacy: .public), being replaced, was taken down still loading\(message, privacy: .public) (gatefold#858)")
            markForTest("reader.stalledLoad", "replaced 1, gone")
        }
    }

    /// Load `id` stood still `StalledLoads.replaceAfter` past its answer: a fresh page for the same place is loaded in the
    /// standby slot, in new web views and so a new page process, and swapped in once it has loaded, if load `id` still
    /// hasn't. Not loaded again in its own web view: WebKit never started a reload issued before the first load's
    /// navigation committed, and the web view went on loading for good (gatefold#880). It takes the slot from a
    /// prefetch (the Cloud place's page), never from a jump's reload or Try again, and a newer jump of his drops it. The
    /// swap shows the same place, behind a picture of the page until the new page has drawn.
    private func replaceStalled(_ load: EPUBNavigatorViewController.SpreadLoad, inView: Bool) {
        let id = load.id
        let committed = load.committed.map { $0 ? "its navigation committed" : "its navigation not committed" } ?? "no navigation of its own"
        let file = load.webView.url?.lastPathComponent
        readerLog.notice("chapter load: load \(id, privacy: .public) stood still \(StalledLoads<Int>.replaceAfter.components.seconds, privacy: .public) s after its document request reached the server\(inView ? ", in view" : ", beside the page", privacy: .public), \(committed, privacy: .public); a fresh page for the place loads behind it (gatefold#858, #880)")
        markForTest("reader.stalledLoad", "replaced 1, waiting")
        // A jump's reload, a chapter that never placed being reloaded, or Try again holds the slot: each is that
        // chapter's recovery already.
        guard !reloadJumping, !neverPlacedReloading, !tryingAgain else {
            readerLog.notice("chapter load: load \(id, privacy: .public)'s fresh page waits: the standby slot is a jump's or Try again's")
            return
        }
        // A jump's chapter whose web view finished loading but never placed its page (its spread's load messages lost)
        // is its placement watch's: `NeverPlaced` judges it within seconds, reloads it at his anchor and, failing that,
        // shows it there by the last resort, never the message.
        if placementWatching, !load.webView.isLoading {
            stalledJumpOwnersForTest.append("watch")
            readerLog.notice("chapter load: load \(id, privacy: .public)'s fresh page waits: its web view loaded, so the jump's placement watch has it")
            return
        }
        // A jump on its way, its placement watch still waiting for it to place, its chapter's web view still loading:
        // the watch has no verdict on a page still loading under its spinner for 60 s, so the page said it didn't load
        // at 13 s (main's iPad, run 46805826419, a Catch up jump answered and never committed). The fresh page is the
        // jump's reload instead, one owner: at his anchor, not the chapter's start, its resends its own (`jumpStarts`),
        // and once swapped in watched to its place as a jump's reload is (`jumpByReload`).
        let jump = newestJump
        let jumpTarget = placementWatching ? watchedTarget : nil, jumpReloads = placementReloads
        var jumpGeneration: Int?
        if let jumpTarget {
            stalledJumpOwnersForTest.append("jump")
            placementWatch?.cancel()
            placementWatch = nil
            placementGeneration += 1
            jumpGeneration = placementGeneration
            reloadJumping = true
            readerLog.notice("chapter load: load \(id, privacy: .public) is the jump's to \(Self.fileName(jumpTarget.href.string), privacy: .public), on its way; its fresh page is the jump's reload, at his anchor")
        }
        if inView, arrival.isWatching || arrival.awaitsMove {
            arrivalRecovering()
            arrival.recovered(.loadStandby)
        }
        let watched = navigator
        // Still his: the same jump (resent, it is a new value), or with none on its way, no newer jump.
        let stillHis = { [weak self] () -> Bool in
            guard let self else { return false }
            return jumpTarget.map { Self.sameJump(self.newestJump, $0) } ?? (self.newestJump == jump)
        }
        /// The jump's fresh page ended unswapped (its chapter loaded first, or the page couldn't be made or was
        /// dropped): the jump goes back to a placement watch on the page in front, as it was, unless a newer jump or a
        /// move took over, which has its own.
        func jumpEnded() {
            guard let jumpTarget, let jumpGeneration, placementGeneration == jumpGeneration else { return }
            guard stillHis() else {
                reloadJumping = false
                placementWatching = false
                return
            }
            watchPlacement(toward: jumpTarget, reloads: jumpReloads)
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            // His place: the jump's, or the page in view's, or for a page in view not yet placed, its chapter's start.
            var target = jumpTarget ?? self.navigator.currentLocation
            if jumpTarget == nil, inView, let file, target.map({ Self.fileName($0.href.string) != file }) ?? true,
               let link = self.publication.readingOrder.first(where: { Self.fileName($0.href) == file }) {
                nonisolated(unsafe) let publication = self.publication
                target = await publication.locate(link)
            }
            let wanted = { [weak self] in
                guard let self else { return false }
                // A turn into the chapter waits on its spinner under the curl (`renderedSnapshot`): the swap lands it, as a
                // jump's reload lands under its veil.
                return !self.closed && self.navigator === watched && stillHis()
                    && self.stallStandby?.id == id && !(watched.spreadLoads.first { $0.id == id }?.isLoaded ?? true)
            }
            guard let target, !self.closed, self.navigator === watched, stillHis(),
                  !(watched.spreadLoads.first { $0.id == id }?.isLoaded ?? true) else {
                readerLog.notice("chapter load: load \(id, privacy: .public)'s fresh page wasn't made: it loaded, or he moved on, first")
                jumpEnded()
                return
            }
            self.prepareStandby(at: target)
            guard self.standby?.locator == target else {
                readerLog.notice("chapter load: load \(id, privacy: .public)'s fresh page couldn't be made")
                jumpEnded()
                return
            }
            self.stallStandby = (id, target)
            // The longest the message can wait on the fresh page moving on (`StalledLoads.freshPageMoved`); the message,
            // due sooner unless it moves on, drops it first.
            let limit = StalledLoads<Int>.freshPageLimit
            // Ended as replaced before the swap: the swap takes the old page's loads down with it (`unwire`).
            let promotion = await self.promote(for: target, within: limit, stillWanted: wanted, beforeSwap: { [weak self] in
                guard let self else { return }
                self.stallStandby = nil
                self.endStalled(id, .replaced, ms: ReaderModel.ms(since: self.loadsClock))
                self.pictureOverPage()
            })
            guard promotion == .swapped else {
                if self.stallStandby?.id == id {
                    self.stallStandby = nil
                    readerLog.notice("chapter load: load \(id, privacy: .public)'s fresh page was dropped unswapped (\(String(describing: promotion), privacy: .public))")
                }
                jumpEnded()
                return
            }
            self.liftPictureOverPage()
            if let jumpGeneration, self.placementGeneration == jumpGeneration {
                self.watchPlacement(toward: target, reloads: false)
            }
        }
    }

    /// The steps the fresh page replacing a stalled load has taken, from its loads as just looked at: its document
    /// request at the server, its answer, its commit. Each, the first time, may move the didn't-load message later
    /// (`StalledLoads.freshPageMoved`): main run 47094027092's page said it didn't load 1.6 s after its fresh page's
    /// document was answered, 11.2 s late (gatefold#94). Looked at only when the page behind moves (its load events and
    /// its web view's), never on a timer.
    private func freshPageSteps(of page: EPUBNavigatorViewController) {
        guard let stall = stallStandby, standby?.navigator === page, standby?.locator == stall.target else { return }
        let ms = ReaderModel.ms(since: loadsClock)
        for spread in page.spreadLoads where !spread.isLoaded {
            let steps: [(StalledLoads<Int>.FreshStep, Bool?)] = [(.requested, spread.requestReached),
                                                                 (.answered, spread.responseFinished),
                                                                 (.committed, spread.committed)]
            for (step, taken) in steps where taken == true {
                guard let wait = stalledLoads.freshPageMoved(stall.id, step, ms: ms) else { continue }
                readerLog.notice("chapter load: load \(stall.id, privacy: .public)'s fresh page (load \(spread.id, privacy: .public)) \(String(describing: step), privacy: .public), still moving on; its page says it didn't load only if it stands still \(wait.components.seconds, privacy: .public) s from here (gatefold#858, #94)")
                waitOnStalled(stall.id, for: wait)
            }
        }
    }

    /// Drops load `id`'s fresh page, if the standby slot still holds it.
    private func dropStallStandby(for id: Int) {
        guard let stall = stallStandby, stall.id == id else { return }
        stallStandby = nil
        if standby?.locator == stall.target { dropStandby() }
    }

    /// A picture of the page in front, laid over it for a swap, so the swap shows him no change until the new page has
    /// drawn (`liftPictureOverPage`).
    private func pictureOverPage() {
        swapPicture?.removeFromSuperview()
        guard let page = navigator.viewIfLoaded, page.window != nil,
              let picture = page.snapshotView(afterScreenUpdates: false) else { return }
        picture.frame = page.frame
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        picture.accessibilityElementsHidden = true
        picture.isUserInteractionEnabled = false
        view.insertSubview(picture, aboveSubview: page)
        swapPicture = picture
    }

    /// Lifts the swap's picture once the new page has had a frame to draw, fading it over 0.2 s.
    private func liftPictureOverPage() {
        guard let picture = swapPicture else { return }
        swapPicture = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            UIView.animate(withDuration: 0.2, animations: { picture.alpha = 0 }, completion: { _ in picture.removeFromSuperview() })
        }
    }

    /// The page in front's loads are all gone (it was swapped out, or the book closed): nothing is waited on.
    private func endStalledLoads() {
        stalledWaits.values.forEach { $0.cancel() }
        stalledWaits = [:]
        followHoldsWhileWaiting()
        stallStandby = nil
        stalledLoads.end().forEach(logStalled)
        hideLoadMessage()
    }

    /// The page in view says it didn't load while its load's reload stood still past both waits, in place of Readium's
    /// spinner: a turn waiting on that spinner then lands. Any other page has no message. Its Try again loads the
    /// chapter afresh in a new page (`tryAgain`).
    private func showLoadMessageIfDue() {
        let web = navigator.viewIfLoaded.flatMap { Self.webViewOnScreen(in: $0) }
        guard !tryingAgain, let web,
              let due = navigator.spreadLoads.first(where: { $0.webView === web && !$0.isLoaded && stalledLoads.saysItDidntLoad($0.id) }) else {
            hideLoadMessage()
            return
        }
        if let spread = web.superview { Self.stopSpinners(in: spread) }
        signMayChange()
        let message = loadMessage ?? makeLoadMessage()
        loadMessage = message
        let ink = weakModel.map { UIColor($0.theme.text) } ?? .label
        for case let label as UILabel in message.subviews { label.textColor = ink }
        let frame = navigator.view.frame
        let width = min(frame.width - 64, 420)
        let size = message.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                                   withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        message.frame = CGRect(x: frame.midX - width / 2, y: frame.midY - size.height / 2, width: width, height: size.height)
        if message.superview == nil {
            view.insertSubview(message, belowSubview: curlHost.view)
            if LaunchOptions.isUITest {
                // A turn to this page holds the old page over the message until it lands: how long, for the tests.
                if isTurning {
                    loadMessageUnderTurnSince = .now
                    // The turn had already let go and pictured the page beneath: the message was never held under it.
                    if turnBeneathPictured {
                        frames.markFinish()
                        markForTest("reader.loadMessagePictured", "0")
                    }
                } else {
                    markForTest("reader.loadMessagePictured", "0")
                    markForTest("reader.loadMessageCovered", "0")
                }
            }
            UIAccessibility.post(notification: .layoutChanged, argument: message.subviews.first)
            readerLog.notice("chapter load: the page in view says it didn't load (load \(due.id, privacy: .public), gatefold#858)")
            // Its own Try again takes over from a jump that gave up waiting for this page to settle.
            endSettleWaits(.pageSaysItDidntLoad)
        }
        loadMessageFor = due.id
        if LaunchOptions.isUITest { logWhatCoversLoadMessage(message) }
    }

    /// UI tests: what sits over the load message, each time that changes, so a test that finds Try again can't be
    /// tapped says what hid it (the never-answered test's verify pictured the cover there).
    private func logWhatCoversLoadMessage(_ message: UIView) {
        guard let at = view.subviews.firstIndex(of: message) else { return }
        let over = view.subviews[(at + 1)...].filter {
            !$0.isHidden && $0.alpha > 0.01 && $0.frame.intersects(message.frame)
        }.map { v in "\(type(of: v))\(v.accessibilityIdentifier.map { "#\($0)" } ?? "")\(v === curlHost.view ? "(curl, \(v.subviews.count) in)" : "")" }
        let point = message.convert(CGPoint(x: message.bounds.midX, y: message.bounds.maxY - 8), to: view)
        let hit = view.hitTest(point, with: nil).map { "\(type(of: $0))" } ?? "nothing"
        let said = "over: \(over.isEmpty ? "nothing" : over.joined(separator: ", ")); a touch on Try again reaches \(hit)"
        guard said != loadMessageCoverSaid else { return }
        loadMessageCoverSaid = said
        readerLog.notice("chapter load: the didn't-load message, \(said, privacy: .public)")
    }

    private func makeLoadMessage() -> UIView {
        let label = UILabel()
        label.text = String(localized: "This page didn't load.")
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityIdentifier = "reader.loadMessage"
        var config = UIButton.Configuration.bordered()
        config.title = String(localized: "Try again")
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.tryAgain() })
        button.accessibilityIdentifier = "reader.loadTryAgain"
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        return stack
    }

    private func hideLoadMessage() {
        loadMessage?.removeFromSuperview()
        loadMessageFor = nil
    }

    /// He tapped Try again on a page that didn't load: its chapter is loaded afresh in a new navigator, with new web
    /// views and so a new page process, should the old one be what stands still, and swapped in once it has loaded
    /// (`prepareStandby`, `promoteStandby`). Never during a turn: the curl is left alone. One that doesn't load in 30 s
    /// leaves the page saying it didn't load, as before.
    private func tryAgain() {
        guard !tryingAgain, !isTurning, !closed, let id = loadMessageFor,
              let web = navigator.spreadLoads.first(where: { $0.id == id })?.webView,
              let file = web.url?.lastPathComponent else { return }
        tryingAgain = true
        hideLoadMessage()
        watchSign()
        markForTest("reader.stalledLoad", "trying again")
        readerLog.notice("chapter load: he tapped Try again on load \(id, privacy: .public); its chapter loads in a new page (gatefold#858)")
        let started = ContinuousClock.now
        let watched = navigator
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.tryingAgain = false }
            var target = self.navigator.currentLocation.flatMap { Self.fileName($0.href.string) == file ? $0 : nil }
            if target == nil, let link = self.publication.readingOrder.first(where: { Self.fileName($0.href) == file }) {
                nonisolated(unsafe) let publication = self.publication
                target = await publication.locate(link)
            }
            guard let target, self.navigator === watched, !self.closed else {
                readerLog.notice("chapter load: Try again found no place for \(file, privacy: .public); the page says it didn't load")
                self.showLoadMessageIfDue()
                return
            }
            self.prepareStandby(at: target)
            let still = { [weak self] in self.map { !$0.closed && $0.navigator === watched } ?? false }
            guard await self.promoteStandby(for: target, within: .seconds(30), stillWanted: still) else {
                readerLog.notice("chapter load: Try again's page didn't load in 30 s; the page says it didn't load (gatefold#858)")
                self.markForTest("reader.stalledLoad", "tried again, still")
                self.tryingAgain = false
                self.showLoadMessageIfDue()
                return
            }
            let ms = ReaderModel.ms(since: started)
            readerLog.notice("chapter load: Try again's page loaded \(ms, privacy: .public) ms after his tap (gatefold#858)")
            self.markForTest("reader.stalledLoad", "tried again, loaded \(ms) ms after")
        }
    }

    /// Stops every spinner in `view`.
    private static func stopSpinners(in view: UIView) {
        if let spinner = view as? UIActivityIndicatorView { spinner.stopAnimating(); return }
        view.subviews.forEach(stopSpinners)
    }

    /// Runs a jump with the old page left on screen, dimmed to 60 %, until the new page has painted;
    /// then the old page cross-fades away over 0.2 s (no blank page, no spinner). With `riffle`, a few
    /// leaves flick past first, unless the old page pictured bare: then none curl (gatefold#228).
    /// `recheck`, run once the page beneath is pictured and before the veil lifts, says whether it moved that page (a
    /// search's match that slipped off it is gone back to): if it did, the page is pictured again. A veil let go first
    /// leaves it to the model, which runs it once the page stands still.
    ///
    /// `unveiled`: a jump within the document on screen (`JumpLanding.veils`) runs with no veil and no pictures: the
    /// page is already laid out, so it only scrolls. Its match is looked for once it is back, as under a veil.
    func veiledJump(riffle: Bool, forward: Bool, jump: Int, from: ChapterArrival.From = .other,
                    recheck: (() async -> Bool)? = nil, unveiled: Bool = false, _ body: @escaping () async -> Void) async {
        let body = arrivalJump(from: from, body)
        if unveiled, veil == nil, !jumpStarting, !isTurning {
            let jumpTapped = ContinuousClock.now
            if LaunchOptions.isUITest { jumpVeiledProbe = "unveiled"; watchJumpScreen(jump: jump) }
            await body()
            markJumpBack(jump)
            let arrivedMs = ReaderModel.ms(since: jumpTapped)
            if LaunchOptions.isUITest { notePageWebView() }
            if let recheck { _ = await recheck() }
            readerLog.notice("veil: jump \(jump, privacy: .public) stays in its document: no veil; arrived \(arrivedMs, privacy: .public) ms after it began, done \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms")
            if LaunchOptions.isUITest {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: Self.jumpScreenTail)
                    self?.judgeJumpScreen(jump: jump)
                }
            }
            GatefoldTelemetry.shared.capture("gatefold_jump", properties: GatefoldTelemetry.jumpProperties(
                riffled: false, msToArrive: arrivedMs, msToLift: arrivedMs))
            return
        }
        guard veil == nil, !jumpStarting, !isTurning, view.window != nil else { return await body() }
        jumpStarting = true
        veilJump = jump
        if LaunchOptions.isUITest { jumpVeiledProbe = "veiled" }
        let jumpTapped = ContinuousClock.now
        // UI tests: the old page reads as still loading (spinner up, page bare) while it is pictured.
        let heldBefore = heldLoadLooks
        if LaunchOptions.isUITest, let looks = LaunchOptions.holdOldPageLoadLooks, looks > 0 {
            heldLoadLooks = max(heldLoadLooks, looks)
            if oldPageHeldMarker == nil {
                let marker = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
                marker.isAccessibilityElement = true
                marker.isUserInteractionEnabled = false
                marker.accessibilityIdentifier = "reader.oldPageHeld"
                view.addSubview(marker)
                oldPageHeldMarker = marker
            }
        }
        // The jump he chose starts now: the old page is pictured as it is, never waited on while it
        // loads (its spinner held the jump back up to 60 s, and the page never moved: gatefold#73).
        let old = await renderedSnapshot(afterChange: false, waitsForLoad: false)
        let oldLooks = lastSnapshotLooks
        if let late = LaunchOptions.slowOldPagePictureSeconds {
            try? await Task.sleep(for: .seconds(late))
            readerLog.notice("UI test: the old page pictured \(late, privacy: .public) s late (GatefoldSlowOldPagePicture)")
        }
        // A picture that came back bare or black (a page still loading, or a test's held load pictured
        // as one) is never held over the jump: the screen stays as it is beneath the veil instead.
        let paper = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        let heldBare = LaunchOptions.isUITest && LaunchOptions.holdOldPageLoadLooks != nil && heldLoadLooks > 0
        let oldSignature = heldBare ? nil : await PageSignature.of(old)
        let bare = heldBare || oldSignature.map { $0.isBlack(paper: paper) || $0.isBare(paper: paper) } ?? true
        let hold = OldPagePicture.hold(bare: bare)
        if LaunchOptions.isUITest, LaunchOptions.holdOldPageLoadLooks != nil { heldLoadLooks = heldBefore }
        jumpStarting = false
        readerLog.notice("veil: jump \(jump, privacy: .public) pictured the old page in \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms, \(self.lastSnapshotLooks, privacy: .public) looks\(hold == .onScreen ? "; bare, so the veil keeps the screen as it is" : "", privacy: .public)")
        // Let go of while its old page was being pictured (`abandonVeil`): no cover goes up.
        guard veilJump == jump else { return await body() }
        // The old page, opaque, with a wash of paper over it: it reads as dimmed to 60 %, and nothing
        // of the new page shows through until the cross-fade.
        let cover = UIView(frame: navigator.view.frame)
        cover.isUserInteractionEnabled = false
        let image: UIView
        if hold == .onScreen, let screen = navigator.view.snapshotView(afterScreenUpdates: false) {
            image = screen
        } else {
            image = UIImageView(image: old)
        }
        image.frame = cover.bounds
        image.backgroundColor = weakModel?.theme.uiBackground
        let wash = UIView(frame: cover.bounds)
        wash.backgroundColor = weakModel?.theme.uiBackground
        wash.alpha = 0
        cover.addSubview(image)
        cover.addSubview(wash)
        veilWash = wash
        view.insertSubview(cover, belowSubview: curlHost.view)
        veilTappedAt = jumpTapped
        veil = cover
        if LaunchOptions.isUITest {
            cover.isAccessibilityElement = true
            cover.accessibilityIdentifier = "reader.veil"
            // The looks this jump's old page took to picture before the jump began: what a page still
            // loading could hold it back by (gatefold#73). Kept after the veil lifts, so a test reads it
            // in looks, never seconds, however fast the jump.
            if veiledJumpLooksMarker == nil {
                let marker = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
                marker.isAccessibilityElement = true
                marker.isUserInteractionEnabled = false
                marker.accessibilityIdentifier = "reader.jumpStartLooks"
                view.addSubview(marker)
                veiledJumpLooksMarker = marker
            }
            veiledJumpLooksMarker?.accessibilityValue = "\(oldLooks)"
            holdChapterLoadForTest()
        }
        // The running head stays with the page on screen: it changes chapter as the new page is revealed.
        // Let go only while the cover is still this jump's: an abandoned one leaves a newer jump's head.
        weakModel?.heldRunningHead = .some(weakModel?.chapterTitle)
        // A bare picture curls no leaves (gatefold#228): the jump runs under the screen as it is instead.
        if riffle, !OldPagePicture.riffles(hold) {
            readerLog.notice("veil: jump \(jump, privacy: .public) riffles no leaves: its old page pictured bare")
        }
        if riffle, OldPagePicture.riffles(hold) {
            // The thumb starts riffling at once and keeps going while the far chapter loads, so the
            // wait is the riffle, never a dimmed page.
            var arrived = false
            var arrivedMs: Int?
            let travel = Task { @MainActor in
                await body()
                self.markJumpBack(jump)
                arrived = true
                arrivedMs = ReaderModel.ms(since: jumpTapped)
                readerLog.notice("veil: jump \(jump, privacy: .public) arrived \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms after it began (riffle)")
                if LaunchOptions.isUITest { self.notePageWebView() }
                await self.holdVeilAfterArrivalForTest()
            }
            await riffleLeaves(from: old, cover: cover, forward: forward, arrived: { arrived }) { [weak self] in
                await travel.value
                let page = await self?.renderedSnapshot(afterChange: true) ?? old
                readerLog.notice("veil: jump \(jump, privacy: .public) pictured its page \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms after it began, \(self?.lastSnapshotLooks ?? -1, privacy: .public) looks")
                return page
            }
            // Leaves stopped by a veil let go at its limit (his turns are his again) still return only once
            // the jump is back: the model's put-back and its words wait on the landing, not on the leaves.
            await travel.value
            readerLog.notice("veil: jump \(jump, privacy: .public) lifted \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms after it began")
            GatefoldTelemetry.shared.capture("gatefold_jump", properties: GatefoldTelemetry.jumpProperties(
                riffled: true, msToArrive: arrivedMs ?? ReaderModel.ms(since: jumpTapped), msToLift: ReaderModel.ms(since: jumpTapped)))
            cover.removeFromSuperview()
            if veil === cover { veil = nil; veilJump = nil }
            return
        }
        let dim = UIViewPropertyAnimator(duration: 0.15, curve: .easeOut) { wash.alpha = 0.4 }
        dim.startAnimation()
        await body()
        markJumpBack(jump)
        let arrivedMs = ReaderModel.ms(since: jumpTapped)
        readerLog.notice("veil: jump \(jump, privacy: .public) arrived \(arrivedMs, privacy: .public) ms after it began")
        if LaunchOptions.isUITest { notePageWebView() }
        await holdVeilAfterArrivalForTest()
        // Let go of on its way (his tap, or its limit: `abandonVeil`), it has no cover left to picture the page
        // for or fade. The jump is back, so the caller gets it now: picturing the page waited on a chapter still
        // loading, and the jump's way back waited with it (main run 46206398808: a tap let the veil go, the
        // jump landed, and Back wasn't up 10 s later). The chapter's load is still waited on, with its pages
        // shown as they are placed, without holding the jump. A search's look for its match is the model's then
        // (`ReaderModel.go(to:)`), once the page stands still: looked for here, at once, it raced the page slipping on
        // as the chapter finished its layout (#682's run 46214445306: three searches lost their match).
        func letGo(_ when: String) {
            readerLog.notice("veil: jump \(jump, privacy: .public) back past its let-go veil (\(when, privacy: .public)); nothing to picture")
            GatefoldTelemetry.shared.capture("gatefold_jump", properties: GatefoldTelemetry.jumpProperties(
                riffled: false, msToArrive: arrivedMs, msToLift: arrivedMs))
            Task { @MainActor [weak self] in await self?.waitWhileLoading() }
        }
        guard veil === cover else { return letGo("let go on its way") }
        // The picture waits on a chapter still loading; the veil can still let go meanwhile (his tap, or its limit:
        // the model's watch runs until the veil lifts). Once it has, the picture is for nothing, and the jump's
        // caller (its way back) would wait on it: it stops there (Back's trip held its pill on a let-go veil).
        let stillCovered = { [weak self] in self?.veil === cover }
        _ = await renderedSnapshot(afterChange: true, keeps: false, why: "covered", stillWanted: stillCovered)
        guard veil === cover else { return letGo("let go as its page was pictured") }
        readerLog.notice("veil: jump \(jump, privacy: .public) pictured its page \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms after it began, \(self.lastSnapshotLooks, privacy: .public) looks")
        if let recheck, await recheck() {
            _ = await renderedSnapshot(afterChange: true, keeps: false, why: "covered", stillWanted: stillCovered)
            guard veil === cover else { return letGo("let go as its page was pictured again") }
            readerLog.notice("veil: jump \(jump, privacy: .public) pictured its page again \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms after it began, \(self.lastSnapshotLooks, privacy: .public) looks")
        }
        // The head changes chapter with the page, cross-fading as the veil lifts.
        if veil === cover { withAnimation(.easeInOut(duration: 0.2)) { weakModel?.heldRunningHead = nil } }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                cover.alpha = 0
            } completion: { _ in done.resume() }
        }
        cover.removeFromSuperview()
        readerLog.notice("veil: jump \(jump, privacy: .public) lifted \(ReaderModel.ms(since: jumpTapped), privacy: .public) ms after it began")
        GatefoldTelemetry.shared.capture("gatefold_jump", properties: GatefoldTelemetry.jumpProperties(
            riffled: false, msToArrive: arrivedMs, msToLift: ReaderModel.ms(since: jumpTapped)))
        // Its own cover only: one abandoned meanwhile (`abandonVeil`) may have made way for a newer one.
        if veil === cover { veil = nil; veilJump = nil }
    }
    /// UI tests (`-GatefoldVeilHoldAfterArrival`): a jump that has arrived keeps its veil up this long more, so a test
    /// can act in the stretch between the arrival and the lift (gatefold#1159), and says it has arrived
    /// (`reader.veilArrived`).
    private func holdVeilAfterArrivalForTest() async {
        guard LaunchOptions.isUITest else { return }
        weakModel?.veilArrivedProbe = true
        guard let hold = LaunchOptions.veilHoldAfterArrival else { return }
        readerLog.notice("UI test: the veil stays up \(hold, privacy: .public) s after its jump arrived")
        try? await Task.sleep(for: .seconds(hold))
    }
    /// The jump whose veil is up, or whose old page is being pictured for one.
    private var veilJump: Int?
    /// A jump's veil is over the page: his taps don't reach it.
    var veilIsUp: Bool { veil != nil || jumpStarting }

    /// Lifts the veil of a jump that never came back (a Back freed by its count): the reader gets the
    /// page and his taps back, and the next jump puts up a veil of its own. The hung jump, if it ever
    /// returns, takes down only its own cover.
    /// Only `jump`'s own veil: a jump that ran unveiled under another's leaves that one alone.
    /// `after`: the seconds the veil was held, when it let go at its limit (`JumpLanding.VeilLimit`).
    /// `jumpBack`: it let go with its jump back, its page not yet pictured (the model's `watchVeil`).
    func abandonVeil(jump: Int, after held: String? = nil, jumpBack: Bool = false) {
        guard veilJump == jump else { return }
        veilJump = nil
        guard let cover = veil else {
            readerLog.notice("veil: a jump that never came back puts up no cover")
            if let held {
                markVeilLetGo("no cover after \(held) s", jumpBack: jumpBack)
                // UI tests: let go while its old page was still being pictured, the jump goes on with no cover, its
                // chapter still to load. A test's held load arms with the cover, so it arms here too: without it the
                // jump landed unheld, and the test had no let-go mid-load to judge (#747's App run 46447095565).
                if LaunchOptions.isUITest { holdChapterLoadForTest() }
            }
            return
        }
        readerLog.notice("veil: a jump that never came back lets go of the page")
        if let held { markVeilLetGo(held, jumpBack: jumpBack) }
        veil = nil
        withAnimation(.easeInOut(duration: 0.2)) { weakModel?.heldRunningHead = nil }
        UIView.animate(withDuration: 0.2, animations: { cover.alpha = 0 }, completion: { _ in cover.removeFromSuperview() })
    }

    /// UI tests: up once a veil has let go at its limit, kept after, its value the seconds it was held and
    /// the seconds at its look before (`JumpLanding.VeilLimit.letGo`, `reader.veilLetGo`). A test busy elsewhere while the veil was up (a starved runner's 60 s wait for
    /// the app to idle, main run 46165507672) still knows it went up and when it let go; the screen
    /// itself says what was left. Its label says which branch let it go: "its jump back" (its page not yet
    /// pictured) or "its jump on its way".
    private var veilLetGoMarker: UIView?
    private func markVeilLetGo(_ value: String, jumpBack: Bool) {
        guard LaunchOptions.isUITest else { return }
        if veilLetGoMarker == nil {
            let marker = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            marker.isAccessibilityElement = true
            marker.isUserInteractionEnabled = false
            marker.accessibilityIdentifier = "reader.veilLetGo"
            view.addSubview(marker)
            veilLetGoMarker = marker
        }
        veilLetGoMarker?.accessibilityValue = value
        veilLetGoMarker?.accessibilityLabel = jumpBack ? "its jump back" : "its jump on its way"
        markScreen()
    }

    /// UI tests: `reader.screen`, what the page shows at each read (`PageShows`), from a veil's let-go or a jump to
    /// another chapter on.
    private func markScreen() {
        guard LaunchOptions.isUITest, screenMarker == nil else { return }
        let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.isUserInteractionEnabled = false
        marker.accessibilityIdentifier = "reader.screen"
        marker.read = { [weak self] in self?.pageShowsNow.rawValue }
        view.addSubview(marker)
        screenMarker = marker
        let seen = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        seen.isAccessibilityElement = true
        seen.isUserInteractionEnabled = false
        seen.accessibilityIdentifier = "reader.seen"
        seen.read = { [weak self] in
            guard let self else { return nil }
            return LastResort.seen(sign: self.loadingSign.superview != nil, veil: self.veil != nil, page: self.pageShowsNow)
        }
        view.addSubview(seen)
        // What the veil shows under the loading sign: "words" while its old page reads through its wash, "paper" once
        // the wash covers it, "none" with no sign over a veil (gatefold#997).
        let under = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        under.isAccessibilityElement = true
        under.isUserInteractionEnabled = false
        under.accessibilityIdentifier = "reader.underTheSign"
        under.read = { [weak self] in
            guard let self, self.veil != nil, self.loadingSign.superview != nil else { return "none" }
            return (self.veilWash?.alpha ?? 0) >= 0.99 ? "paper" : "words"
        }
        view.addSubview(under)
    }

    /// UI tests: up with `reader.veilLetGo`, its value what the open book's page shows at the moment a test reads
    /// it (`PageShows`: "words", "spinner" or "bare"). Read off the screen at each look, it never lags the page
    /// the way the words probe does. Beside it `reader.seen`, what he sees in one look: the sign, a veil or the page
    /// (`LastResort.seen`).
    private var screenMarker: UIView?

    /// UI tests: `reader.pageLoading`, "1" while the page in view is still loading its chapter (`isLoadingChapter`),
    /// read fresh at each look. A test that finds the page ready and blank asks it before calling the page blank: on
    /// CI's starved iPad a chapter's page had no words for over 3 minutes after its turn landed (App run 46504895029,
    /// gatefold#94). Every look of a test reads it, so it also tells when a turn that landed on a loading chapter
    /// (`landedLoading`) has its chapter at last, and logs how long the test waited for it.
    private func addLoadingProbe() {
        let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.isUserInteractionEnabled = false
        marker.accessibilityIdentifier = "reader.pageLoading"
        marker.read = { [weak self] in
            guard let self else { return nil }
            let loading = self.isLoadingChapter
            if !loading, let landed = self.landedLoading {
                self.landedLoading = nil
                readerLog.notice("settle waited \(ReaderModel.ms(since: landed.at), privacy: .public) ms after turn \(landed.turn, privacy: .public) landed for its loading chapter (gatefold#94)")
            }
            return loading ? "1" : "0"
        }
        view.addSubview(marker)
    }

    /// UI tests: `reader.visiblePicture`, "1" while the ready page in view shows a drawn picture and no words, read at
    /// each look. A book's cover is a picture with no words: without this a test that found the page ready and
    /// wordless called a correct open blank (probe run 46609675351). The picture counts only on a page Readium shows
    /// (`PageShows.words`: a web view in view, unhidden and opaque), so one drawn in a hidden web view never does.
    /// The page's own answer (`ReaderJS.visiblePicture`) comes from a script, so a look gives the last answer and asks
    /// again; it is asked only of a ready page with no words, so a page of words runs no script for it.
    /// UI tests: `reader.askedAgain`, "asked after the lift" once a restore's cover has lifted on a page Readium named
    /// wrongly and the page was asked to report again (`askAgainIfReadiumNamesAnotherPage`), empty before; and
    /// `reader.namedAtLift`, the place Readium named as that first cover lifted.
    private func addAskedAgainProbe() {
        let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.isUserInteractionEnabled = false
        marker.accessibilityIdentifier = "reader.askedAgain"
        marker.read = { [weak self] in self?.askedAgainProbe ?? "" }
        view.addSubview(marker)
        let named = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        named.isAccessibilityElement = true
        named.isUserInteractionEnabled = false
        named.accessibilityIdentifier = "reader.namedAtLift"
        named.read = { [weak self] in self?.namedAtLiftProbe ?? "" }
        view.addSubview(named)
    }

    /// UI tests: the chapter a hold or a freeze stands still, how many of its loads have stood still so far
    /// (`BookOpener.stallForTest`) and the first Contents entry into it, as "N held of <href>; contents entry <id>",
    /// or nothing when no stall was asked for. A test taps that entry's row (`contents.entry.<id>`), so the rows
    /// themselves carry nothing VoiceOver would read.
    private func addStallProbe() {
        let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.isUserInteractionEnabled = false
        marker.accessibilityIdentifier = "reader.stall"
        marker.read = { [weak self] in
            let stall = BookOpener.stallForTest.withLock { $0 }
            guard let href = stall.href else { return "" }
            let entry = self?.weakModel?.toc.first { $0.link.url().removingFragment().normalized.string == href }
            return "\(stall.held) held of \(href); contents entry \(entry.map { String($0.id) } ?? "none")"
        }
        view.addSubview(marker)
    }
    /// UI tests: `reader.jumpVeiled`, whether the newest jump put up its veil ("veiled") or ran without one
    /// ("unveiled"), empty before the first.
    private func addJumpVeiledProbe() {
        let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.isUserInteractionEnabled = false
        marker.accessibilityIdentifier = "reader.jumpVeiled"
        marker.read = { [weak self] in self?.jumpVeiledProbe ?? "" }
        view.addSubview(marker)
    }
    /// UI tests: whether the newest jump put up its veil (`reader.jumpVeiled`).
    private var jumpVeiledProbe = ""

    /// UI tests: `reader.jumpScreen`, what the screen showed through the newest jump with no veil (`JumpScreen`): every
    /// frame from its start until `jumpScreenTail` after it is done, and pictures of the page taken one after another
    /// meanwhile. "watching" until then, empty before the first.
    private var jumpScreenProbe = ""
    private var jumpScreenFrames: [JumpScreen.Frame] = []
    private var jumpScreenBlank: [Bool] = []
    private var jumpScreenLink: CADisplayLink?
    private var jumpScreenWatching = false
    private var jumpScreenJump = 0
    /// How long after the jump is done the screen is still watched: a late move, a blank or a layout shows in it.
    private static let jumpScreenTail: Duration = .milliseconds(500)

    private func watchJumpScreen(jump: Int) {
        if jumpScreenProbe.isEmpty {
            let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            marker.isAccessibilityElement = true
            marker.isUserInteractionEnabled = false
            marker.accessibilityIdentifier = "reader.jumpScreen"
            marker.read = { [weak self] in self?.jumpScreenProbe ?? "" }
            view.addSubview(marker)
        }
        jumpScreenLink?.invalidate()
        jumpScreenProbe = "watching"
        jumpScreenFrames = [jumpScreenFrame()]
        jumpScreenBlank = []
        jumpScreenWatching = true
        jumpScreenJump = jump
        let link = CADisplayLink(target: self, selector: #selector(jumpScreenTick))
        link.add(to: .main, forMode: .common)
        jumpScreenLink = link
        Task { @MainActor [weak self] in
            while self?.jumpScreenWatching == true {
                guard let blank = await self?.jumpScreenPicture() else {
                    try? await Task.sleep(for: .milliseconds(16))
                    continue
                }
                if self?.jumpScreenWatching == true { self?.jumpScreenBlank.append(blank) }
            }
        }
    }

    @objc private func jumpScreenTick() { jumpScreenFrames.append(jumpScreenFrame()) }

    private func judgeJumpScreen(jump: Int) {
        guard jumpScreenWatching, jumpScreenJump == jump else { return }
        jumpScreenWatching = false
        jumpScreenLink?.invalidate()
        jumpScreenLink = nil
        jumpScreenFrames.append(jumpScreenFrame())
        let screen = JumpScreen.judge(jumpScreenFrames, blankShots: jumpScreenBlank)
        jumpScreenProbe = "jump \(jump): \(screen.summary)"
        readerLog.notice("veil: jump \(jump, privacy: .public) with no veil showed: \(screen.summary, privacy: .public)")
    }

    /// The first web view in view: the document the jump moves within.
    private func jumpScreenWeb() -> (web: WKWebView, index: Int, frame: CGRect)? {
        guard let host = navigator.viewIfLoaded else { return nil }
        var found: (WKWebView, Int, CGRect)?
        var index = 0
        func walk(_ v: UIView) {
            guard found == nil else { return }
            if let w = v as? WKWebView {
                let frame = w.convert(w.bounds, to: host)
                if frame.intersects(host.bounds), frame.width > 0 { found = (w, index, frame) }
                index += 1
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        return found
    }

    /// This frame of the page: what it shows, the page its document stands on (nil between two) and its laid-out width.
    private func jumpScreenFrame() -> JumpScreen.Frame {
        guard let (web, index, _) = jumpScreenWeb() else { return .init(shows: pageShowsNow, page: nil, width: 0) }
        let scroll = web.scrollView
        let at = scroll.contentOffset.x / max(1, scroll.bounds.width)
        let settled = abs(at - at.rounded()) < 0.02
        return .init(shows: pageShowsNow, page: settled ? "\(index):\(Int(at.rounded()))" : nil,
                     width: Int(scroll.contentSize.width.rounded()))
    }

    /// A picture of the page in view, as its web view draws it: whether it came back blank (bare paper or black).
    private func jumpScreenPicture() async -> Bool? {
        guard let web = jumpScreenWeb()?.web else { return nil }
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        guard let image = try? await web.takeSnapshot(configuration: config),
              let signature = await PageSignature.of(image) else { return nil }
        let paper = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        return signature.isBare(paper: paper) || signature.isBlack(paper: paper)
    }

    private func addPictureProbe() {
        let marker = LiveValueMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.isUserInteractionEnabled = false
        marker.accessibilityIdentifier = "reader.visiblePicture"
        marker.read = { [weak self] in
            guard let self, let model = self.weakModel, model.pageReady, model.visibleTextProbe.isEmpty else {
                self?.pictureDrawn = false
                return "0"
            }
            if !self.pictureAsking {
                self.pictureAsking = true
                Task { [weak self] in
                    guard let self else { return }
                    let drawn = await self.pictureMeasure() ?? false
                    self.pictureAsking = false
                    self.pictureDrawn = drawn
                }
            }
            return self.pictureDrawn && self.pageShows() == .words ? "1" : "0"
        }
        view.addSubview(marker)
    }

    /// UI tests: the page's last answer to `reader.visiblePicture`'s question, and whether one is on its way.
    private var pictureDrawn = false
    private var pictureAsking = false

    /// UI tests: a turn that landed while its chapter was still loading, its turn number and when (`reader.pageLoading`).
    private var landedLoading: (turn: Int, at: ContinuousClock.Instant)?

    /// What the open book's page shows now: its words once Readium has shown a web view in view, else its
    /// spinner if one turns, else nothing.
    /// What the open book's page shows now (`PageShows`).
    var pageShowsNow: PageShows { navigator.viewIfLoaded == nil ? .bare : pageShows() }

    private func pageShows() -> PageShows {
        let host = navigator.view!
        func shown(_ v: UIView) -> Bool {
            var at: UIView? = v
            while let x = at, x !== host {
                if x.isHidden || x.alpha < 0.01 { return false }
                at = x.superview
            }
            return at === host && !host.isHidden && host.alpha >= 0.01 && host.window != nil
        }
        var pages: [PageShows.WebPage] = []
        func walk(_ v: UIView) {
            if let w = v as? WKWebView {
                // Readium shows a spread by its web view's scroll view (`showSpread`).
                pages.append(.init(inView: w.convert(w.bounds, to: host).intersects(host.bounds), shown: shown(w.scrollView)))
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        return PageShows.judge(pages: pages, spinner: readiumSpinner != nil)
    }

    /// UI tests: up once a veiled jump is back (Readium has gone to its page), kept after, its value the jump.
    /// A test that must act between the jump's return and its page's picture waits on it.
    private var jumpBackMarker: UIView?
    private func markJumpBack(_ jump: Int) {
        guard LaunchOptions.isUITest else { return }
        if jumpBackMarker == nil {
            let marker = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            marker.isAccessibilityElement = true
            marker.isUserInteractionEnabled = false
            marker.accessibilityIdentifier = "reader.jumpBack"
            view.addSubview(marker)
            jumpBackMarker = marker
        }
        jumpBackMarker?.accessibilityValue = "\(jump)"
    }

    /// Fast leaves curl away, like a thumb riffling to a place: at least three, more while the far
    /// page is still on its way, and the last one uncovers it.
    private func riffleLeaves(from old: UIImage, cover: UIView, forward: Bool, arrived: @escaping () -> Bool, fresh: @escaping () async -> UIImage) async {
        guard let model = weakModel else { return }
        isTurning = true
        defer { isTurning = false }
        let size = navigator.view.bounds.size
        curl.size = size
        curl.style = .curl
        curl.isSpread = model.layout.posture == .spread
        curl.mirrored = !forward
        curl.paper = model.theme.background
        curl.ink = model.theme.text
        curl.isDark = model.theme.palette.isDark
        var i = 0
        // Leaves of the old page over itself until the new one is ready and pictured (a riffle through
        // pages in between); capped so a lost load still ends. The picture is taken while the leaves
        // keep turning, so the thumb never stops on the bare old page waiting for it: one sweep.
        let t0 = ContinuousClock.now
        var page: UIImage?
        var pictured = false
        let picturing = Task { @MainActor in page = await fresh(); pictured = true }
        // Stopped once the veil lets go (his tap, or its limit): the leaves never curl on over a page that is his again.
        while veil === cover, i < 3 || (page == nil && i < 40) {
            await leaf(top: old, beneath: old, index: i, size: size, forward: forward, duration: 0.12)
            i += 1
        }
        // A veil let go at its limit (`abandonVeil`) gives his turns back at once: the leaves stop
        // waiting on a jump that may never come back (gatefold#173).
        while !pictured, veil === cover { try? await Task.sleep(for: .milliseconds(100)) }
        guard veil === cover else { return }
        await picturing.value
        readerLog.notice("riffle: \(i, privacy: .public) leaves, new page pictured at \(ReaderModel.ms(since: t0), privacy: .public) ms")
        // The last leaf uncovers the new page, and its chapter comes up in the head as it does:
        // the head cross-fades while the leaf turns away, not after.
        let last = 0.28
        let head = Task { @MainActor in
            try? await Task.sleep(for: .seconds(last * 0.4))
            guard self.veil === cover else { return }
            withAnimation(.easeInOut(duration: last * 0.6)) { model.heldRunningHead = nil }
        }
        await leaf(top: old, beneath: page ?? old, index: i, size: size, forward: forward, duration: last)
        await head.value
        cover.alpha = 0
        curl.reset()
    }

    private func leaf(top: UIImage, beneath: UIImage, index: Int, size: CGSize, forward: Bool, duration: Double) async {
        curl.top = top
        curl.topFrame = nil
        curl.beneath = beneath
        curl.beneathFrame = nil
        let y = size.height * (0.92 - CGFloat(index % 5) * 0.06)
        let corner = CGPoint(x: forward ? size.width : 0, y: size.height)
        let leafWidth = curl.isSpread ? size.width / 2 : size.width
        // The leaf lifts from its corner on a diagonal, then turns. Starting with the finger straight
        // above the corner put the fold line flat across the page: a full-width grey band over a line.
        // The jump back to the corner is never animated (an interpolated jump drew that band too).
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            curl.corner = corner
            curl.finger = corner
            curl.isActive = true
        }
        await nextFrame()
        let lift = CGPoint(x: forward ? corner.x - leafWidth * 0.45 : corner.x + leafWidth * 0.45, y: y)
        withAnimation(.easeIn(duration: duration * 0.4)) { curl.finger = lift }
        try? await Task.sleep(for: .seconds(duration * 0.4))
        withAnimation(.linear(duration: duration * 0.6)) { curl.finger = turnedTarget() }
        try? await Task.sleep(for: .seconds(duration * 0.6 + 0.02))
        // Turned away: nothing drawn until the next leaf lifts, so no in-between frame shows a band.
        withTransaction(still) { curl.isActive = false }
    }

    private var underlineTask: Task<Void, Never>?

    /// Underlines the other device's words with the ribbon colour: drawn in over 0.6 s, held while the
    /// Back pill is up (8 s), then faded. A page turn takes it away sooner (`clearUnderline`). A search match
    /// (`fades: false`) stays until then, as Apple Books' does: on a timer, whether he saw it at all hung on how
    /// fast its jump landed (review panel 2026-11-22, ipad-light-13).
    func underline(_ locator: Locator, color: UInt32, fades: Bool = true) {
        guard let quote = locator.text.highlight, !quote.isEmpty else { return }
        // The mark ends where a word does, not where the quote's character count did.
        let edge = WordEdge.complete(highlight: quote, after: locator.text.after)
        let locator = locator.copy(text: { $0.highlight = edge.highlight; $0.after = edge.after })
        let decoration = Decoration(id: "sync", locator: locator, style: .init(id: fades ? .gatefoldSync : .gatefoldMatch,
                                                                                      config: ThemePalette.hexString(color)))
        navigator.apply(decorations: [decoration], in: "gatefold-sync")
        decorationsChanged()
        underlineTask?.cancel()
        underlineTask = nil
        guard fades else { return }
        underlineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(9))
            guard !Task.isCancelled else { return }
            self?.clearUnderline()
        }
    }

    func clearUnderline() {
        underlineTask?.cancel()
        underlineTask = nil
        navigator.apply(decorations: [], in: "gatefold-sync")
        decorationsChanged()
    }

    /// Where a search match's mark stands, in window points: the boxes of its words in view, as one rect. Nil until
    /// Readium has drawn the mark (it applies decorations on its own time), or when the match isn't on screen.
    func matchFrame() async -> CGRect? {
        guard let host = navigator.view else { return nil }
        let js = """
        (() => { const vw = window.innerWidth, vh = window.innerHeight;
          return JSON.stringify(Array.from(document.querySelectorAll('.gatefold-match')).map((e) => e.getBoundingClientRect())
            .filter((r) => r.width > 0 && r.right > 0 && r.left < vw && r.bottom > 0 && r.top < vh)
            .map((r) => [r.left, r.top, r.right, r.bottom])); })()
        """
        var frame: CGRect?
        for web in Self.webViewsOnScreen(in: host) {
            guard let window = web.window, let json = (try? await web.evaluateJavaScript(js)) as? String,
                  let rects = try? JSONDecoder().decode([[Double]].self, from: Data(json.utf8)) else { continue }
            for q in rects where q.count == 4 {
                let p0 = web.convert(CGPoint(x: q[0], y: q[1]), to: window)
                let p1 = web.convert(CGPoint(x: q[2], y: q[3]), to: window)
                let box = CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y)
                frame = frame.map { $0.union(box) } ?? box
            }
        }
        return frame
    }

    /// For UI tests: how many underline boxes are on screen and drawn (opaque).
    func underlineProbe() async -> Int {
        let js = """
        (() => { const vw = window.innerWidth, vh = window.innerHeight;
          return Array.from(document.querySelectorAll('.gatefold-sync')).filter((e) => {
            const r = e.getBoundingClientRect();
            return r.width > 0 && r.right > 0 && r.left < vw && r.bottom > 0 && r.top < vh && parseFloat(getComputedStyle(e).opacity) > 0.5;
          }).length; })()
        """
        var count = 0
        for web in Self.webViewsOnScreen(in: navigator.view) {
            if let n = (try? await web.evaluateJavaScript(js)) as? Int { count += n }
        }
        return count
    }

    /// The web views he can see under `host`. Not the chapter kept off screen beside the page (#1142): its new page
    /// process can still be launching or loading, and a script sent to it waits seconds for that.
    static func webViewsOnScreen(in host: UIView) -> [WKWebView] {
        func walk(_ v: UIView) -> [WKWebView] {
            if let w = v as? WKWebView {
                return !w.isHidden && w.alpha > 0.01 && w.convert(w.bounds, to: host).intersects(host.bounds) ? [w] : []
            }
            return v.subviews.flatMap(walk)
        }
        return walk(host)
    }

    // MARK: Helpers

    /// The page's typography as WebKit set it: its language (hyphenation needs one), whether it
    /// hyphenates, and about how many characters a line holds. Logged once per open, for evidence.
    func logTypography() async {
        let js = """
        (function(){var p=[].slice.call(document.querySelectorAll('p')).find(function(e){return (e.innerText||'').length>200});
        if(!p)return 'no paragraph';var cs=getComputedStyle(p);var c=document.createElement('canvas').getContext('2d');
        c.font=cs.fontStyle+' '+cs.fontWeight+' '+cs.fontSize+' '+cs.fontFamily;var t=p.innerText;var avg=c.measureText(t).width/t.length;
        var w=Math.min.apply(null,[].slice.call(p.getClientRects()).map(function(r){return r.width}));
        return 'lang='+(document.documentElement.getAttribute('lang')||document.documentElement.getAttribute('xml:lang')||'-')+
          ' hyphens='+(cs.webkitHyphens||cs.hyphens)+' align='+cs.textAlign+' width='+Math.round(w)+' charsPerLine='+Math.round(w/avg);})()
        """
        let line = (try? await navigator.evaluateJavaScript(js).get()) as? String ?? "nil"
        readerLog.notice("typography columns=\(self.columns) \(line, privacy: .public)")
    }

    /// Where paper laid over the page's foot may end (window points): in the gap above the highest line
    /// of text that reaches into `band`, below the last line kept whole, so its descenders are never cut.
    /// With `across`, only a line that reaches into that span of x (window points) counts as reaching the band.
    func lineTop(crossing band: ClosedRange<CGFloat>, across: ClosedRange<CGFloat>? = nil) async -> CGFloat? {
        let host = navigator.view!
        var best: CGFloat?
        for web in Self.webViewsOnScreen(in: host) {
            guard let window = web.window else { continue }
            // Through the web view's own conversion both ways: the page steps back (scaled 0.96) while
            // the controls are up, and a line's offset inside it shrinks with it.
            let y0 = web.convert(CGPoint(x: 0, y: band.lowerBound), from: window).y
            let y1 = web.convert(CGPoint(x: 0, y: band.upperBound), from: window).y
            let x0 = across.map { web.convert(CGPoint(x: $0.lowerBound, y: 0), from: window).x } ?? -1e9
            let x1 = across.map { web.convert(CGPoint(x: $0.upperBound, y: 0), from: window).x } ?? 1e9
            let js = """
            (function(y0,y1,x0,x1){var w=window.innerWidth,best=-1,n,r=document.createRange();
            var tw=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
            while((n=tw.nextNode())){if(!n.textContent.trim())continue;r.selectNodeContents(n);var rs=r.getClientRects();
            for(var i=0;i<rs.length;i++){var q=rs[i];if(q.width<1||q.right<=0||q.left>=w)continue;
            if(q.bottom>y0&&q.top<y1&&q.right>x0&&q.left<x1&&(best<0||q.top<best))best=q.top;}}
            if(best<0)return -1;var above=-1;tw=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
            while((n=tw.nextNode())){if(!n.textContent.trim())continue;r.selectNodeContents(n);var rs=r.getClientRects();
            for(var i=0;i<rs.length;i++){var q=rs[i];if(q.width<1||q.right<=0||q.left>=w)continue;
            if(q.top<best-1&&q.bottom>above)above=q.bottom;}}
            if(above<0)return best-3;var gap=best-above;return gap>=2?above+Math.min(1.5,gap/2):(above+best)/2;})(\(y0),\(y1),\(x0),\(x1))
            """
            guard let top = (try? await web.evaluateJavaScript(js)) as? Double, top >= 0 else { continue }
            let y = web.convert(CGPoint(x: 0, y: CGFloat(top)), to: window).y
            best = min(best ?? y, y)
        }
        return best
    }

    /// The lines of text shown on the page that reach into `rect` (window points), each in window points.
    /// Only for the UI tests' chrome-backing probe.
    func textLines(in rect: CGRect) async -> [CGRect] {
        let host = navigator.view!
        var lines: [CGRect] = []
        for web in Self.webViewsOnScreen(in: host) {
            guard let window = web.window else { continue }
            let a = web.convert(CGPoint(x: rect.minX, y: rect.minY), from: window)
            let b = web.convert(CGPoint(x: rect.maxX, y: rect.maxY), from: window)
            let js = """
            (function(x0,y0,x1,y1){var w=window.innerWidth,out=[],n,r=document.createRange();
            var tw=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
            while((n=tw.nextNode())){if(!n.textContent.trim())continue;r.selectNodeContents(n);var rs=r.getClientRects();
            for(var i=0;i<rs.length;i++){var q=rs[i];if(q.width<1||q.right<=0||q.left>=w)continue;
            if(q.right>x0&&q.left<x1&&q.bottom>y0&&q.top<y1)out.push([q.left,q.top,q.right,q.bottom]);}}
            return JSON.stringify(out);})(\(a.x),\(a.y),\(b.x),\(b.y))
            """
            guard let json = (try? await web.evaluateJavaScript(js)) as? String,
                  let rects = try? JSONDecoder().decode([[Double]].self, from: Data(json.utf8)) else { continue }
            for q in rects where q.count == 4 {
                let p0 = web.convert(CGPoint(x: q[0], y: q[1]), to: window)
                let p1 = web.convert(CGPoint(x: q[2], y: q[3]), to: window)
                lines.append(CGRect(x: p0.x, y: p0.y, width: p1.x - p0.x, height: p1.y - p0.y))
            }
        }
        return lines
    }

    /// A page that opens partway into its file is kept hidden by Readium, spinner up, for a fixed
    /// 0.3 s after it has scrolled there ("the rendering is sometimes very slow"), on top of 0.2 s
    /// before it scrolls. That 0.3 s was most of a warm book's open. Instead, each hidden page in view
    /// is shown as soon as it has scrolled to its place and painted a frame there.
    func unveilPlacedPages() async {
        guard let host = navigator.view else { return }
        var hidden: [WKWebView] = []
        func walk(_ v: UIView) {
            if let w = v as? WKWebView {
                if w.scrollView.alpha < 0.01, !w.isLoading, w.window != nil,
                   w.convert(w.bounds, to: host).intersects(host.bounds) { hidden.append(w) }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        for web in hidden {
            // A web view goes on to the next spread when its own is taken down (Readium loads that spread's chapter in
            // it): an answer about the spread it was in before never shows the one it is in now.
            let asked = web.superview
            // Scrolled off the file's first page: Readium has been to the place (before, the view
            // is still at its start). Then two frames, so the words at the place are painted.
            // A suspended page never answers (`PageCalls`): two frames or 80 ms, with a second to spare.
            let placed = await pageCalls.ask("placed page", web,
                """
                if (!(window.readium && window.readium.link) || window.scrollX === 0) { return 0; }
                await Promise.race([
                    new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))),
                    new Promise(r => setTimeout(r, 80))
                ]);
                return window.scrollX === 0 ? 0 : 1;
                """, within: .seconds(1)) { ($0 as? NSNumber)?.intValue }
            guard placed == 1, web.superview === asked, web.scrollView.alpha < 0.01 else { continue }
            web.scrollView.alpha = 1
            if let spread = web.superview { Self.stopSpinners(in: spread) }
            signMayChange()
            readerLog.notice("open: page shown once placed and painted, not after Readium's fixed wait")
        }
    }

    /// Which pages of a spread picture carry words: left of `spine` (a fraction of the width), and right.
    private static func paintedHalves(_ image: UIImage, spine: CGFloat, paper: UInt8) -> (left: Bool, right: Bool) {
        func painted(_ cg: CGImage?) -> Bool {
            guard let cg, let signature = PageSignature(UIImage(cgImage: cg)) else { return true }
            return !signature.isBare(paper: paper) && !signature.isBlack(paper: paper)
        }
        guard let cg = image.cgImage else { return (true, true) }
        let split = Int((CGFloat(cg.width) * spine).rounded())
        guard split > 8, split < cg.width - 8 else { let whole = painted(cg); return (whole, whole) }
        return (painted(cg.cropping(to: CGRect(x: 0, y: 0, width: split, height: cg.height))),
                painted(cg.cropping(to: CGRect(x: split, y: 0, width: cg.width - split, height: cg.height))))
    }

    /// Looks left in a load held open for a test (`-GatefoldHoldChapterLoad`), and its marker.
    private var heldLoadLooks = 0
    private var heldLoadMarker: UIView?
    /// Tests only (`-GatefoldHoldOpeningLoadUntilCatchUp`): the opening load is held until Catch up is taken.
    private var heldUntilCatchUp = false
    /// Tests only (`-GatefoldHoldOpeningLoad`): the opening hold's looks start once the page beneath has reported
    /// its words and the test has since read the screen `openingHoldReads` times (each read asks the held marker
    /// for its value). Counted from the open, a starved runner spent every look before the page beneath had any
    /// words, and the cover lifted with nothing under it to leak (gatefold#374's check, run 44170382162); counted
    /// from the words alone, a runner whose reads take seconds still read nothing in between.
    private var heldUntilWordsBeneath = false
    private var readsAtWords: Int?
    static let openingHoldReads = 10
    private var waitingForWordsBeneath: Bool {
        guard heldUntilWordsBeneath, let model = weakModel, !model.isClosed else { return false }
        if model.wordsBeneathProbe.isEmpty { return true }
        let reads = (heldLoadMarker as? ReadCountingMarker)?.reads ?? 0
        guard let at = readsAtWords else {
            readsAtWords = reads
            readerLog.notice("open: the page beneath has its words; the held load waits for \(Self.openingHoldReads, privacy: .public) reads of the screen")
            return true
        }
        if reads - at < Self.openingHoldReads { return true }
        heldUntilWordsBeneath = false
        readerLog.notice("open: the screen was read \(reads - at, privacy: .public) times over the words beneath; the held load's \(self.heldLoadLooks, privacy: .public) looks start")
        return false
    }

    /// Tests only: Catch up was taken, so the opening load held for it goes on.
    func releaseHoldForCatchUp() {
        guard heldUntilCatchUp else { return }
        heldUntilCatchUp = false
        readerLog.notice("open: the load held for Catch up goes on")
        if heldLoadLooks == 0, heldSends == 0 { heldLoadMarker?.removeFromSuperview(); heldLoadMarker = nil }
    }
    /// UI tests: up once a jump's old page has been held as loading, so a test knows the hold armed.
    private var oldPageHeldMarker: UIView?
    /// UI tests: the looks the newest veiled jump's old page took to picture (`reader.jumpStartLooks`).
    private var veiledJumpLooksMarker: UIView?

    private func holdChapterLoadForTest() {
        guard let looks = LaunchOptions.holdChapterLoadLooks, looks > 0 else { return }
        holdLoadForTest(looks: looks)
    }

    private func holdLoadForTest(looks: Int) {
        heldLoadMarker?.removeFromSuperview()
        heldLoadLooks = max(heldLoadLooks, looks)
        let marker = ReadCountingMarker(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        marker.isAccessibilityElement = true
        marker.accessibilityIdentifier = "reader.loadingHeld"
        view.addSubview(marker)
        heldLoadMarker = marker
    }

    /// Readium's own loading spinner is showing: the page in view hasn't loaded yet.
    var isLoadingPage: Bool {
        if heldSends > 0 || heldUntilCatchUp { return true }
        if heldLoadLooks > 0 {
            if waitingForWordsBeneath { return true }
            heldLoadLooks -= 1
            if heldLoadLooks == 0 { heldLoadMarker?.removeFromSuperview(); heldLoadMarker = nil }
            return true
        }
        return readiumSpinner != nil
    }

    /// A load under way, read without spending a held load's looks: a test's held load, Readium's spinner,
    /// or a web view in view still loading (its document can sit at about:blank for seconds, gatefold#94).
    var isLoadingChapter: Bool {
        if heldSends > 0 || heldLoadLooks > 0 || heldUntilCatchUp || readiumSpinner != nil { return true }
        let host = navigator.view!
        // Hidden ones count too: Readium hides a web view still loading by its scroll view's alpha
        // (`unveilPlacedPages`), so the one on its way is often the hidden one.
        func loading(_ v: UIView) -> Bool {
            if let w = v as? WKWebView { return w.isLoading && w.convert(w.bounds, to: host).intersects(host.bounds) }
            return v.subviews.contains(where: loading)
        }
        return loading(host)
    }

    /// Readium's spinner in view, if one is up, and where: the frame in the navigator's view.
    private var readiumSpinner: CGRect? {
        let host = navigator.view!
        func spinning(_ v: UIView) -> CGRect? {
            guard !v.isHidden, v.alpha > 0.01 else { return nil }
            if let a = v as? UIActivityIndicatorView {
                let frame = a.convert(a.bounds, to: host)
                return a.isAnimating && frame.intersects(host.bounds) ? frame : nil
            }
            for sub in v.subviews { if let f = spinning(sub) { return f } }
            return nil
        }
        return spinning(host)
    }

    /// Where Readium's spinner is and what the page is, for a log line: no words, only geometry and
    /// the chapter's file. Which web view it sits in (one per spread) says what is loading.
    private func spinnerReport() -> String {
        let host = navigator.view!
        let at = readiumSpinner.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "gone"
        var webs: [String] = []
        func walk(_ v: UIView) {
            if let w = v as? WKWebView {
                let f = w.convert(w.bounds, to: host)
                if f.intersects(host.bounds) { webs.append("\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) loading \(w.isLoading)") }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        let file = navigator.currentLocation?.href.string.split(separator: "/").last.map(String.init) ?? "none"
        return "spinner at \(at) of \(Int(host.bounds.width))x\(Int(host.bounds.height)); web views in view [\(webs.joined(separator: "; "))]; at \(file) @\(navigator.currentLocation?.locations.progression ?? -1)"
    }

    /// The page as the web views draw it. `drawHierarchy` misplaces a paginated web view's content
    /// (it drew the page shifted by about a column, with the next one peeking in, and a spread
    /// black), so each visible web view is asked for its own snapshot and laid out where it sits.
    func snapshot(tallied: Bool = true, fresh: Bool = false) async -> UIImage {
        await picture(tallied: tallied, wholeBecause: "a caller that wants the whole view", fresh: fresh).image
    }

    /// The page as `snapshot()` pictures it, and where the picture sits in the reader's view. With `wholeBecause` nil
    /// and one web view in view, the picture is that web view's own snapshot and `frame` where it sits (gatefold#991):
    /// the strips around it are the paper, which the curl draws under it. Otherwise it is drawn on the paper as the
    /// whole view, `frame` nil, and `wholeBecause` is logged as why.
    /// `fresh`: WebKit updates the page's rendering and paints it before the picture (`afterScreenUpdates`), for a
    /// picture off the turn's path that must show what has arrived since the last paint.
    func picture(tallied: Bool = true, wholeBecause: String?, fresh: Bool = false,
                 offMain: Bool = false) async -> (image: UIImage, frame: CGRect?) {
        let host = navigator.view!
        let bounds = host.bounds
        var webs: [(WKWebView, CGRect)] = []
        func walk(_ v: UIView) {
            if let w = v as? WKWebView {
                let frame = w.convert(w.bounds, to: host)
                if !w.isHidden, w.alpha > 0.01, frame.intersects(bounds) { webs.append((w, frame)) }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        lastSnapshotFrames = webs.map(\.1)
        var parts: [(UIImage, CGRect)] = []
        // Main's time in each snapshot call: WebKit holds main there while the render server draws (`PictureCost`).
        var serverMs: [Double] = []
        for (web, frame) in webs {
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = fresh
            let image: UIImage? = await withCheckedContinuation { done in
                let asked = CACurrentMediaTime()
                web.takeSnapshot(with: config) { image, _ in done.resume(returning: image) }
                serverMs.append((CACurrentMediaTime() - asked) * 1000)
            }
            if let image { parts.append((image, frame)) }
        }
        // One web view: its own snapshot is the picture, kept where it sits (gatefold#991). Drawing it again into a new
        // one on the paper held main 31 to 96 ms a turn on CI's Duo, waiting for the snapshot's surface and copying
        // every pixel (run 47294751155); kept as it came, the render server shows it and main copies nothing.
        let reason = wholeBecause ?? (LaunchOptions.redrawsPictures ? "the A/B's redrawn arm" : Self.redrawReason(parts, bounds: bounds))
        if reason == nil, let first = parts.first {
            let (part, frame) = first
            lastKeptPart = part
            guard tallied else { return (part, frame) }
            let mainMs = pictureCost.add(serverMs: serverMs, drawingMs: 0, redrawn: false)
            recentPictures.add(part, mainMs: mainMs)
            return (part, frame)
        }
        noteRedrawn(reason ?? "?", parts: parts, bounds: bounds)
        if offMain, !parts.isEmpty {
            // `offMain`: drawn on another thread; main waits on nothing of it.
            let paper = weakModel?.theme.uiBackground ?? .systemBackground
            let picture = await Task.detached(priority: .userInitiated) { Self.drawn(parts, bounds: bounds, paper: paper) }.value
            guard tallied else { return (picture, nil) }
            let mainMs = pictureCost.add(serverMs: serverMs, drawingMs: 0)
            recentPictures.add(picture, mainMs: mainMs)
            return (picture, nil)
        }
        let drawing = CACurrentMediaTime()
        let picture = drawnOnPaper(parts, bounds: bounds)
        guard tallied else { return (picture, nil) }
        let mainMs = pictureCost.add(serverMs: serverMs, drawingMs: (CACurrentMediaTime() - drawing) * 1000)
        recentPictures.add(picture, mainMs: mainMs)
        return (picture, nil)
    }

    /// The part of a picture of the whole reader's view at `frame`, to compare with a picture kept there; the whole
    /// picture when `frame` is nil. Cropping copies no pixels.
    static func cropped(_ image: UIImage, to frame: CGRect?) -> UIImage {
        guard let frame, let cg = image.cgImage else { return image }
        let s = image.scale
        let rect = CGRect(x: frame.minX * s, y: frame.minY * s, width: frame.width * s, height: frame.height * s).integral
        guard let part = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: part, scale: s, orientation: .up)
    }

    /// The parts drawn into one picture on the theme's paper, where they sit; with none, the reader's view as the screen
    /// last drew it.
    private func drawnOnPaper(_ parts: [(UIImage, CGRect)], bounds: CGRect) -> UIImage {
        let host = navigator.view!
        let paper = weakModel?.theme.uiBackground ?? .systemBackground
        guard parts.isEmpty else { return Self.drawn(parts, bounds: bounds, paper: paper) }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        // A book's page is sRGB text and pictures: 4 bytes a pixel. An extended-range screen's preferred format takes 8,
        // twice the memory a kept leaf holds and twice each upload of it, for nothing the page can show.
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { ctx in
            paper.setFill()
            ctx.fill(bounds)
            host.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
    }

    /// Web view snapshots drawn where they sit on the paper, on any thread.
    nonisolated static func drawn(_ parts: [(UIImage, CGRect)], bounds: CGRect, paper: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        // A book's page is sRGB text and pictures: 4 bytes a pixel. An extended-range screen's preferred format takes 8,
        // twice the memory a kept leaf holds and twice each upload of it, for nothing the page can show.
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { ctx in
            paper.setFill()
            ctx.fill(bounds)
            for (image, frame) in parts { image.draw(in: frame) }
        }
    }

    /// Why web view snapshots must be drawn into a new picture on the paper, or nil when the one web view's own picture
    /// can be kept where it sits: one web view within the reader's view, its picture the web view's size, upright, with a
    /// bitmap behind it. The web view is inset on both CI devices (iPad 0,157 900x1002 in 900x1364; Duo 0,44 466x543 in
    /// 466x631, run 47323838106), so a picture had to be kept at its frame, not only when it fills the view.
    static func redrawReason(_ parts: [(UIImage, CGRect)], bounds: CGRect) -> String? {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.5 }
        guard let first = parts.first else { return "no web view snapshot" }
        let (image, frame) = first
        if parts.count > 1 { return "\(parts.count) web views" }
        if !bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame) { return "a web view past the page" }
        if !(near(image.size.width, frame.width) && near(image.size.height, frame.height)) { return "a picture of another size" }
        if image.imageOrientation != .up { return "a picture turned" }
        if image.cgImage == nil { return "a picture with no bitmap" }
        return nil
    }

    /// The last picture kept as its web view gave it, so a turn knows whether its picture was one (`checkWholePage`).
    private weak var lastKeptPart: UIImage?
    /// Every picture drawn again since this reader opened, by why: logged with each turn's pictures. The first logs
    /// the parts' frames and sizes, so a device whose pictures always copy says why.
    private var redrawnBecause: [String: Int] = [:]
    private var redrawnLine: String {
        redrawnBecause.isEmpty ? "none" : redrawnBecause.sorted { $0.key < $1.key }.map { "\($0.value) for \($0.key)" }.joined(separator: ", ")
    }
    private func noteRedrawn(_ reason: String, parts: [(UIImage, CGRect)], bounds: CGRect) {
        redrawnBecause[reason, default: 0] += 1
        guard redrawnBecause.values.reduce(0, +) == 1 else { return }
        func rect(_ r: CGRect) -> String { "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))" }
        let described = parts.map { image, frame in
            "\(rect(frame)) picture \(Int(image.size.width))x\(Int(image.size.height)) orientation \(image.imageOrientation.rawValue) bitmap \(image.cgImage != nil)"
        }
        readerLog.notice("pictures: the first drawn again into one picture of \(rect(bounds), privacy: .public), for \(reason, privacy: .public) [\(described.joined(separator: "; "), privacy: .public)]")
    }

    /// `picture`, one of the last few `snapshot()` took, had its pixels kept: it counts as used, not only judging.
    private func pictureKept(_ picture: UIImage) {
        if let mainMs = recentPictures.take(picture) { pictureCost.markUsed(mainMs) }
    }
    /// The last pictures and their main time, for `pictureKept`: as many as a wait for a settled page may look.
    private var recentPictures = RecentPictures<UIImage>(limit: 64)

    /// Every picture of the page this reader has taken, and main's time in them (gatefold#850): a wait for a settled
    /// page logs what its pictures cost, and a landing what it cost since the last.
    private(set) var pictureCost = PictureCost()
    private var pictureCostAtLanding = PictureCost()

    /// A snapshot that shows the page: not black, not bare paper, and (after a change) the same
    /// twice running, so the layout has settled. Gives up after about 0.7 s with the best it has.
    /// Returns once the page on screen has painted and stopped changing.
    /// Nothing is drawn on main: with one web view its own snapshot is judged where it sits, and more are drawn
    /// together off main (`picture(offMain:)`). Drawn whole on main, each look waited there on WebKit's snapshot
    /// surfaces, and a reveal's fallback held main 505 to 2103 ms (probe run 47917929639).
    func waitForSettledPage(why: String) async {
        _ = await renderedPicture(afterChange: true, keeps: false, why: why, wholeBecause: nil)
    }

    /// Returns once every page in view says it is ready to be shown (`PageReady`, `ReaderJS.pageReady`): no pictures
    /// taken. All visible web views are asked at once, once none is loading and Readium shows them, and the wait is one. With no answer by
    /// `deadline` (counted once the loads have ended, `readyLoadLimit` at most, and Readium shows the pages,
    /// `readyShowLimit` at most), a page replaced
    /// while asked, or one still resizing, it falls back to `waitForSettledPage`, logged as `ready: fallback`. In UI
    /// tests only, a page said ready in front of him (not behind the shelf) is checked against the old wait
    /// (`checkReadyPage`).
    func waitForReadyPage(why: String, deadline: Duration = .seconds(2)) async {
        if await askPageReady(why: why, deadline: deadline) {
            readerLog.notice("pictures: a wait for a settled page (its picture not kept), \(why, privacy: .public) took no pictures in 0 looks")
            // Not behind the shelf: no one sees that page until a tap, and its two pictures held the shelf's frames.
            if LaunchOptions.isUITest, weakModel?.isWarming != true { await checkReadyPage(why: why) }
        } else {
            await waitForSettledPage(why: "\(why) (ready fallback)")
        }
    }

    /// Asks every page in view whether it is ready to be shown, as `waitForReadyPage` does, and logs the answer
    /// (`ready:`, or `ready: fallback (why)`); whether it was. Takes no pictures: a false answer leaves the caller to
    /// picture the page as it did before.
    func askPageReady(why: String, deadline: Duration = .seconds(2)) async -> Bool {
        let started = CACurrentMediaTime()
        let webs = visibleWebViews()
        // A spread whose own load has yet to commit is still loading (`waitForLoads`).
        let ask = await Self.askReadyOnceLoaded(webs, loadLimit: Self.readyLoadLimit, deadline: deadline) { [weak self] web in
            self?.navigator.spreadLoads.first { $0.webView === web }?.committed == false
        }
        let ms = Int(((CACurrentMediaTime() - started) * 1000).rounded())
        let load = "\(ask.loadMs) ms of it for the page's load\(ask.loaded ? "" : ", still loading when asked"), \(ask.hiddenMs) ms for Readium to show it\(ask.shown ? "" : ", still hidden at the deadline")"
        let judged: PageReady.Outcome = ask.shown ? PageReady.judge(asked: ask.asked, answers: ask.answers, timedOut: ask.timedOut)
            : .fallback("still hidden by Readium")
        switch judged {
        case .ready:
            let frames = ask.answers.compactMap { $0?.frames }.map(String.init).joined(separator: ", ")
            readerLog.notice("ready: \(why, privacy: .public) in \(ms, privacy: .public) ms, \(webs.count, privacy: .public) page\(webs.count == 1 ? "" : "s", privacy: .public) after frames [\(frames, privacy: .public)]; \(load, privacy: .public)")
            return true
        case .fallback(let reason):
            readerLog.notice("ready: fallback (\(reason, privacy: .public)), \(why, privacy: .public), after \(ms, privacy: .public) ms; \(load, privacy: .public)")
            return false
        }
    }

    /// How long a page's load may take before it is asked anyway (and, unanswered, falls back): past the 7 to 8 s CI's
    /// iPad took to answer an open's first chapter (verify run 47062793779), short of the open's forced reveal.
    static let readyLoadLimit: Duration = .seconds(10)

    /// How long, after its load, a page may stay hidden by Readium before the reveal falls back: past the longest show
    /// CI's iPad took, 1.6 s (verify run 47154069849, ipad-place-rest).
    static let readyShowLimit: Duration = .seconds(2)

    /// What asking the pages in view came to (`askReadyOnceLoaded`).
    struct ReadyAsk: Equatable {
        /// Each page's document as it was asked, once its load had ended.
        var asked: [String]
        var answers: [PageReady.Answer?]
        var timedOut: Bool
        /// Whether every page's load had ended before it was asked; false when `loadLimit` came first.
        var loaded: Bool
        var loadMs: Int
        /// Whether Readium showed every page before the deadline (`waitForShown`); false, none was asked.
        var shown: Bool = true
        /// How long, after the load, the pages stayed hidden by Readium before they were asked.
        var hiddenMs: Int = 0
    }

    /// Asks the pages in `webs` whether they are ready once none is loading: asked during a load, the call ran in the
    /// document being replaced and failed or never answered (8 of 14 reveals fell back on ipad-place-rest, verify run
    /// 47062793779, each asked 1 to 2 s before its chapter loaded). The load is heard from `isLoading`, at most
    /// `loadLimit`; then the pages have `deadline` to answer.
    /// A page is asked only once Readium shows it too (`waitForShown`): Readium keeps a spread's scroll view at alpha 0
    /// until its load is done and it has gone to its place (`EPUBSpreadView.showSpread`), and a page asked before then
    /// said it was ready over bare paper (7 of 30 reveals, verify run 47097864366). That wait has its own share,
    /// `showLimit`, and `deadline` starts once the pages are shown: shows of 1.4 and 1.6 s left the cover too little of
    /// a shared 2 s to answer (verify run 47154069849). A page still hidden at `showLimit` isn't asked (`shown` false),
    /// and the reveal falls back. After the load, the wait is at most `showLimit` + `deadline`.
    static func askReadyOnceLoaded(_ webs: [WKWebView], loadLimit: Duration, showLimit: Duration = readyShowLimit,
                                   deadline: Duration,
                                   notYetLoaded: @escaping @MainActor (WKWebView) -> Bool = { _ in false }) async -> ReadyAsk {
        let started = CACurrentMediaTime()
        let loaded = await waitForLoads(webs, limit: loadLimit, notYetLoaded: notYetLoaded)
        let loadMs = Int(((CACurrentMediaTime() - started) * 1000).rounded())
        let loadEnded = CACurrentMediaTime()
        let shown = await waitForShown(webs, limit: showLimit)
        let hiddenMs = Int(((CACurrentMediaTime() - loadEnded) * 1000).rounded())
        let asked = webs.map { $0.url?.absoluteString ?? "" }
        guard shown else {
            return ReadyAsk(asked: asked, answers: webs.map { _ in nil }, timedOut: true, loaded: loaded, loadMs: loadMs,
                            shown: false, hiddenMs: hiddenMs)
        }
        let (answers, timedOut) = await askReady(webs, deadline: deadline)
        return ReadyAsk(asked: asked, answers: answers, timedOut: timedOut, loaded: loaded, loadMs: loadMs,
                        shown: true, hiddenMs: hiddenMs)
    }

    /// Whether Readium shows `web`'s page: its scroll view not transparent and the web view not hidden (`showSpread`).
    static func shownByReadium(_ web: WKWebView) -> Bool { !web.isHidden && web.scrollView.alpha >= 0.01 }

    /// Waits until Readium shows every page in `webs` (`shownByReadium`), at most `limit`; whether it did. Heard from the
    /// layers' `opacity` and `hidden`, which `UIView.alpha` and `isHidden` set, whoever shows the page: Readium's
    /// `showSpread`, or this reader's own early unveil (`unveilPlacedPages`, `showAtAnchor`).
    static func waitForShown(_ webs: [WKWebView], limit: Duration) async -> Bool {
        let allShown: @MainActor () -> Bool = { webs.allSatisfy(shownByReadium) }
        guard !allShown() else { return true }
        let once = AnswerOnce<Bool>()
        let heard: @Sendable (Any, Any) -> Void = { _, _ in
            MainActor.assumeIsolated { if allShown() { once.resume(true) } }
        }
        var watches: [NSKeyValueObservation] = []
        for web in webs {
            watches.append(web.scrollView.layer.observe(\.opacity, options: [.new]) { a, b in heard(a, b) })
            watches.append(web.layer.observe(\.isHidden, options: [.new]) { a, b in heard(a, b) })
        }
        if allShown() { once.resume(true) }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: limit)
            once.resume(false)
        }
        let done = await withCheckedContinuation { once.wait($0) } ?? false
        timer.cancel()
        watches.forEach { $0.invalidate() }
        return done
    }

    /// Waits until none of `webs` is loading, as heard from `isLoading`, at most `limit`; whether they all finished.
    /// A web view `notYetLoaded` names is loading too, whatever WebKit says: a spread whose own load has yet to commit
    /// (`SpreadLoad.committed`) shows nothing of its document, and WebKit says a web view handed on before its page
    /// loaded isn't loading while its chapter's request is still on its way (probe run 47917929639). That isn't heard,
    /// so it is looked at every 100 ms while it holds the wait.
    static func waitForLoads(_ webs: [WKWebView], limit: Duration,
                             notYetLoaded: @escaping @MainActor (WKWebView) -> Bool = { _ in false }) async -> Bool {
        let anyLoading: @MainActor () -> Bool = { webs.contains { $0.isLoading || notYetLoaded($0) } }
        guard anyLoading() else { return true }
        let once = AnswerOnce<Bool>()
        let watches = webs.map { web in
            web.observe(\.isLoading, options: [.new]) { _, _ in
                MainActor.assumeIsolated { if !anyLoading() { once.resume(true) } }
            }
        }
        if !anyLoading() { once.resume(true) }
        let looks = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                if !anyLoading() { once.resume(true) }
            }
        }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: limit)
            once.resume(false)
        }
        let done = await withCheckedContinuation { once.wait($0) } ?? false
        timer.cancel()
        looks.cancel()
        watches.forEach { $0.invalidate() }
        return done
    }

    /// Asks every web view in `webs` at once whether its page is ready; the answers in order (nil for a call that
    /// failed or has not answered), and whether `deadline` came first. Asked with a completion handler, as `ask` does,
    /// so nothing here holds a web view while its page has yet to answer: a closed reader's page gets no frames, and
    /// a task awaiting its answer kept the web view alive (NavigatorReleaseTests, run 47057503560). The page also
    /// answers by its own deadline (`ReaderJS.pageReady`).
    static func askReady(_ webs: [WKWebView], deadline: Duration) async -> ([PageReady.Answer?], Bool) {
        final class Wait {
            var answers: [PageReady.Answer?]
            var left: Int
            var done: CheckedContinuation<Bool, Never>?
            var timedOut: Bool?
            init(_ count: Int) { answers = Array(repeating: nil, count: count); left = count }
            func end(timedOut: Bool) {
                guard self.timedOut == nil else { return }
                self.timedOut = timedOut
                done?.resume(returning: timedOut)
                done = nil
            }
        }
        guard !webs.isEmpty else { return ([], false) }
        let wait = Wait(webs.count)
        for (i, web) in webs.enumerated() {
            web.callAsyncJavaScript(ReaderJS.pageReady, arguments: [:], in: nil, in: .page) { result in
                guard wait.timedOut == nil else { return }
                wait.answers[i] = ReaderJS.readyAnswer(try? result.get())
                wait.left -= 1
                if wait.left == 0 { wait.end(timedOut: false) }
            }
        }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: deadline)
            if !Task.isCancelled { wait.end(timedOut: true) }
        }
        let timedOut = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            if let ended = wait.timedOut { done.resume(returning: ended) } else { wait.done = done }
        }
        timer.cancel()
        return (wait.answers, timedOut)
    }

    /// UI tests only: the page said ready, would the old wait (`waitForSettledPage`) have lifted by now? It is pictured
    /// twice, 50 ms apart, as that wait's quickest lift does: neither black nor bare, the two the same, and Readium's
    /// spinner down. Its bar is no reveal lifting before the old wait would have (`settled=false` or `loading=true`).
    /// It judges as the old wait did, from the web views' own snapshots, so its bare and black share that wait's blind
    /// spot (a painted page the reader's view still hides); what he sees at the lift is `checkLiftedPage`'s.
    /// Its pictures aren't counted in `pictureCost`; its ms delay the lift in tests.
    private func checkReadyPage(why: String) async {
        let started = CACurrentMediaTime()
        let loading = isLoadingPage
        let first = await snapshot(tallied: false)
        try? await Task.sleep(for: .milliseconds(50))
        let second = await snapshot(tallied: false)
        let ms = Int(((CACurrentMediaTime() - started) * 1000).rounded())
        let paper = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        guard let signature = await PageSignature.of(first), let again = await PageSignature.of(second) else {
            readerLog.notice("ready: checked (tests only), \(why, privacy: .public): no signature, in \(ms, privacy: .public) ms")
            return
        }
        readerLog.notice("ready: checked (tests only), \(why, privacy: .public): bare=\(signature.isBare(paper: paper), privacy: .public) black=\(signature.isBlack(paper: paper), privacy: .public) settled=\(signature.matches(again), privacy: .public) loading=\(loading, privacy: .public), in \(ms, privacy: .public) ms")
    }

    /// The web views in view, as `snapshot()` pictures them.
    private func visibleWebViews() -> [WKWebView] {
        let host = navigator.view!
        var webs: [WKWebView] = []
        func walk(_ v: UIView) {
            if let w = v as? WKWebView {
                let frame = w.convert(w.bounds, to: host)
                if !w.isHidden, w.alpha > 0.01, frame.intersects(host.bounds) { webs.append(w) }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        return webs
    }

    /// Where the web views sat in the host for the last snapshot: the turn's leaf and the page beneath
    /// are drawn from them, so the live page must be at the same place when the overlay lifts.
    private(set) var lastSnapshotFrames: [CGRect] = []
    /// How many looks (about 50 ms each, counted, not timed) the last `renderedSnapshot` took.
    private(set) var lastSnapshotLooks = 0
    private var landedTurns = 0

    /// The visible web views' frames in the host now.
    private func liveWebFrames() -> [CGRect] {
        let host = navigator.view!
        var out: [CGRect] = []
        func walk(_ v: UIView) {
            if let w = v as? WKWebView {
                let frame = w.convert(w.bounds, to: host)
                if !w.isHidden, w.alpha > 0.01, frame.intersects(host.bounds) { out.append(frame) }
                return
            }
            v.subviews.forEach(walk)
        }
        walk(host)
        return out
    }

    /// After a turn: did the page beneath the overlay (as drawn) and the live page agree, and did the
    /// live page stay put once the overlay lifted? Logged always; published for UI tests.
    /// Where the words begin and end on the page, from the web views themselves.
    private func publishTextBand() {
        let frames = liveWebFrames()
        guard let first = frames.first else { return }
        let text = frames.dropFirst().reduce(first) { $0.union($1) }
        let band = (top: max(0, text.minY), bottom: max(0, navigator.view.bounds.height - text.maxY))
        if let model = weakModel, model.textBand != band {
            model.textBand = band
        }
    }

    /// The page beneath a turn, pictured once, when the page says it is ready (`askPageReady`): its fonts are ready,
    /// the images in view decoded, and two frames have passed with no resize. That one picture is the leaf's underside
    /// as the leaf falls, and the landing's words check (`reportLanding`). It replaced pictures taken every 50 ms until
    /// two matched, which on CI's iPad held main a median 164 ms a turn, 127 ms of it in pictures only judging the page;
    /// every turn in which one held main 250 ms or more had a frame of 250 ms or more (main runs 47069939603,
    /// 47122028682 and 47203244691). A page still loading, one that says it didn't load, or no ready answer keeps the
    /// pictures (`renderedSnapshot`): they hold the old page for a chapter's whole load, past the answer's limits.
    /// The ready picture is the web view's own, kept where it sits (`frame`, gatefold#991), unless `wholeBecause` says
    /// why the curl needs the whole page (a spread's leaf shows it on its back).
    private func turnBeneathPicture(wholeBecause: String?) async -> (image: UIImage, frame: CGRect?) {
        let before = pictureCost
        let why = "the turn's page beneath"
        if loadMessage?.superview == nil, !pageLoadPending, await askPageReady(why: why) {
            let (image, frame) = await picture(wholeBecause: wholeBecause)
            pictureKept(image)
            lastSnapshotLooks = 1
            let cost = pictureCost.since(before)
            readerLog.notice("pictures: \(why, privacy: .public), for the leaf's underside as it falls and the landing's words check, took \(cost.line, privacy: .public) in 1 look\(frame == nil ? "" : ", kept where its web view sits", privacy: .public); drawn again since the reader opened: \(self.redrawnLine, privacy: .public)")
            noteTurnPictures(cost, fellBack: false)
            if LaunchOptions.checksWholePage, let frame, image === lastKeptPart { checkWholePage(image, frame: frame) }
            return (image, frame)
        }
        let image = await renderedSnapshot(afterChange: true, why: "\(why) (\(pageLoadPending || loadMessage?.superview != nil ? "loading" : "ready fallback"))")
        noteTurnPictures(pictureCost.since(before), fellBack: true)
        return (image, nil)
    }

    /// The page in view is still loading (Readium's spinner, or a test's held load), read without spending a held
    /// look, as `isLoadingPage` does.
    private var pageLoadPending: Bool { heldSends > 0 || heldUntilCatchUp || heldLoadLooks > 0 || readiumSpinner != nil }

    /// UI tests: a turn's picture kept as its web view gave it, against the same picture drawn on the paper as before
    /// (gatefold#991), once per theme: the same scale and color space, and the same colors at 48x64
    /// (`reader.wholePageCheck`). A kept picture in another color space would show the page's colors shifted.
    private var wholePageThemes: Set<String> = []
    private var wholePageTally = (checked: 0, scaleDiffers: 0, spaceDiffers: 0, unlike: 0)

    private func checkWholePage(_ kept: UIImage, frame: CGRect) {
        guard let theme = weakModel?.theme, wholePageThemes.insert(theme.rawValue).inserted else { return }
        let drawn = Self.cropped(drawnOnPaper([(kept, frame)], bounds: navigator.view.bounds), to: frame)
        let space = { (image: UIImage) in (image.cgImage?.colorSpace?.name as String?) ?? "none" }
        let a = WholePageColors(kept), b = WholePageColors(drawn)
        let diff = a.flatMap { a in b.map { a.difference($0) } }
        wholePageTally.checked += 1
        if kept.scale != drawn.scale { wholePageTally.scaleDiffers += 1 }
        if space(kept) != space(drawn) { wholePageTally.spaceDiffers += 1 }
        if diff.map({ $0.max > 8 || $0.mean > 1 }) ?? true { wholePageTally.unlike += 1 }
        readerLog.notice("pictures: \(theme.rawValue, privacy: .public)'s kept picture at scale \(kept.scale, privacy: .public) in \(space(kept), privacy: .public), drawn again at scale \(drawn.scale, privacy: .public) in \(space(drawn), privacy: .public); colors at 48x64 differ by \(diff.map { "at most \($0.max), \(String(format: "%.2f", $0.mean)) on average" } ?? "unread", privacy: .public)")
        let t = wholePageTally
        markForTest("reader.wholePageCheck", "checked \(t.checked) scale differs \(t.scaleDiffers) space differs \(t.spaceDiffers) unlike \(t.unlike)")
    }

    /// UI tests (gatefold#991): the screen through each turn, as the screen last drew it (`drawHierarchy` of the window,
    /// at 1x), written as PNGs into `GATEFOLD_FILMSTRIP_DIR`/turn-N from the leaf's lift until 300 ms after it lands, every
    /// other display frame, 80 at most. Each file says what was beneath the leaf: nothing yet, the web view's own picture
    /// kept where it sits, or the whole page drawn on the paper. `reader.turnFilmstrip` reads "turn N frames F kept K
    /// whole W" once a turn's frames are written. The test reads the running head's band in every frame.
    private var filmstrip: (dir: URL, turn: Int, link: CADisplayLink?, frames: Int, kept: Int, whole: Int, ticks: Int, writes: [Task<Void, Never>])?
    private var filmstripTurns = 0
    private static let filmstripDir: URL? = {
        guard LaunchOptions.isUITest, let path = ProcessInfo.processInfo.environment["GATEFOLD_FILMSTRIP_DIR"] else { return nil }
        return URL(fileURLWithPath: path)
    }()

    private func startFilmstrip() {
        guard let root = Self.filmstripDir else { return }
        filmstrip?.link?.invalidate()
        filmstripTurns += 1
        let dir = root.appending(path: "turn-\(filmstripTurns)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let link = CADisplayLink(target: self, selector: #selector(filmstripTick))
        link.add(to: .main, forMode: .common)
        filmstrip = (dir, filmstripTurns, link, 0, 0, 0, 0, [])
        filmstripFrame()
    }

    @objc private func filmstripTick() {
        guard filmstrip != nil else { return }
        filmstrip!.ticks += 1
        if filmstrip!.ticks % 2 == 0 { filmstripFrame() }
    }

    private func filmstripFrame() {
        guard let strip = filmstrip, strip.frames < 80, let window = view.window else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let shot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        let beneath = curl.beneath == nil ? "none" : curl.beneathFrame == nil ? "whole" : "kept"
        let ms = Int((CACurrentMediaTime() * 1000).rounded())
        let url = strip.dir.appending(path: String(format: "frame-%03d-%@-%d.png", strip.frames, beneath, ms))
        filmstrip!.frames += 1
        if beneath == "kept" { filmstrip!.kept += 1 }
        if beneath == "whole" { filmstrip!.whole += 1 }
        filmstrip!.writes.append(Task.detached(priority: .utility) { try? shot.pngData()?.write(to: url) })
    }

    private func stopFilmstrip() {
        guard let turn = filmstrip?.turn else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, let strip = self.filmstrip, strip.turn == turn else { return }
            strip.link?.invalidate()
            self.filmstrip = nil
            for write in strip.writes { await write.value }
            self.markForTest("reader.turnFilmstrip", "turn \(strip.turn) frames \(strip.frames) kept \(strip.kept) whole \(strip.whole)")
        }
    }

    /// UI tests: every turn's pictures of the page beneath, summed (`reader.turnPictures`). A turn the page's ready
    /// answer pictured once should judge nothing, and keep that picture as the web view gave it, drawing it again
    /// nowhere (gatefold#991); a fallback's judging pictures are counted apart.
    private var turnPictureTally = (turns: 0, used: 0, judging: 0, fallbacks: 0, fallbackJudging: 0, redrawn: 0)

    private func noteTurnPictures(_ cost: PictureCost, fellBack: Bool) {
        guard LaunchOptions.isUITest else { return }
        turnPictureTally.turns += 1
        turnPictureTally.used += cost.used
        if fellBack {
            turnPictureTally.fallbacks += 1
            turnPictureTally.fallbackJudging += cost.judging
        } else {
            turnPictureTally.judging += cost.judging
            turnPictureTally.redrawn += cost.redrawn
        }
        let t = turnPictureTally
        markForTest("reader.turnPictures", "turns \(t.turns) used \(t.used) judging \(t.judging) fallbacks \(t.fallbacks) fallback judging \(t.fallbackJudging) redrawn \(t.redrawn)")
    }

    /// UI tests: every landed turn's page as the screen shows it once it has come to rest (`screenCopy`), summed
    /// (`reader.turnLandings`): bare or black, words that differ from the picture the leaf uncovered (two web view
    /// snapshots, `reportLanding`), and a screen copy unlike that picture. The last compares two ways of copying the
    /// page, so it is counted, not judged, until known-good turns show it never mismatches.
    private var landingTally = (landed: 0, bare: 0, black: 0, wordsDiffer: 0, unlike: 0)

    private func checkLandedPage(uncovered: UIImage?, frame: CGRect?, sameWords: Bool) async {
        guard LaunchOptions.isUITest else { return }
        let started = CACurrentMediaTime()
        let paper = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        let copy = screenCopy()
        let screen = await PageSignature.of(copy)
        let picture: PageSignature? = if let uncovered { await PageSignature.of(uncovered) } else { nil }
        let bare = screen?.isBare(paper: paper) ?? true
        let black = screen?.isBlack(paper: paper) ?? false
        // A picture kept where its web view sits is compared with the screen there (gatefold#991).
        let screenThere = frame == nil ? screen : await PageSignature.of(Self.cropped(copy, to: frame))
        let like = screenThere.flatMap { s in picture.map { s.matches($0) } }
        landingTally.landed += 1
        if bare { landingTally.bare += 1 }
        if black { landingTally.black += 1 }
        if !sameWords { landingTally.wordsDiffer += 1 }
        if like == false { landingTally.unlike += 1 }
        let t = landingTally
        markForTest("reader.turnLandings", "landed \(t.landed) bare \(t.bare) black \(t.black) words differ \(t.wordsDiffer) unlike the screen \(t.unlike)")
        let ms = Int(((CACurrentMediaTime() - started) * 1000).rounded())
        readerLog.notice("turn: checked (tests only), landing \(t.landed, privacy: .public): bare=\(bare, privacy: .public) black=\(black, privacy: .public) words same=\(sameWords, privacy: .public) screen like the picture=\(like.map { "\($0)" } ?? "unknown", privacy: .public), in \(ms, privacy: .public) ms")
    }

    /// The landing probe only runs in debug builds and UI tests: it costs a snapshot per turn.
    private static let probesLanding: Bool = {
        #if DEBUG
        true
        #else
        ProcessInfo.processInfo.arguments.contains("-GatefoldUITest")
        #endif
    }()

    /// One spread turn's settle watch: the outer page's text edge in each frame drawn. `landed` is
    /// set when the leaf lands; the watch then runs on for at least `samplesAfterLanding` samples and
    /// no less than half a second, so a slow device still gets enough frames to judge (#52).
    private final class SettleWatch { var landed: ContinuousClock.Instant? }
    private static let samplesAfterLanding = 6
    private var settledTurns = 0

    /// Debug builds and UI tests: watches the outer page of a spread (the left one turning forward,
    /// the right one turning back) in every frame it can draw, from the turn's last leg until at
    /// least six samples and 0.5 s after the leaf has landed, and reports how far its words ever
    /// started from where they rest.
    /// The landing report measures only once the overlay has lifted, so it can't see a leaf that
    /// lands beside the page and is then replaced by the live one (build 14 on the iPad spread).
    private func watchSettle(forward: Bool) -> SettleWatch {
        let watch = SettleWatch()
        let paper = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        let dump = UserDefaults.standard.bool(forKey: "GatefoldDumpSettle")
        let turn = settledTurns + 1
        settledTurns = turn
        Task { [weak self] in
            var edges: [CGFloat] = []
            var frame = 0
            var afterLanding = 0
            while let self {
                if let landed = watch.landed {
                    let since = ContinuousClock.now - landed
                    if afterLanding >= Self.samplesAfterLanding, since >= .milliseconds(500) { break }
                    // The page left the window (no samples can be drawn): stop rather than spin.
                    if since >= .seconds(5) { break }
                }
                if let (image, edge) = self.settleSample(forward: forward, paper: paper) {
                    if let edge { edges.append(edge) }
                    if dump {
                        let url = URL.temporaryDirectory.appending(path: "settle-\(turn)-\(String(format: "%03d", frame)).png")
                        try? image.pngData()?.write(to: url)
                    }
                    frame += 1
                    if watch.landed != nil { afterLanding += 1 }
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard let self, let rest = edges.last else { return }
            // Positive: the words started further out than where they rest (toward the outer edge).
            let worst = edges.map { forward ? rest - $0 : $0 - rest }.max() ?? 0
            let line = "settle \(turn) frames \(frame) worst \(Int(worst.rounded())) pt"
            readerLog.notice("turn: \(line, privacy: .public) edges \(edges.map { Int($0) }, privacy: .public)")
            self.weakModel?.turnSettle = line
        }
        return watch
    }

    /// The page as on screen now (overlay included), and where the outer page's words begin: the
    /// leftmost ink on the left page, or the rightmost on the right page, in window points.
    private func settleSample(forward: Bool, paper: UInt8) -> (UIImage, CGFloat?)? {
        guard let window = view.window else { return nil }
        let page = navigator.view.convert(navigator.view.bounds, to: window)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: page.size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: CGPoint(x: -page.minX, y: -page.minY), size: window.bounds.size), afterScreenUpdates: false)
        }
        guard let cg = image.cgImage else { return (image, nil) }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return (image, nil) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let paperLuma = Double(paper) / 255
        // The body of the outer page only: past the running head and page number.
        let columns = forward ? Array(0..<(w / 2)) : Array((w / 2..<w).reversed())
        let rows = stride(from: h / 5, to: h * 4 / 5, by: 2)
        for x in columns {
            var ink = 0
            for y in rows {
                let i = (y * w + x) * 4
                let luma = (0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])) / 255
                if abs(luma - paperLuma) > 0.3 { ink += 1 }
            }
            if ink >= 3 { return (image, page.minX + CGFloat(x)) }
        }
        return (image, nil)
    }

    /// `frame`: where `image` sits in the reader's view when it is only the web view's picture (gatefold#991); the live
    /// page and the screen are compared there.
    private func reportLanding(drawn: [CGRect], image: UIImage? = nil, frame: CGRect? = nil) async {
        let overlay = curlHost.view.convert(curlHost.view.bounds, to: nil)
        let page = navigator.view.convert(navigator.view.bounds, to: nil)
        let atLift = liveWebFrames()
        try? await Task.sleep(for: .milliseconds(500))
        let rest = liveWebFrames()
        func close(_ a: [CGRect], _ b: [CGRect]) -> Bool {
            a.count == b.count && zip(a.sorted { $0.minX < $1.minX }, b.sorted { $0.minX < $1.minX }).allSatisfy {
                abs($0.minX - $1.minX) < 0.5 && abs($0.minY - $1.minY) < 0.5 && abs($0.width - $1.width) < 0.5
            }
        }
        let overlayOK = abs(overlay.minX - page.minX) < 0.5 && abs(overlay.width - page.width) < 0.5
        // The words too: the picture the leaf uncovered and the live page, a moment later, are one page.
        var sameWords = true
        if let image, let before = PageSignature(image), let after = PageSignature(Self.cropped(await snapshot(), to: frame)) {
            sameWords = before.matches(after)
        }
        let inPlace = overlayOK && close(drawn, atLift) && close(atLift, rest) && sameWords
        landedTurns += 1
        await checkLandedPage(uncovered: image, frame: frame, sameWords: sameWords)
        if LaunchOptions.isUITest, isLoadingChapter {
            landedLoading = (landedTurns, .now)
            readerLog.notice("turn: \(self.landedTurns, privacy: .public) landed while its chapter still loads (gatefold#94)")
        }
        if LaunchOptions.holdNextChapterSeconds != nil { BookOpener.turnLanded() }
        func list(_ r: [CGRect]) -> String { r.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }.joined(separator: "; ") }
        let pictures = pictureCost.since(pictureCostAtLanding)
        pictureCostAtLanding = pictureCost
        readerLog.notice("pictures: landing \(self.landedTurns, privacy: .public) took \(pictures.line, privacy: .public) since the last")
        let line = "landed \(landedTurns) overlay \(Int(overlay.minX)) page \(Int(page.minX)) drawn [\(list(drawn))] lift [\(list(atLift))] rest [\(list(rest))] words \(sameWords ? "same" : "differ") " + (inPlace ? "in place" : "moved")
        readerLog.notice("turn: \(line, privacy: .public)")
        weakModel?.turnPlacement = line
    }

    /// With `waitsForLoad` false the page is pictured as it is, a few tries at most, however long
    /// Readium's spinner stays up: a jump's old page.
    /// `stillWanted`: looked at before each look; once false, the picture as it is now is returned at once (a veil
    /// let go while its page was pictured has nothing left to show it on).
    /// `keeps`: the caller keeps the picture's pixels (false for one that only waits for the page to settle). `why`
    /// names the caller in the log line. `fresh`: each look updates and paints the page first (`picture(fresh:)`).
    func renderedSnapshot(afterChange: Bool, waitsForLoad: Bool = true, keeps: Bool = true, why: String = "",
                          fresh: Bool = false, stillWanted: () -> Bool = { true }) async -> UIImage {
        await renderedPicture(afterChange: afterChange, waitsForLoad: waitsForLoad, keeps: keeps, why: why,
                              wholeBecause: "a caller that wants the whole view", fresh: fresh, stillWanted: stillWanted).image
    }

    /// `renderedSnapshot`'s picture, as `picture(wholeBecause:)` takes it: with `wholeBecause` nil, the one web view's own
    /// picture and where it sits (`frame`) when it can be kept so.
    func renderedPicture(afterChange: Bool, waitsForLoad: Bool = true, keeps: Bool = true, why: String = "",
                         wholeBecause: String?, fresh: Bool = false,
                         stillWanted: () -> Bool = { true }) async -> (image: UIImage, frame: CGRect?) {
        let before = pictureCost
        let picture = await lookForRenderedPage(afterChange: afterChange, waitsForLoad: waitsForLoad, wholeBecause: wholeBecause,
                                                // A picture only judged is drawn off main (`picture(offMain:)`).
                                                fresh: fresh, offMain: !keeps, stillWanted: stillWanted)
        if keeps { pictureKept(picture.image) }
        let cost = pictureCost.since(before)
        readerLog.notice("pictures: a wait for \(afterChange ? "a settled page" : "the page as it is", privacy: .public)\(keeps ? "" : " (its picture not kept)", privacy: .public)\(why.isEmpty ? "" : ", \(why)", privacy: .public) took \(cost.line, privacy: .public) in \(self.lastSnapshotLooks, privacy: .public) looks")
        return picture
    }

    private func lookForRenderedPage(afterChange: Bool, waitsForLoad: Bool, wholeBecause: String?, fresh: Bool,
                                     offMain: Bool = false,
                                     stillWanted: () -> Bool) async -> (image: UIImage, frame: CGRect?) {
        let paper = PageSignature.rgb(weakModel?.theme.uiBackground ?? .white)
        var last: (UIImage, CGRect?, PageSignature)?
        // A turn or a jump into a chapter still loading holds the old page until it has: as long as
        // Readium's spinner is up (its own allowance of looks), else up to 40 looks for a page that is
        // still bare. The spinner's allowance was 8 s in all: on CI's iPad a Contents jump's chapter
        // took over 25 s, and the veil lifted onto a blank page and a spinner.
        var loadingLooks = 0
        var attempt = 0
        defer { lastSnapshotLooks = loadingLooks + attempt }
        var firstLook: (image: UIImage, frame: CGRect?)?
        // A jump's old page still loading is looked at once: the jump starts after it (gatefold#155).
        let attempts = waitsForLoad ? 40 : OldPagePicture.tries(stillLoading: !afterChange && (heldLoadLooks > 0 || readiumSpinner != nil))
        while attempt < attempts {
            if afterChange || attempt > 0 || loadingLooks > 0 { try? await Task.sleep(for: .milliseconds(attempt == 0 && loadingLooks == 0 ? 60 : 50)) }
            guard stillWanted() else { break }
            // The page beneath says it didn't load (`showLoadMessageIfDue`): there is no picture of it to wait for, and the
            // turn waiting on one held his old page over the message, 8.4 s on verify run 46840788101.
            if afterChange, loadMessage?.superview != nil {
                readerLog.notice("snapshot: the page beneath says it didn't load; pictured as it is")
                break
            }
            if attempt == 0, loadingLooks == 0, heldLoadLooks == 0, readiumSpinner != nil {
                readerLog.notice("snapshot: Readium's spinner is up \(afterChange ? "on the page beneath" : "on the page in view", privacy: .public): \(self.spinnerReport(), privacy: .public)")
            }
            if waitsForLoad, isLoadingPage {
                await unveilPlacedPages()
                if isLoadingPage, loadingLooks < Self.loadingLooks { loadingLooks += 1; last = nil; continue }
            }
            defer { attempt += 1 }
            let (image, frame) = await picture(wholeBecause: wholeBecause, fresh: fresh, offMain: offMain)
            if attempt == 0 { firstLook = (image, frame) }
            guard let signature = await PageSignature.of(image) else { return (image, frame) }
            // A test's held load (`holdOldPageLoadLooks`) pictures the old page as a bare one, the
            // way a page still loading looks, so the few tries and the fallback below are what run.
            let heldBare = !waitsForLoad && !afterChange && heldLoadLooks > 0
            let usable = !heldBare && !signature.isBlack(paper: paper) && !signature.isBare(paper: paper)
            if usable, !afterChange { return (image, frame) }
            if usable, let (_, previousFrame, previous) = last, previousFrame == frame, previous.matches(signature) { return (image, frame) }
            if usable { last = (image, frame, signature) }
            if !usable { readerLog.notice("snapshot \(attempt) unusable: black=\(signature.isBlack(paper: paper)) bare=\(signature.isBare(paper: paper))") }
        }
        if loadingLooks > 0 { readerLog.notice("veil: held the old page \(loadingLooks, privacy: .public) looks while the chapter loaded") }
        if let last { return (last.0, last.1) }
        // One look was all a page still loading gets: another would only hold the jump back again.
        let final: (image: UIImage, frame: CGRect?)
        if attempts == 1, let firstLook { final = firstLook } else { final = await picture(wholeBecause: wholeBecause, fresh: fresh, offMain: offMain) }
        // A page pictured as it is never shows black under a jump's veil: an empty picture lets the
        // veil's paper show instead.
        if !waitsForLoad, let signature = await PageSignature.of(final.image), signature.isBlack(paper: paper) {
            let color = weakModel?.theme.uiBackground ?? .white
            let empty = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return (empty, nil)
        }
        return final
    }

    /// How many looks (about 50 ms each) the old page is held while Readium's spinner is up.
    static let loadingLooks = 1200

    /// Waits while Readium's spinner is up, showing a page that has scrolled into place as soon as it
    /// has painted; returns the looks it took. Nothing that covers the page (the opening cover, the
    /// reopen picture, a reflow's cover, a jump's veil) lifts onto the spinner: it waits here first,
    /// counted in looks, not seconds (#38).
    @discardableResult
    func waitWhileLoading() async -> Int {
        var looks = 0
        // A load held until Catch up has no allowance and spends none: the test's tap ends it, and the real
        // load after it still gets its own. Nor does an opening hold still waiting for the words beneath.
        while isLoadingPage, looks < Self.loadingLooks || heldUntilCatchUp || waitingForWordsBeneath {
            await unveilPlacedPages()
            guard isLoadingPage else { break }
            if !heldUntilCatchUp, !waitingForWordsBeneath { looks += 1 }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if looks > 0 { readerLog.notice("veil: waited \(looks, privacy: .public) looks for the chapter to load") }
        return looks
    }

    private func nextFrame() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { c.resume() }
        }
    }
}

/// A 24×32 greyscale thumbnail of a snapshot, to tell a painted page from a black or bare one and
/// a settled page from one still laying out.
struct PageSignature {
    var pixels: [UInt8]

    init?(_ image: UIImage) {
        guard let cg = image.cgImage else { return nil }
        self.init(cg)
    }

    /// The signature drawn off the main thread. Scaling a full page's picture down to 24x32 took 52 to 82 ms of
    /// main's longest hold in every jump (gatefold run 46305082924), while the page waited to move.
    static func of(_ image: UIImage) async -> PageSignature? {
        guard let cg = image.cgImage else { return nil }
        return await Task.detached(priority: .userInitiated) { PageSignature(cg) }.value
    }

    init?(_ cg: CGImage) {
        let w = 24, h = 32
        var buffer = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        pixels = buffer
    }

    static func rgb(_ color: UIColor) -> UInt8 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UInt8(max(0, min(255, (0.299 * r + 0.587 * g + 0.114 * b) * 255)))
    }

    var mean: Double { Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count) }

    /// Nearly black on a theme whose paper is not.
    func isBlack(paper: UInt8) -> Bool { paper > 40 && mean < 12 }

    /// Paper with nothing on it: no pixel strays more than a little from the paper's grey.
    func isBare(paper: UInt8) -> Bool {
        if pixels.filter({ abs(Int($0) - Int(paper)) > 10 }).count < 3 { return true }
        // Or a page of any one colour (a chapter still loading shows a white page and a spinner).
        let sorted = pixels.sorted()
        let median = Int(sorted[sorted.count / 2])
        return pixels.filter { abs(Int($0) - median) > 10 }.count < 6
    }

    /// For the log: the mean difference, and the cells (of 24 by 32, from the top left) that differ by more than 20,
    /// as their bounds and each signature's mean grey within them: "mean 7.4, cells 12-18 x 15-21: 249 here, 82 there".
    func differences(from other: PageSignature) -> String {
        guard other.pixels.count == pixels.count else { return "sizes differ" }
        let w = 24
        let diff = zip(pixels, other.pixels).map { abs(Int($0) - Int($1)) }
        let mean = Double(diff.reduce(0, +)) / Double(diff.count)
        // A bitmap context's memory holds the picture's top row first.
        let cells = diff.indices.filter { diff[$0] > 20 }.map { (x: $0 % w, y: $0 / w) }
        guard let x0 = cells.map(\.x).min(), let x1 = cells.map(\.x).max(),
              let y0 = cells.map(\.y).min(), let y1 = cells.map(\.y).max() else { return String(format: "mean %.1f, no cell over 20", mean) }
        let inBox = { (p: [UInt8]) -> Int in
            let v = (y0...y1).flatMap { y in (x0...x1).map { x in Int(p[y * w + x]) } }
            return v.reduce(0, +) / v.count
        }
        return String(format: "mean %.1f, %d cells in x %d-%d y %d-%d: %d in the leaf, %d on the page", mean, cells.count, x0, x1, y0, y1,
                      inBox(pixels), inBox(other.pixels))
    }

    func matches(_ other: PageSignature) -> Bool {
        guard other.pixels.count == pixels.count else { return false }
        let diff = zip(pixels, other.pixels).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(diff) / Double(pixels.count) < 1.5
    }
}

struct ReaderHostView: UIViewControllerRepresentable {
    let controller: ReaderHostController

    func makeUIViewController(context: Context) -> ReaderHostController { controller }
    func updateUIViewController(_ controller: ReaderHostController, context: Context) {}
}

/// Readium's tap, with a memory that a fresh touch can clear. Readium's own waited for ever on a
/// finger whose web view went away before it reported lifting, and no tap was answered again (gatefold#321).
/// A long press is never a tap, however late the page sees its selection: the glass times each touch (`HeldTouches`).
@MainActor private final class PageTapObserver: InputObserving {
    private var tracker = TapTracker<AnyHashable>()
    private var held = HeldTouches()
    /// The glass's first finger now down.
    private var onGlass: Int?
    /// The glass's touch each finger the page reported down is.
    private var claims: [AnyHashable: Int] = [:]
    private let onTap: @MainActor (PointerEvent) async -> Bool

    init(onTap: @escaping @MainActor (PointerEvent) async -> Bool) {
        self.onTap = onTap
    }

    func aloneOnTheGlass() { tracker.aloneOnTheGlass() }

    /// The glass's first finger went down at `point` (in the navigator's view) at `time` (`UITouch.timestamp`).
    func glassDown(at point: CGPoint, time: TimeInterval) { onGlass = held.began(at: point, time: time) }

    /// That finger travelled a drag's distance: no tap, however its page reports the drift.
    func glassDragged() {
        guard let onGlass else { return }
        held.dragged(onGlass)
    }

    /// That finger lifted, or its touch was cancelled.
    func glassLifted(time: TimeInterval) {
        guard let onGlass else { return }
        held.lifted(onGlass, time: time)
        self.onGlass = nil
    }

    func didReceive(_ event: PointerEvent) async -> Bool {
        // Taps only: a mouse or trackpad click is Readium's, as it was with `.tap`.
        guard event.pointer.type == .touch else { return false }
        let phase: TapTracker<AnyHashable>.Phase = switch event.phase {
        case .down: .down
        case .move: .move
        case .up: .up
        case .cancel: .cancel
        }
        let id = event.pointer.id
        if phase == .down { claims[id] = held.claim(at: event.location, time: ProcessInfo.processInfo.systemUptime) }
        let claim = claims[id]
        if phase == .up || phase == .cancel { claims[id] = nil }
        guard tracker.receive(phase, id: id, at: event.location, plain: event.modifiers == []) else { return false }
        if held.isNoTap(claim) {
            let ms = Int((held.held(claim) ?? 0) * 1000)
            readerLog.notice("tap: none; the glass held that touch \(ms, privacy: .public) ms or saw it drag, no tap, at x \(Int(event.location.x), privacy: .public) y \(Int(event.location.y), privacy: .public)")
            return false
        }
        return await onTap(event)
    }

    func didReceive(_ event: KeyEvent) async -> Bool { false }
}

/// Reports that a touch began, then steps aside without claiming it.
private final class TouchNoticer: UIGestureRecognizer {
    /// Called with true when no other finger is on the glass, and where the finger went down in the view.
    private let onTouch: (Bool, CGPoint) -> Void
    private let onDrag: () -> Void
    /// The first finger down, where and when (`UITouch.timestamp`), and when it lifted or was cancelled; the page's
    /// tap times its touches by these (`PageTapObserver`).
    private let onFirstDown: (CGPoint, TimeInterval) -> Void
    private let onFirstLift: (TimeInterval) -> Void
    private let onFirstDrag: () -> Void
    /// The first finger down and where it went down, until it travels far enough to be a drag (a tap
    /// never does). Only that finger is measured: two fingers apart are no drag.
    private var first: (touch: UITouch, at: CGPoint)?

    init(onTouch: @escaping (Bool, CGPoint) -> Void, onDrag: @escaping () -> Void,
         onFirstDown: @escaping (CGPoint, TimeInterval) -> Void, onFirstLift: @escaping (TimeInterval) -> Void,
         onFirstDrag: @escaping () -> Void) {
        self.onTouch = onTouch
        self.onDrag = onDrag
        self.onFirstDown = onFirstDown
        self.onFirstLift = onFirstLift
        self.onFirstDrag = onFirstDrag
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if LaunchOptions.isUITest, let touch = touches.first {
            let now = ProcessInfo.processInfo.systemUptime
            readerLog.notice("touch: landed at uptime \(touch.timestamp, format: .fixed(precision: 3), privacy: .public), reached the page \(Int((now - touch.timestamp) * 1000), privacy: .public) ms later")
        }
        let down = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        onTouch(down <= touches.count, touches.first?.location(in: view) ?? .zero)
        if first == nil, let touch = touches.first {
            first = (touch, touch.location(in: view))
            onFirstDown(touch.location(in: view), touch.timestamp)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let first, touches.contains(first.touch) else { return }
        let here = first.touch.location(in: view)
        guard hypot(here.x - first.at.x, here.y - first.at.y) > 10 else { return }
        self.first = nil
        onFirstDrag()
        onDrag()
        state = .failed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches)
        state = .failed
    }

    private func lift(_ touches: Set<UITouch>) {
        guard let first, touches.contains(first.touch) else { return }
        onFirstLift(first.touch.timestamp)
    }

    override func reset() { first = nil }
}

extension Decoration.Style.Id {
    static var gatefoldSync: Self { "gatefoldSync" }
    static var gatefoldMatch: Self { "gatefoldMatch" }
}

extension HTMLDecorationTemplate {
    /// A ribbon-coloured underline that draws itself in from the left, holds with the Back pill, then fades.
    static func gatefoldSync() -> HTMLDecorationTemplate { HTMLDecorationTemplate(
        layout: .boxes,
        element: { decoration in
            let tint = (decoration.style.config as? String) ?? "#9A3B26"
            return "<div class=\"gatefold-sync\" style=\"--gf-tint: \(tint);\"/>"
        },
        stylesheet: """
        .gatefold-sync {
            box-sizing: border-box;
            border-bottom: 2px solid var(--gf-tint);
            clip-path: inset(0 100% 0 0);
            animation: gatefold-draw 0.6s ease-out forwards, gatefold-fade 1s ease-in 7.6s forwards;
        }
        @media (prefers-reduced-motion: reduce) {
            .gatefold-sync { clip-path: none; animation: gatefold-fade 1s ease-in 7.6s forwards; }
        }
        @keyframes gatefold-draw { to { clip-path: inset(0 0 0 0); } }
        @keyframes gatefold-fade { from { opacity: 1; } to { opacity: 0; } }
        """
    ) }

    /// A search match's underline: the sync one's look, drawn in the same way, with no fade. It keeps the sync
    /// class, so `clearUnderline` and the UI tests' probe treat it as the same mark.
    static func gatefoldMatch() -> HTMLDecorationTemplate { HTMLDecorationTemplate(
        layout: .boxes,
        element: { decoration in
            let tint = (decoration.style.config as? String) ?? "#9A3B26"
            return "<div class=\"gatefold-sync gatefold-match\" style=\"--gf-tint: \(tint);\"/>"
        },
        stylesheet: """
        .gatefold-sync.gatefold-match {
            box-sizing: border-box;
            border-bottom: 2px solid var(--gf-tint);
            clip-path: inset(0 100% 0 0);
            animation: gatefold-match-draw 0.6s ease-out forwards;
        }
        @media (prefers-reduced-motion: reduce) {
            .gatefold-sync.gatefold-match { clip-path: none; animation: none; }
        }
        @keyframes gatefold-match-draw { to { clip-path: inset(0 0 0 0); } }
        """
    ) }
}

/// Counts a turn's frames and the ones that came late (more than half a frame past due), for the log, and hands back
/// its longest frame (`TurnFrames`).
@MainActor
final class FrameWatch: NSObject {
    /// The longest a watch runs: a turn that never ends (stopped by nothing) stops its watch here.
    let cap: CFTimeInterval
    private var link: CADisplayLink?
    /// Whether its display link is running: only from a turn's start until it ends.
    var isRunning: Bool { link != nil }

    init(cap: CFTimeInterval = 20) {
        self.cap = cap
    }

    private var last: CFTimeInterval = 0
    private var began: CFTimeInterval = 0
    /// When the turn started (`start`), for the UI tests' frame log (`FrameLog.noteTurn`).
    private var turnBegan: CFTimeInterval = 0
    private var frames = 0, late = 0
    private var worst: CFTimeInterval = 0
    /// The frames since `markFinish`: the turn's finish, once it let go of its veil.
    private(set) var finish: (frames: Int, late: Int, worstMs: Int)?
    private var finishWorst: CFTimeInterval = 0
    /// Whether the cap stopped this turn's watch before it ended: its frames are not counted, though its finish still is.
    private var capped = false
    /// Whether the running link counts only the finish, started after the cap stopped the turn's watch.
    private var finishOnly = false

    func start() {
        link?.invalidate()
        frames = 0; late = 0; worst = 0
        finish = nil; finishWorst = 0
        capped = false; finishOnly = false
        run()
        turnBegan = began
    }

    private func run() {
        last = 0
        began = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if link.timestamp - began > cap {
            link.invalidate()
            self.link = nil
            capped = true
            readerLog.notice("turn frames: no end after \(Int(self.cap), privacy: .public) s; the watch stopped, the turn not counted")
            return
        }
        defer { last = link.timestamp }
        guard last > 0 else { return }
        let gap = link.timestamp - last
        let due = link.targetTimestamp - link.timestamp
        let isLate = due > 0 && gap > due * 1.5
        if !finishOnly {
            frames += 1
            worst = max(worst, gap)
            if isLate { late += 1 }
        }
        if let counted = finish {
            finishWorst = max(finishWorst, gap)
            finish = (counted.frames + 1, counted.late + (isLate ? 1 : 0), Int(finishWorst * 1000))
        }
    }

    /// From here on the frames are the turn's finish too (`finish`).
    /// A turn that waited past the cap (a chapter that never came) still has its finish counted, on a link of its own.
    func markFinish() {
        guard finish == nil, link != nil || capped else { return }
        if link == nil {
            finishOnly = true
            run()
        }
        finish = (0, 0, 0)
    }

    /// The turn's longest frame in ms, nil if no frame came (or the watch never started).
    @discardableResult
    func stop(counting: Bool) -> Int? {
        guard let link else { return nil }
        link.invalidate()
        self.link = nil
        #if DEBUG
        FrameLog.noteTurn(began: turnBegan, ended: CACurrentMediaTime())
        #endif
        if finishOnly {
            finishOnly = false
            readerLog.notice("turn frames: past the cap; its finish \(self.finish?.frames ?? 0, privacy: .public) frames, \(self.finish?.late ?? 0, privacy: .public) late, worst \(self.finish?.worstMs ?? 0, privacy: .public) ms, not counted")
            return nil
        }
        readerLog.notice("turn frames: \(self.frames, privacy: .public) frames, \(self.late, privacy: .public) late, worst \(Int(self.worst * 1000), privacy: .public) ms, counting \(counting, privacy: .public)")
        return frames > 0 ? Int(worst * 1000) : nil
    }
}

/// A picture of the page over paper, at the picture's own proportions and whole, centred in whatever size the
/// cover is given (gatefold#537).
final class WholePictureCover: UIView {
    private let picture: UIView
    private let size: CGSize

    init(picture: UIView, size: CGSize, frame: CGRect) {
        self.picture = picture
        self.size = size
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityElementsHidden = true
        picture.bounds = CGRect(origin: .zero, size: size)
        addSubview(picture)
        place()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func place() {
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        picture.transform = CGAffineTransform(scaleX: scale, y: scale)
        picture.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

/// UI tests: judges every display frame until `judge` returns nil (its reasons a frame wasn't whole, or none),
/// or for 30 s at most, then reports the frames, the broken ones and every reason seen (gatefold#537).
@MainActor
final class TurnFrameWatch: NSObject {
    private var link: CADisplayLink?
    private var frames = 0, broken = 0
    private var why = Set<String>()
    private let judge: () -> [String]?
    private let ended: (Int, Int, Set<String>) -> Void
    private let until = ContinuousClock.now + .seconds(30)

    init(judge: @escaping () -> [String]?, ended: @escaping (Int, Int, Set<String>) -> Void) {
        self.judge = judge
        self.ended = ended
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard ContinuousClock.now < until, let reasons = judge() else {
            if ContinuousClock.now >= until { why.insert("no end in 30 s") }
            stop()
            ended(frames, broken, why)
            return
        }
        frames += 1
        if !reasons.isEmpty { broken += 1; why.formUnion(reasons) }
    }
}

/// Counts display frames while `standing` holds (the risen leaf of an unfold waiting on its spread), then stops.
@MainActor
final class LeafWatch: NSObject {
    private var link: CADisplayLink?
    private var frames = 0
    private let standing: () -> Bool
    private let frame: () -> Void
    private let ended: (Int) -> Void

    init(standing: @escaping () -> Bool, frame: @escaping () -> Void, ended: @escaping (Int) -> Void) {
        self.standing = standing
        self.frame = frame
        self.ended = ended
    }

    /// The link holds this watch until the leaf stops standing.
    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard standing() else {
            link.invalidate()
            self.link = nil
            ended(frames)
            return
        }
        frames += 1
        frame()
    }
}

/// A counter's only delegate: it lays the chapter out in the page's bands and answers nothing else, so
/// its moves never reach the reader (`ReaderHostController.countPages`).
@MainActor
private final class CountingInsets: NSObject, EPUBNavigatorDelegate {
    private let inset: () -> UIEdgeInsets?
    init(_ inset: @escaping () -> UIEdgeInsets?) { self.inset = inset }
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? { inset() }
    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {}
    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}
}

/// Tests only (`-GatefoldStallOpenScripts`): the page answers none of the app's scripts for a number of looks after the
/// reader opens, the way CI's starved iPad left a reopen's restore waiting (gatefold#310).
@MainActor
enum OpenScriptStall {
    private static var looksLeft = 0
    private static var armed = false

    /// Once per launch: only the first reader's open is stalled, and a second host never restarts the count.
    static func arm() {
        guard !armed, let looks = LaunchOptions.stallOpenScriptsLooks, looks > 0 else { return }
        armed = true
        looksLeft = looks
        readerLog.notice("open: the page's scripts held for \(looks, privacy: .public) looks, for the test (GatefoldStallOpenScripts)")
        Task { @MainActor in
            while looksLeft > 0 {
                try? await Task.sleep(for: .milliseconds(50))
                looksLeft -= 1
            }
            readerLog.notice("open: the page's scripts answer again (GatefoldStallOpenScripts)")
        }
    }

    static func wait() async {
        while looksLeft > 0 { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

extension ReaderHostController {
    /// UI tests' logs: whether `navigator` is the page a reader shows, not one that only has a reader as its delegate.
    static func isReadersOwn(_ navigator: EPUBNavigatorViewController) -> Bool {
        (navigator.delegate as? ReaderHostController)?.navigator === navigator
    }
}

/// UI tests: each reader spread's own move after its load (`EPUBNavigatorViewController.reportsMoveAfterLoad`) is logged
/// with the place it goes to, so a page that ends somewhere else shows which move put it there (gatefold#780).
@MainActor
enum MoveAfterLoad {
    static func watch() {
        guard LaunchOptions.isUITest, EPUBNavigatorViewController.reportsMoveAfterLoad == nil else { return }
        EPUBNavigatorViewController.reportsMoveAfterLoad = { navigator, href, place in
            // A counter's or a standby's spread isn't the reader's page, nor is any other navigator with a reader as
            // its delegate: its lines would read as the page's.
            guard ReaderHostController.isReadersOwn(navigator) else { return }
            let file = href.split(separator: "/").last.map(String.init) ?? href
            readerLog.notice("spread: \(file, privacy: .public) goes after its load to \(place, privacy: .public)")
        }
    }
}

/// UI tests: what each reader spread's scroll view does while the spread loads and for a few seconds after each move
/// (`EPUBNavigatorViewController.reportsNativeScroll`): its offset and content width before and after each change, the
/// move running, whether he was touching, and where the page's script saw itself. A page that ends somewhere other than
/// where it was sent then shows whether a move, the scroll view or a late layout put it there (gatefold#780, #790).
@MainActor
enum NativeScroll {
    static func watch() {
        guard LaunchOptions.isUITest, EPUBNavigatorViewController.reportsNativeScroll == nil else { return }
        EPUBNavigatorViewController.reportsNativeScroll = { navigator, href, line in
            // A counter's or a standby's spread isn't the reader's page, nor is any other navigator with a reader as
            // its delegate: its lines would read as the page's.
            guard ReaderHostController.isReadersOwn(navigator) else { return }
            let file = href.split(separator: "/").last.map(String.init) ?? href
            readerLog.notice("scroll view: \(file, privacy: .public) \(line, privacy: .public)")
        }
    }
}

/// The first answer to a wait (`ReaderHostController.answered`): the body's, the watch's nil, or a cancel's nil.
@MainActor
private final class AnswerOnce<T: Sendable> {
    private var continuation: CheckedContinuation<T?, Never>?
    private var answer: T??
    private(set) var bodyAnswered = false
    var answered: Bool { answer != nil }

    func wait(_ continuation: CheckedContinuation<T?, Never>) {
        if let answer { continuation.resume(returning: answer) } else { self.continuation = continuation }
    }

    func resume(_ value: T?) {
        guard answer == nil else { return }
        if value != nil { bodyAnswered = true }
        answer = .some(value)
        continuation?.resume(returning: value)
        continuation = nil
    }
}

/// Tests only (`-GatefoldStallCounterChapter`): one chapter's counter never hears back from its first look, as a
/// counter on CI's starved iPad stopped answering mid-count (gatefold#378). Once per launch: the look answers
/// again only once that counter has been taken out of the reader, as Readium resumes a cleared page's scripts.
@MainActor
enum CounterStall {
    private static var stalled: String?
    private static var armed = false

    /// Names the chapter, the first time a count starts.
    static func arm(_ publication: Publication) {
        guard !armed, let index = LaunchOptions.stallCounterChapter, publication.readingOrder.indices.contains(index) else { return }
        armed = true
        stalled = publication.readingOrder[index].url().removingFragment().string
    }

    /// Holds `href`'s look if it is the stalled chapter, until `counting` leaves the reader.
    static func hold(_ href: String, in counting: EPUBNavigatorViewController) async {
        guard let chapter = stalled, chapter == href else { return }
        stalled = nil
        readerLog.notice("pages: \(href, privacy: .public)'s counter hears nothing back, for the test (GatefoldStallCounterChapter)")
        while counting.parent != nil { try? await Task.sleep(for: .milliseconds(50)) }
        readerLog.notice("pages: \(href, privacy: .public)'s stalled counter left the reader (GatefoldStallCounterChapter)")
    }
}

/// Tests only (`-GatefoldMutePageOnRestart`): the reader's page stops answering its scripts once the 12 s watchdog first
/// starts a reflow again, as a page whose web content process was suspended (gatefold#1037: the restart's first script
/// never came back, and the reader sat silent under it for 7 minutes). Its scripts wait until its navigator leaves the
/// reader, then find no spread and run again on the page that took its place. Once per launch.
@MainActor
enum PageMute {
    private static var muted: ObjectIdentifier?
    private static var armed = false
    private static var waiting: [CheckedContinuation<Void, Never>] = []
    /// Says the muted page left (the test's `reader.pageMute` marker).
    private static var onLeft: (() -> Void)?

    /// Mutes `navigator`'s page, the first time the watchdog starts a reflow again. `mark` says how it stands: "muted",
    /// then "left".
    static func arm(_ navigator: EPUBNavigatorViewController, mark: @escaping (String) -> Void) {
        guard LaunchOptions.mutePageOnRestart, !armed else { return }
        armed = true
        muted = ObjectIdentifier(navigator)
        onLeft = { mark("left") }
        mark("muted")
        readerLog.notice("reflow: the page stops answering its scripts, for the test (GatefoldMutePageOnRestart)")
    }

    /// True when `navigator`'s page is the muted one, once it has left the reader; false at once for any other.
    static func hold(_ navigator: EPUBNavigatorViewController) async -> Bool {
        guard let muted, muted == ObjectIdentifier(navigator) else { return false }
        await withCheckedContinuation { waiting.append($0) }
        return true
    }

    /// `navigator` leaves the reader: if its page was the muted one, its scripts' waits end.
    static func left(_ navigator: EPUBNavigatorViewController) {
        guard let muted, muted == ObjectIdentifier(navigator) else { return }
        self.muted = nil
        readerLog.notice("reflow: the page that stopped answering left the reader (GatefoldMutePageOnRestart)")
        onLeft?()
        onLeft = nil
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

/// A script found no spread to run on, or its spread was replaced while it waited (gatefold#109).
struct SpreadChanged: Error {}

extension EPUBNavigatorViewController {
    /// A script's answer on the spread on screen, nil if it ran and failed there. Throws `SpreadChanged`
    /// when it never ran: Readium's `spreadNotLoaded`, for no spread yet or one cleared while it waited.
    func answer(_ script: String) async throws -> Any? {
        await OpenScriptStall.wait()
        if await PageMute.hold(self) { throw SpreadChanged() }
        switch await evaluateJavaScript(script) {
        case let .success(value):
            return value
        case let .failure(error):
            if let error = error as? EPUBNavigatorViewController.EPUBError, case .spreadNotLoaded = error { throw SpreadChanged() }
            return nil
        }
    }
}

/// Tests only: the held load's marker, which counts how often a UI test has read it (each read of the screen asks
/// every element for its value), so a hold can wait on the test's reads rather than on time.
/// UI tests: a marker whose value is read fresh at each look (`reader.screen`).
private final class LiveValueMarker: UIView {
    var read: () -> String? = { nil }
    override var accessibilityValue: String? {
        get { read() }
        set {}
    }
}

private final class ReadCountingMarker: UIView {
    private(set) var reads = 0
    private var value: String?
    override var accessibilityValue: String? {
        get { reads += 1; return value }
        set { value = newValue }
    }
}

/// One script's answer, given by its completion handler and waited for by a task (`readScrollUnderTurn`).
@MainActor
private final class ScriptAnswer {
    private var given: String??
    private var waiting: CheckedContinuation<String?, Never>?
    func give(_ value: String?) {
        if let waiting { self.waiting = nil; waiting.resume(returning: value) } else { given = .some(value) }
    }
    func wait() async -> String? {
        if let given { return given }
        return await withCheckedContinuation { waiting = $0 }
    }
}

/// A picture's colors at 48x64, in sRGB, to tell two copies of one page apart by color (gatefold#991).
struct WholePageColors {
    var rgba: [UInt8]

    init?(_ image: UIImage) {
        guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = 48, h = 64
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        rgba = buffer
    }

    /// The largest difference in any channel of any pixel, and the mean difference.
    func difference(_ other: WholePageColors) -> (max: Int, mean: Double) {
        let d = zip(rgba, other.rgba).map { abs(Int($0) - Int($1)) }
        return (d.max() ?? 0, Double(d.reduce(0, +)) / Double(max(1, d.count)))
    }
}

import GatefoldCore
import OuroHX
import ReadiumNavigator
import ReadiumShared
import SwiftUI
import QuartzCore
import WebKit

@main
struct GatefoldApp: App {
    @State private var app: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Until the first frame, iOS shows the launch screen in the system's appearance, not the book's
        // paper: a Midnight reopen in light mode flashes light paper. The app can't theme that screen;
        // it can only reach its own first (already Midnight) frame sooner, so the time is logged.
        let entered = LaunchClock.sinceLaunch
        let enteredCPU = CPUClock.launchText()
        _ = QuickLookLink.keep()
        #if DEBUG
        if LaunchOptions.clearMetalCache { ShaderCache.clearForUITest() }
        MainThreadWatch.startIfUITest()
        if LaunchOptions.launchProfile { MainThreadWatch.profileStart() }
        ViewAnimationLedger.startIfUITest()
        TouchCount.startIfUITest()
        KeyboardWatch.startIfUITest()
        FrameLog.startIfAsked()
        if let seconds = LaunchOptions.endsAfterSeconds { EndItself.after(seconds) }
        #endif
        // Readium's own log lines (its end hold's stops among them) go to the reader log.
        ReadiumLog.enable()
        // Counts-only download telemetry (TestFlight and release builds only), each report saying phone, pad or foldable.
        GatefoldTelemetry.shared.learnDeviceClass()
        GatefoldTelemetry.shared.start()
        let model = AppModel()
        _app = State(initialValue: model)
        ActionHandlers.bind(to: model)
        readerLog.notice("launch: app entered \(entered, privacy: .public) s after the process started (\(enteredCPU, privacy: .public)); model ready at \(LaunchClock.sinceLaunch, privacy: .public) s")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .ouroTheme(.gatefold)
                .ouroToaster()
                .environment(app)
                // A book opened in Gatefold from Files, Mail, Safari or any share sheet ("Open in", "Copy to").
                .noticingFold { GatefoldTelemetry.shared.noteFold() }
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    app.handOver(url)
                }
                .task { await app.start() }
                .task { LaunchOptions.applyInterfaceStyle() }
                .task {
                    LaunchClock.firstFrame(opensTo: app.openBookID == nil ? .shelf : .book) { [app] in app.coversDrawn }
                    OwnLaunchWork.firstFrame()
                    // The Metal curl's pipeline (gatefold#1048), made off main from the first frame.
                    if LaunchOptions.metalCurl { Task { await MetalCurl.prepare() } }
                    await WebWarmup.startUnlessABookOpens(bookAsked: app.openBookID != nil)
                }
                #if DEBUG
                .task { LaunchMarkRenderer.renderIfAsked() }
                .task { await SystemInsetInjector.runIfAsked() }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            GatefoldTelemetry.shared.appPhase = switch phase {
            case .active: "active"
            case .inactive: "inactive"
            case .background: "background"
            @unknown default: "other"
            }
            switch phase {
            case .active:
                ReopenSnapshot.setAside()
                GatefoldTelemetry.shared.sendDeferred()
                Task { await app.didBecomeActive() }
            case .inactive:
                // He may be leaving: a move a reflow still owes is kept now, in case that reflow never
                // ends (gatefold#96); the push below waits for it.
                let owed = app.activeReader?.owedPlaceOnLeaving()
                // His last turn, its write still on its way, is written now: iOS may end Gatefold before
                // that write lands (gatefold#301).
                if owed == nil { app.activeReader?.keepTurnNow() }
                if let reader = app.activeReader, let owed {
                    // The page a stalled restore left him is written now, before any wait (gatefold#133).
                    reader.keepShownPageNow(owed)
                    Task {
                        await reader.keepOwedPlace(owed)
                        app.library.flushPushes()
                    }
                }
                // Picture the page while it can still be drawn, for a reopen: tagged with the place
                // being kept, not the one before the move.
                if let reader = app.activeReader, !reader.isWarming {
                    ReopenSnapshot.keep(model: reader, place: owed.flatMap { try? $0.jsonString() } ?? app.library.book(reader.bookID)?.locatorJSON)
                } else {
                    readerLog.notice("reopen: leaving with no reader open (\(app.activeReader == nil ? "none" : "a warm one", privacy: .public))")
                }
                app.library.flushPushes()
            case .background:
                // He left the app: a book still downloading lands Ready, never opened in his absence.
                app.library.leftShelf()
                // Finish sending the place even if the app is suspended mid-request.
                // iOS ends the grace period if the network hangs; whichever comes first ends the task once.
                let finish = BackgroundTaskEnd()
                let task = UIApplication.shared.beginBackgroundTask(withName: "Send reading place") {
                    // iOS ended the time before the send finished: say so at the next launch or return,
                    // since nothing sent now would get out.
                    if finish.task != .invalid {
                        GatefoldTelemetry.shared.captureLater(PlaceReport(direction: .push, result: .failed, reason: .backgroundExpired,
                                                                          trigger: .background))
                    }
                    finish.end()
                }
                finish.task = task
                Task {
                    // The watched folder's places file too: a write still waiting for the page to rest
                    // would otherwise land only if iOS let Gatefold run that long.
                    async let folder: Void = app.folder.writeNow()
                    await app.sendPlaceNow(trigger: .background)
                    await folder
                    finish.end()
                }
            default:
                app.library.flushPushes()
            }
        }
    }
}

/// How long the app took from its process starting to its first frame, in the log for measuring launches.
@MainActor
enum LaunchClock {
    private static var logged = false
    /// When this process started, from the kernel.
    static let processStarted: Date? = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }()

    /// Seconds since the process started, for the log.
    static var sinceLaunch: Double { processStarted.map { Date().timeIntervalSince($0) } ?? -1 }

    /// The first frame is up, opening to the shelf or into a book; `coversDrawn` says whether the shelf's covers are.
    static func firstFrame(opensTo: LaunchHold.Opens, coversDrawn: @escaping @MainActor () -> Bool) {
        guard !logged else { return }
        logged = true
        let seconds = processStarted.map { Date().timeIntervalSince($0) }
        LaunchHoldWatch.firstFrame(toFirstFrameMs: seconds.map { Int(($0 * 1_000).rounded()) }, opensTo: opensTo,
                                   coversDrawn: coversDrawn)
        guard let seconds else { return }
        readerLog.notice("launch: first frame \(seconds, privacy: .public) s after the process started (\(CPUClock.launchText(), privacy: .public))")
    }
}

/// Starts WebKit while the shelf is up (its frameworks, network process and window-side services), so the first book
/// opens on a warm engine instead of paying for its start behind the cover. Its web view is the one Readium keeps for
/// the next navigator's first spread (`EPUBNavigatorViewController.prewarmWebView()`), so that spread loads in a page
/// process already started: one made at the tap launched in about 1.5 s on CI's Duo and handled its first message 3.4
/// to 4.2 s after that, 5.6 to 6.2 s from the tap to the first request (gatefold#1063).
@MainActor
enum WebWarmup {
    /// Held weakly: Readium keeps it until a spread takes it, and that spread's page holds it after.
    private(set) static weak var view: UIView?
    /// A book opening (behind the shelf, or the reader's own at launch) starts WebKit itself, and
    /// sooner; the warm-up would only hold the main thread beside it.
    static var bookIsOpening = false

    /// When the warm-up starts after the first frame.
    enum Start: String {
        /// 600 ms after the first frame.
        case launch
        /// Once the shelf has gone quiet (`ShelfQuiet`): half a second with main under 100 ms, or 2 s on.
        case quiet
        /// Never: the first open starts WebKit.
        case none
    }

    /// Once the shelf is quiet. On CI's iPad, four launches each (gatefold probe run 46571708118), his tap 1.5 s after
    /// the shelf showed had its first chapter asked of the book a median 0.92 s later when the warm-up waited for the
    /// quiet, 1.19 s when it ran 600 ms after the first frame, and 2.33 s with none. Its cost is WebKit's own start on
    /// main, held to a quiet shelf: making the web view (126 to 294 ms there) and its trip into the window (up to
    /// 141 ms), each a piece of the launch's work (`OwnLaunchWork`). Those runs loaded a page in the warm-up; it loads
    /// none now (`start`).
    static var when: Start { LaunchOptions.webWarmup ?? .quiet }

    /// Starts WebKit after the first frame (`when`), unless a book has already begun to or `GatefoldNoWarm` is set. A
    /// launch that opens a book (`bookAsked`: one asked for, or the one he was reading) starts it at once, for that book
    /// (`startForOpen`).
    static func startUnlessABookOpens(bookAsked: Bool) async {
        if LaunchOptions.noWarm { return }
        let when = when
        if bookAsked, when != .none {
            readerLog.notice("launch: web warm-up starts at once, for the book the launch opens")
            startForOpen()
            return
        }
        ScrollIdle.install()
        #if DEBUG
        FocusProbe.installIfAsked()
        #endif
        if LaunchOptions.warmAfterTouch {
            while !ScrollIdle.touched { try? await Task.sleep(for: .milliseconds(50)) }
        }
        if let after = LaunchOptions.warmAfter {
            try? await Task.sleep(for: .seconds(after))
        } else {
            switch when {
            case .none: return
            case .launch: try? await Task.sleep(for: .milliseconds(600))
            case .quiet: await MainQuiet.wait()
            }
        }
        readerLog.notice("launch: web warm-up's turn (\(when.rawValue, privacy: .public)) at \(LaunchClock.sinceLaunch, privacy: .public) s after launch")
        // A unit test took the warm-up over (`forgetForTest`) before the launch's turn came: its runs are the test's.
        if run != 0 {
            readerLog.notice("launch: web warm-up skipped; a test runs it")
            return
        }
        if bookIsOpening {
            readerLog.notice("launch: web warm-up skipped; a book is already opening")
            return
        }
        await start()
    }

    /// In pieces, a frame apart, each its own piece of the launch's work (`OwnLaunchWork`): the web view, the start of
    /// WebKit's network process, and the web view's trip into the window. Whole, with a page loaded, it held main 0.24
    /// to 1.32 s on CI (median 0.51 s, 67 launches). It loads no page: its page process was one no book used (in main
    /// run 46580762257's Duo shard each reader started its own, by RunningBoard's log), and the load held main 137 ms
    /// on a runner short of CPUs there.
    static func start() async {
        guard view == nil else { return }
        await startPieces()
    }

    /// Tests: the warm-up forgets its web view, so it can run again. The run on its way ends there: its pieces still to
    /// come are never made, and its trip out of the window is called off. The host app's own launch warm-up took its
    /// web view out of the window inside a test's run, 500 ms after its trip in, and the test read that piece as its
    /// own (main run 46868503190, LaunchHoldHostTests:99).
    static func forgetForTest() {
        run += 1
        tripOut?.cancel()
        tripOut = nil
        pageIsUp = false
        endPageWaits()
        view?.removeFromSuperview()
        view = nil
        quietBox?.removeFromSuperview()
        quietBox = nil
    }

    /// Probe (`warmQuiet`): the box the web view waits in, in the window.
    private static var quietBox: UIView?

    /// Each run of the warm-up: one forgotten (`forgetForTest`) makes no piece after it.
    private static var run = 0

    private static func startPieces() async {
        let mine = run
        let began = Date()
        defer { readerLog.notice("launch: web warm-up took \(Date().timeIntervalSince(began), privacy: .public) s, a frame between its pieces") }
        let before = MemoryFootprint.appBytes()
        if LaunchOptions.warmPool {
            await ScrollIdle.untilIdle("pool")
            ScrollIdle.piece("pool") { _ = WKProcessPool() }
            await nextFrame()
            if bookIsOpening || run != mine { return }
        }
        await ScrollIdle.untilIdle("web view")
        let web = ScrollIdle.piece("web view") { keep(mine) }
        // Its page process is its own and isn't counted here (CI reads it from the host); this is the app's side.
        readerLog.notice("launch: web warm-up kept a web view for the next book; the app's footprint \(MemoryFootprint.text(MemoryFootprint.appBytes()), privacy: .public), \(MemoryFootprint.text(MemoryFootprint.appBytes() - before), privacy: .public) of it since the web view")
        // A book that began to open meanwhile starts WebKit itself; the rest would only hold main and share the CPU
        // with its first chapter.
        await nextFrame()
        if bookIsOpening || run != mine { return }
        // WebKit's network process, shared by every web view of the default store, the books' too: asked for its
        // records, it starts, off the main thread.
        await ScrollIdle.untilIdle("network")
        ScrollIdle.piece("network") {
            OwnLaunchWork.measure("web warm-up: network") {
                WKWebsiteDataStore.default().fetchDataRecords(ofTypes: [WKWebsiteDataTypeCookies]) { _ in }
            }
        }
        await nextFrame()
        if bookIsOpening || run != mine { return }
        await ScrollIdle.untilIdle("window")
        // A web view's first trip into a window loads WebKit's window-side services (Screen Time's page
        // controller among them) on the main thread; pay that here, not on the first open.
        putInWindow(web, mine)
    }

    /// Makes the web view Readium keeps for the next navigator's first spread, for the run `mine`.
    private static func keep(_ mine: Int) -> UIView {
        made += 1
        let mineMade = made
        pageIsUp = false
        let at = Date()
        let web = OwnLaunchWork.measure("web warm-up: web view") {
            EPUBNavigatorViewController.prewarmWebView { pageUp(mine, mineMade, made: at) }
        }
        view = web
        return web
    }

    /// Web views the warm-up has made (`keep`): only the newest one's page being up counts.
    private static var made = 0

    /// Into the key window, faint and untouchable, until its page is up: out of every window its page process is suspended.
    private static func putInWindow(_ web: UIView, _ mine: Int) {
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        ScrollIdle.piece("window") { OwnLaunchWork.measure("web warm-up: window") {
            web.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            web.alpha = 0.01
            web.isUserInteractionEnabled = false
            ReaderHostController.sealed(web, true)
            if LaunchOptions.warmQuiet {
                // Probe: inside a box the focus system finds nothing in, so its search skips the web view.
                let box = FocusQuietBox(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
                box.isUserInteractionEnabled = false
                box.addSubview(web)
                quietBox = box
                window?.insertSubview(box, at: 0)
            } else {
                window?.insertSubview(web, at: 0)
            }
            if LaunchOptions.warmFocusNow == "inside", let window { UIFocusSystem.focusSystem(for: window)?.updateFocusIfNeeded() }
        } }
        if LaunchOptions.warmFocusNow == "after", let window {
            DispatchQueue.main.async {
                ScrollIdle.piece("focus") { UIFocusSystem.focusSystem(for: window)?.updateFocusIfNeeded() }
            }
        }
        // Then out again once its page is up, and kept: WebKit stays started. Out of every window its page process is
        // suspended, so it stays in until that process is through its start-up (`prewarmWebView(up:)`). Left in the
        // window, its scroll view re-insets in UIKit's animation each time the status bar shows or hides with the
        // reader's controls, and a UI test's taps wait on those animations (one that never stopped held every tap after
        // it 60 s). A book that opened meanwhile took it into its page: it stays there.
        tripOut?.cancel()
        tripOut = Task { @MainActor in
            try? await Task.sleep(for: tripOutAfter)
            await untilThePageIsUp()
            // In the window itself, or in the quiet box in it (`warmQuiet`); a box a book has emptied goes too.
            let holder: UIView? = quietBox ?? window
            if let box = quietBox, web.superview !== box { box.removeFromSuperview(); quietBox = nil }
            guard !Task.isCancelled, run == mine, let window, let holder, web.superview === holder,
                  holder === window || holder.superview === window else { return }
            await ScrollIdle.untilIdle("out")
            guard !Task.isCancelled, run == mine, web.superview === holder else { return }
            ScrollIdle.piece("out") { OwnLaunchWork.measure("web warm-up: out of the window") {
                if holder === window { web.removeFromSuperview() } else { holder.removeFromSuperview(); web.removeFromSuperview(); quietBox = nil }
            } }
        }
    }

    /// Whether the warm-up's web view has said its page is up (`prewarmWebView(up:)`): its page process is through its
    /// start-up, or can't get through it, or a book took the web view first.
    private(set) static var pageIsUp = false
    /// The trip out, waiting for the page (`untilThePageIsUp`).
    private static var pageWaiters: [@MainActor () -> Void] = []

    /// The page of the run `mine` is up: its trip out may go.
    private static func pageUp(_ mine: Int, _ mineMade: Int, made: Date) {
        guard run == mine, mineMade == self.made, !pageIsUp else { return }
        pageIsUp = true
        // Readium says the page is up when it loaded, and also when a book took the web view or it was let go before
        // that. Still loading, it hadn't loaded: the book's first request then waits on the process's start-up and on its
        // first XHTML page's load of QuickLook, as a new web view's does (gatefold#94).
        let loaded = (view as? WKWebView).map { !$0.isLoading } ?? false
        if loaded, let view { loadedFirst.add(view) }
        readerLog.notice("launch: web warm-up's page \(loaded ? "loaded" : "didn't load before a book took its web view or it was let go", privacy: .public), \(Date().timeIntervalSince(made), privacy: .public) s after it was made")
        endPageWaits()
    }

    /// Web views whose warm page loaded before a book took them: their page process is through its start-up and has
    /// loaded QuickLook, which WebKit loads at the first XHTML page in each process, 0.5 to 1.9 s on its main thread on
    /// CI (gatefold#94, #1070).
    private static let loadedFirst = NSHashTable<UIView>.weakObjects()

    /// Whether `web` is a warm-up's web view whose warm page loaded before a book took it.
    static func loadedItsPageFirst(_ web: UIView) -> Bool { loadedFirst.contains(web) }

    private static func endPageWaits() {
        let waiters = pageWaiters
        pageWaiters = []
        for waiter in waiters {
            waiter()
        }
    }

    /// Returns once the page is up, or at once when it is or the caller's task was cancelled. `forgetForTest` ends it too.
    private static func untilThePageIsUp() async {
        if pageIsUp || Task.isCancelled { return }
        await withCheckedContinuation { continuation in pageWaiters.append { continuation.resume() } }
    }

    /// A book opens that no warm reader holds: its first spread should load in a page process that is through its
    /// start-up and has loaded QuickLook, as the warm page's XHTML load does. A new process at the open paid both in the
    /// 5 to 6 s from the open to the first page on CI, QuickLook 0.5 to 1.9 s of it (gatefold#94, probe run
    /// 47703029979). So a web view is kept now when none is, and one the warm-up kept is put in the window if it isn't
    /// up: there is no quiet shelf to wait for, and out of every window its page process is suspended. Not when
    /// `GatefoldNoWarm` or `GatefoldWebWarmup none` measure an open with no warm-up.
    static func startForOpen() {
        if LaunchOptions.noWarm || when == .none { return }
        if EPUBNavigatorViewController.hasWarmWebView {
            // Handed on from the book before (`ReaderHostController.parkHandedOn`), its process is past both already.
            guard !pageIsUp, let web = view, web === EPUBNavigatorViewController.prewarmWebView(), web.window == nil else { return }
            readerLog.notice("open: the web warm-up's web view goes into the window for the open")
            putInWindow(web, run)
            return
        }
        readerLog.notice("open: web warm-up starts for the open at \(LaunchClock.sinceLaunch, privacy: .public) s after launch")
        let web = keep(run)
        OwnLaunchWork.measure("web warm-up: network") {
            WKWebsiteDataStore.default().fetchDataRecords(ofTypes: [WKWebsiteDataTypeCookies]) { _ in }
        }
        putInWindow(web, run)
    }

    /// Whether an open's first spread would wait for the warm page (`untilUpForOpen`): the warm-up's web view is the one
    /// kept and its page isn't up. Not one handed on from the book before, which is past its start-up already.
    static var openWaits: Bool {
        guard !pageIsUp, let web = view, EPUBNavigatorViewController.hasWarmWebView else { return false }
        return web === EPUBNavigatorViewController.prewarmWebView()
    }

    /// Returns once the warm-up's kept web view has its page up, or after `limit`; at once when none of the warm-up's is
    /// kept or its page is up. How long it waited, in milliseconds.
    static func untilUpForOpen(limit: Duration) async -> Int {
        let began = Date()
        guard openWaits else { return 0 }
        final class Once {
            var continuation: CheckedContinuation<Void, Never>?
            func resume() { continuation?.resume(); continuation = nil }
        }
        await withCheckedContinuation { continuation in
            let once = Once()
            once.continuation = continuation
            pageWaiters.append { once.resume() }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.resume()
            }
        }
        return Int(Date().timeIntervalSince(began) * 1000)
    }

    /// Whether the warm-up's newest web view's page loaded before a book took it or it was let go; nil until it is up.
    static var newestLoaded: Bool? {
        guard pageIsUp, let view else { return nil }
        return loadedFirst.contains(view)
    }

    /// The web view's trip out of the window, `tripOutAfter` after its trip in and once its page is up: its run's,
    /// called off when that run is forgotten (`forgetForTest`).
    private static var tripOut: Task<Void, Never>?
    /// How long the web view stays in the window: 500 ms. Tests slow it, to prove they wait on the trip itself.
    static var tripOutAfter: Duration = .milliseconds(500)
    /// Tests: the newest warm-up's trip out of the window (`tripOut`).
    static var tripOutForTest: Task<Void, Never>? { tripOut }

    /// A frame on: what the shelf drew meanwhile is shown before the next piece.
    private static func nextFrame() async {
        try? await Task.sleep(for: .milliseconds(17))
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var covers
    @State private var reader: ReaderModel?
    @State private var openError: String?
    @State private var opening = false
    /// The books most likely to be opened next (Reading Now's first few), already open behind the shelf.
    @State private var warm: [ReaderModel] = []
    /// Reopening at launch: the page as he left it, up from the first frame until the reader is.
    @State private var reopenPicture: ReopenSnapshot.Picture?
    /// The reopen picture as found at launch, set into the window again each time the window changes size under it.
    @State private var reopenFound: ReopenSnapshot.Picture?
    @State private var reopenLooked = false
    /// Reopening, the first frame is his page's picture, not the shelf beneath it: the shelf is built
    /// just after, so the app's own first frame (in the book's paper) replaces iOS's launch screen sooner.
    @State private var shelfShown = false
    /// The shelf's size under a book that won't zoom back onto it: the size it had in view, so turning the iPad under
    /// the book lays out none of it again. Laid out again at the turned window's size, every cover on it (each a
    /// `drawingGroup`) was drawn again into a new texture on main, 255 ms in the turn's first frame on CI's iPad, and
    /// that hold left iOS showing the upright window stretched into the turned screen (probe run 47506898969,
    /// gatefold#1018). Under a book that zooms back onto its cover the shelf takes the window's size at once, so the
    /// close's zoom lands on the cover where the screen shows it.
    @State private var shelfSize = SizeHeldUnderCover()
    /// A book covers the shelf and won't zoom back onto a cover in it: a reopened book, its picture before the reader
    /// is up, or a book opened with its cover out of view.
    private var shelfCovered: Bool {
        if let reader { return !(reader.zoomsFromCover && !reader.reopened) }
        return reopenPicture != nil
    }

    var body: some View {
        ZStack {
            if app.hasOnboarded, let id = app.reopenBookID, !shelfShown {
                // The book's paper until the shelf is built (under the picture, or alone if it has none).
                app.preferences.effective(for: id).resolvedTheme(systemIsDark: colorScheme == .dark).background
                    .ignoresSafeArea()
                    .task {
                        await Task.yield()
                        shelfShown = true
                        readerLog.notice("launch: shelf built behind the reopen picture at \(LaunchClock.sinceLaunch, privacy: .public) s")
                    }
            } else if app.hasOnboarded {
                // The shelf in the window's room, or at the size it had in view while a book covers it (`shelfSize`).
                Color.clear
                    .overlay(alignment: .topLeading) {
                        LibraryView(namespace: covers) { book in open(book) }
                            .equatable()
                            .environment(\.shelfInView, reader == nil && scenePhase == .active)
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                if LaunchOptions.isUITest { app.shelfSizeProbe = "\(Int(size.width))x\(Int(size.height))" }
                            }
                            .frame(width: shelfSize.held?.width, height: shelfSize.held?.height, alignment: .topLeading)
                    }
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { shelfSize.room($0, covered: shelfCovered) }
                    .onChange(of: shelfCovered, initial: true) { _, covered in shelfSize.covered(covered) }
                    .transition(.opacity)
            } else {
                WelcomeView()
                    .transition(.opacity)
            }
        }
        .overlay {
            if let picture = reopenPicture, reader?.reopenPicture != nil || reader == nil {
                ReopenPictureView(image: picture.image, leaf: picture.meta.navigatorFrame, isSpread: picture.meta.columns == 2,
                                  theme: ReaderTheme(rawValue: picture.meta.theme) ?? .vellum, curl: app.reopenCurl) { app.queueReopenTurn(forward: $0) }
                    .onAppear {
                        readerLog.notice("reopen: his page on screen at \(LaunchClock.sinceLaunch, privacy: .public) s after launch (saved \(picture.meta.savedAt.formatted(.iso8601), privacy: .public))")
                    }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            lookForReopenPicture(size: size)
            refitReopenPicture()
        }
        // The status bar's room while the shelf or welcome shows it: slips in the reader keep below it
        // once the reader hides the bar and a Dynamic Island leaves the safe area.
        .onGeometryChange(for: [CGFloat].self) { [$0.safeAreaInsets.top, $0.size.width, $0.size.height] } action: { v in
            ReaderChrome.StatusRoom.note(EdgeInsets(top: v[0], leading: 0, bottom: 0, trailing: 0), size: CGSize(width: v[1], height: v[2]))
        }
        .animation(Motion.open, value: app.hasOnboarded)
        // Under the shelf's own paper: never seen, but laid out and painted like the real page. A
        // background, so its arrival can't resize the shelf's stack (it ignores the safe area).
        .background {
            if reader == nil {
                ZStack { ForEach(warm, id: \.bookID) { WarmPage(model: $0) } }
            }
        }
        // UI tests only: how many books behind the shelf have their page up, of how many (ShelfAccessibilityUITests).
        .overlay(alignment: .topLeading) {
            if LaunchOptions.isUITest, reader == nil {
                Text("warm")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .accessibilityIdentifier("library.warmReady")
                    .accessibilityValue("\(warm.filter(\.pageReady).count) of \(warm.count)")
                    .allowsHitTesting(false)
            }
        }
        // UI tests only: our own work in the 5 s after the first frame, once they are over (`OwnLaunchWork`).
        .overlay(alignment: .topLeading) {
            if LaunchOptions.isUITest, let told = OwnLaunchWork.shared.told {
                Text("own work")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .accessibilityIdentifier("launch.ownWork")
                    .accessibilityValue(told)
                    .allowsHitTesting(false)
            }
        }
        // UI tests only: main's time decoding a JPEG from launch to the 5 s after the first frame, and the covers then
        // on the shelf (`LaunchOptions.launchProfile`).
        .overlay(alignment: .topLeading) {
            if LaunchOptions.isUITest, let decode = OwnLaunchWork.shared.mainDecode {
                Text("main decode")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .accessibilityIdentifier("launch.mainDecode")
                    .accessibilityValue("\(decode)|covers \(app.library.covers.count)")
                    .allowsHitTesting(false)
            }
        }
        #if DEBUG
        .overlay(alignment: .topLeading) { if LaunchOptions.animationCensus { AnimationCensusProbe().frame(width: 1, height: 1) } }
        #endif
        .task(id: warmKeys) { await warmUp() }
        .task {
            if let tour = LaunchOptions.openTour { await openTour(tour) }
        }
        .onChange(of: reader == nil, initial: true) { _, none in app.readerShowing = !none }
        .fullScreenCover(item: $reader) { model in
            ReaderScreen(model: model) { closeReader(model) }
            // Zooms from its cover when the shelf shows it, except when reopening onto his page's picture: a zoom
            // there drew a shrunken second copy of the page over the picture for a few frames. Decided once per
            // reader: switching it when the picture went rebuilt the reader and blanked its page.
            .modifier(ZoomFromCover(enabled: model.zoomsFromCover && !model.reopened, id: model.bookID, namespace: covers))
            // The zoom opens onto the page's own colour, never white or black.
            .presentationBackground(model.preferences.resolvedTheme(systemIsDark: colorScheme == .dark).background)
            // The zoom's swipe-to-dismiss would take edge drags meant for turning back a page.
            .interactiveDismissDisabled()
        }
        .onChange(of: app.library.books.filter(\.isOnDevice).count, initial: true) { _, count in
            let id = app.openBookID
            let book = id.flatMap { app.library.book($0) }
            // Every firing while a book is asked for, with what the open below checks (gatefold#432: a launch's
            // asked-for book never opened, and the logs could not tell a firing that never came from an open that hung).
            if let id {
                readerLog.notice("open: on-device count \(count, privacy: .public); asked \(id, privacy: .public), listed \(book != nil, privacy: .public), on device \(book?.isOnDevice ?? false, privacy: .public), reader \(reader?.bookID ?? "none", privacy: .public), opening \(opening, privacy: .public)")
            }
            if LaunchOptions.missCountOpen { return }
            if reader == nil, !opening, let book, book.isOnDevice {
                open(book)
            }
        }
        // The book asked for before it was here opens as it lands, heard from the library itself: the count above
        // can miss the last landing (gatefold#432). Whichever comes first opens it; the other finds it opening.
        .task {
            for await id in app.library.landings() {
                guard id == app.openBookID, reader == nil, !opening, let book = app.library.book(id) else { continue }
                readerLog.notice("open: \(id, privacy: .public) landed; opening the book asked for")
                open(book)
            }
        }
        // A book he tapped in the Cloud landed while he waited on the shelf: it opens, with no second tap.
        .onChange(of: app.library.openRequest) { _, request in
            guard let request else { return }
            app.library.openRequest = nil
            let (id, handOff) = { let asked = app.asked(request); return (asked.id, asked.handOff) }()
            let book = app.library.book(id)
            let step = AppModel.openStep(id: id, handOff: handOff, known: book != nil, opening: opening, reading: reader?.bookID, sheetUp: ShelfFront.hasSheet)
            readerLog.notice("open: \(id, privacy: .public) asked for (\(handOff ? "handed over" : "landed while he waited", privacy: .public)): \(String(describing: step), privacy: .public)")
            switch step {
            case .open, .replace:
                if let reader { closeReader(reader) }
                let opened = book.map { open($0) } ?? false
                if handOff { app.handOffDone(opened: opened) }
            case .keep: app.handOffDone(opened: true)
            case .note: app.handOffDone(opened: false)
            case .wait, .skip: break
            }
        }
        // A book handed over while another was opening: its turn comes once that one is up.
        .onChange(of: opening) { _, now in
            if !now, let waiting = app.handedOver { app.library.openRequest = waiting.bookID }
        }
        .alert("Couldn't Open Book", isPresented: .constant(openError != nil)) {
            Button("OK") { openError = nil }
        } message: {
            Text(openError ?? "")
        }
    }

    /// The first layout: if a book is being reopened, find its picture for this window and theme.
    private func lookForReopenPicture(size: CGSize) {
        guard !reopenLooked else { return }
        reopenLooked = true
        guard let id = app.reopenBookID else { return }
        // The window's own size, safe area and all, as the picture was taken.
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow ?? ($0 as? UIWindowScene)?.windows.first }.first
        let full = window?.bounds.size ?? size
        let theme = app.preferences.effective(for: id).resolvedTheme(systemIsDark: colorScheme == .dark)
        reopenPicture = ReopenSnapshot.load(book: id, size: full, theme: theme, place: app.library.book(id)?.locatorJSON)
        reopenFound = reopenPicture
        readerLog.notice("reopen: \(id, privacy: .public) at \(Int(full.width), privacy: .public)x\(Int(full.height), privacy: .public), picture \(reopenPicture != nil, privacy: .public), at \(LaunchClock.sinceLaunch, privacy: .public) s after launch")
    }

    /// The window changed size while the reopen picture shows (he turned the iPad as it reopened): the picture stays
    /// his page at its own shape, never stretched (gatefold#970), now with no leaf to lift and faded from when the live
    /// page lifts it (`ReopenSnapshot.refit`). The reader's copy too, once the reader is up over it.
    private func refitReopenPicture() {
        guard let found = reopenFound, let shown = reopenPicture else { return }
        guard reader == nil || reader?.reopenPicture != nil else { reopenFound = nil; return }
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow ?? ($0 as? UIWindowScene)?.windows.first }.first
        guard let full = window?.bounds.size,
              abs(shown.meta.width - full.width) >= 1 || abs(shown.meta.height - full.height) >= 1 else { return }
        let fitted = ReopenSnapshot.refit(found, to: full)
        reopenPicture = fitted
        if let model = reader, model.reopenPicture != nil {
            model.reopenPicture = fitted.image
            model.reopenPageFrame = fitted.meta.pageFrame
            model.reopenLeaf = fitted.meta.navigatorFrame
            model.reopenSpread = fitted.meta.columns == 2
            model.reopenAdapted = fitted.adapted
        }
        readerLog.notice("reopen: the window turned to \(Int(full.width), privacy: .public)x\(Int(full.height), privacy: .public) under the picture; set into it, adapted \(fitted.adapted, privacy: .public)")
    }

    private func closeReader(_ model: ReaderModel) {
        // Stop any landing or settle first, so the place sent below is the last one.
        model.close()
        reopenPicture = nil
        reader = nil
        app.openBookID = nil
        app.activeReader = nil
        Task { await app.sendPlaceNow(trigger: .close) }
    }

    /// Measuring opens without UI automation (which turns on accessibility, and so loads WebKit's
    /// accessibility bundle into every page process): opens each listed book as a tap would, then closes it.
    private func openTour(_ ids: [String]) async {
        try? await Task.sleep(for: .seconds(LaunchOptions.tourDelay))
        for id in ids {
            guard let book = app.library.book(id) else { readerLog.notice("tour: no \(id, privacy: .public)"); continue }
            let asked = Date()
            open(book)
            var ready = false
            for _ in 0..<300 {
                try? await Task.sleep(for: .milliseconds(20))
                if let reader, reader.bookID == id, reader.pageReady { ready = true; break }
            }
            readerLog.notice("tour: \(id, privacy: .public) ready=\(ready, privacy: .public) after \(Date().timeIntervalSince(asked), privacy: .public) s (\(LaunchClock.processStarted.map { asked.timeIntervalSince($0) } ?? -1, privacy: .public) s after launch)")
            try? await Task.sleep(for: .seconds(2))
            if let reader { closeReader(reader) }
            try? await Task.sleep(for: .seconds(LaunchOptions.tourRest))
        }
        readerLog.notice("tour: done")
    }

    /// What to open ahead of a tap: the first book on Reading Now, at its current place.
    /// How many of Reading Now's books wait open behind the shelf. Each new page needs its own WebKit
    /// process, whose start-up is most of an open; a few books ready covers what is likely tapped.
    private static let warmCount = 3
    /// How long a warm open waits, in tenths of a second, for the one before it to show its page.
    private static let warmWait = 600
    private static var tappedSinceLaunch = false
    /// `LaunchOptions.countInsideOpen` has opened the book once more, inside its open.
    private static var countHeardInsideOpen = false

    private var warmKeys: [String] {
        // A book asked for by name (a link, a test's launch) opens first: warming others on the way
        // took the CPU from it (on CI's Duo three warm pages held the asked-for book off for minutes,
        // and the app stopped answering).
        guard app.hasOnboarded, reader == nil, !opening, app.openBookID == nil, !LaunchOptions.noWarm, !LaunchOptions.noWarmReaders else { return [] }
        // The book only: a warm reader keeps its own place (a landing moves it), and closing the
        // reader clears the keys, so the next warm ones open where reading stopped.
        return Array(app.library.readingNow.filter(\.isOnDevice).prefix(Self.warmCount).map(\.id))
    }

    private func warmUp() async {
        let keys = warmKeys
        readerLog.notice("warm: \(keys.joined(separator: ","), privacy: .public)")
        for model in warm where !keys.contains(model.bookID) { model.close() }
        warm.removeAll { !keys.contains($0.bookID) }
        // The most likely book starts as soon as the shelf has its first data; each next one only once
        // the one before has its page, so the first never shares the CPU with the others (three pages
        // loading at once made each take three times as long, and the first tap waited on all three).
        // A warm page isn't forced into view, so the wait has a bound: a minute, since a slow host took
        // 14 to 67 s for one page and the 8 s this was before let three web views load at once (gatefold#113).
        var previous: ReaderModel?
        for id in keys where !warm.contains(where: { $0.bookID == id }) {
            if let previous {
                var waited = 0
                while !previous.pageReady, !previous.isClosed, !Task.isCancelled, waited < Self.warmWait {
                    try? await Task.sleep(for: .milliseconds(100))
                    waited += 1
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled, warmKeys == keys, let book = app.library.book(id), let url = app.library.fileURL(of: book),
                  let publication = try? await BookOpener.shared.open(url), !Task.isCancelled, warmKeys == keys else { return }
            WebWarmup.bookIsOpening = true
            readerLog.notice("warm: opening \(id, privacy: .public) at \(LaunchClock.processStarted.map { Date().timeIntervalSince($0) } ?? -1, privacy: .public) s after launch")
            let model = OwnLaunchWork.measure("warm reader") {
                let model = ReaderModel(book: book, publication: publication, app: app)
                model.warmKey = id
                model.warm()
                return model
            }
            warm.append(model)
            previous = model
        }
    }

    /// The longest an open waits for the warm page after the parse (`WebWarmup.untilUpForOpen`).
    static let warmPageWait: Duration = .seconds(8)

    /// False when the book can't be opened now (another is opening, or its file is gone).
    @discardableResult
    private func open(_ book: LibraryBook) -> Bool {
        guard !opening, let url = app.library.fileURL(of: book) else {
            readerLog.notice("open: \(book.id, privacy: .public) refused (opening \(opening, privacy: .public))")
            return false
        }
        // Taken before anything that can be heard: noting the open can set off the shelf's on-device count, whose
        // handler opens the book asked for, inside this call. It found nothing opening, and the book was parsed twice
        // into two readers (main run 46317221335: the second replaced the first, whose page never came up).
        opening = true
        app.library.noteOpened(book)
        // Tests only: the count's open, heard inside this one.
        if LaunchOptions.countInsideOpen, !Self.countHeardInsideOpen {
            Self.countHeardInsideOpen = true
            readerLog.notice("open: the on-device count heard inside the open, for the test (GatefoldCountInsideOpen)")
            open(book)
        }
        let asked = Date()
        if !Self.tappedSinceLaunch {
            Self.tappedSinceLaunch = true
            let ready = warm.first(where: { $0.bookID == book.id && !$0.isClosed })
            // Release-visible: what the first tap after launch found (`log show --predicate 'subsystem == "bot.ouro.gatefold"'`).
            readerLog.notice("first tap after launch: \(book.id, privacy: .public) at \(LaunchClock.processStarted.map { Date().timeIntervalSince($0) } ?? -1, privacy: .public) s after launch; warm \(ready != nil, privacy: .public), page ready \(ready?.pageReady ?? false, privacy: .public); warm set \(warm.map(\.bookID).joined(separator: ","), privacy: .public)")
        }
        if let ready = warm.first(where: { $0.bookID == book.id }), !ready.isClosed {
            readerLog.notice("open: \(book.id, privacy: .public) from its warm page (page ready \(ready.pageReady, privacy: .public))")
            opening = false
            warm.removeAll { $0 === ready }
            ready.zoomsFromCover = app.zoomsFromCover(book.id)
            reader = ready
            app.activeReader = ready
            app.openBookID = book.id
            ready.activate()
            return true
        }
        WebWarmup.bookIsOpening = true
        // The books waiting open behind the shelf close now (`warmKeys` has none while a book opens), before the open's
        // warm-up: the first of them hands its web view on, its page process through its start-up and QuickLook, and the
        // warm-up then has none to start. Started first, the warm-up took the one kept slot, and a book tapped while
        // others warmed waited 4 to 6 s for a new process's page (main run 47729087291, duo-reviewer-numbers).
        for model in warm { model.close() }
        warm.removeAll()
        // Its page process starts beside the parse, unless one is kept or under way already.
        WebWarmup.startForOpen()
        // A book not open behind the shelf: how long its first chapter takes to be asked of it.
        BookOpener.tapped()
        // Its start and its end, so an open that hangs in the parse is told from one that never began (gatefold#432).
        readerLog.notice("open: \(book.id, privacy: .public) parsing (no warm page); a warm web view \(EPUBNavigatorViewController.hasWarmWebView, privacy: .public)")
        Task {
            defer { opening = false }
            do {
                let publication = try await BookOpener.shared.open(url)
                let parsed = Date()
                readerLog.notice("open: parsed after \(Date().timeIntervalSince(asked), privacy: .public) s")
                // The reader comes up now, over the shelf with its cover; its host is made once the warm page is up, so
                // its first spread's request goes to a page process through its start-up that has loaded QuickLook
                // (`WebWarmup.startForOpen`). Waiting for it before making the reader left the shelf standing still for
                // 3.7 s after the parse (main run 47729087291). The cap is for a process that never comes up: its first
                // spread then takes the web view as it is.
                let hostWaits = !LaunchOptions.openTakesWarmEarly && WebWarmup.openWaits
                let model = ReaderModel(book: book, publication: publication, app: app, hostWaits: hostWaits)
                model.askedAt = asked
                model.parsedAt = parsed
                if book.id == app.reopenBookID {
                    // Reopening: no zoom from the shelf; the reader comes up over his page's picture.
                    app.reopenBookID = nil
                    model.reopenPicture = reopenPicture?.image
                    model.reopenPageFrame = reopenPicture?.meta.pageFrame
                    model.reopenLeaf = reopenPicture?.meta.navigatorFrame
                    model.reopenSpread = reopenPicture?.meta.columns == 2
                    model.reopenAdapted = reopenPicture?.adapted ?? false
                    // A transaction without animation still slid the cover up over the picture: UIKit
                    // presents it, so UIKit's animations are held off until it is up.
                    var still = Transaction()
                    still.disablesAnimations = true
                    UIView.setAnimationsEnabled(false)
                    withTransaction(still) { reader = model }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(100))
                        UIView.setAnimationsEnabled(true)
                    }
                } else {
                    model.zoomsFromCover = app.zoomsFromCover(book.id)
                    reader = model
                }
                model.shownAt = Date()
                app.activeReader = model
                app.openBookID = book.id
                if hostWaits {
                    // Apart from the open: a book closed or tapped meanwhile isn't held off by this wait.
                    Task {
                        let waited = await WebWarmup.untilUpForOpen(limit: Self.warmPageWait)
                        readerLog.notice("open: the host waited \(waited, privacy: .public) ms after the parse for the warm page (loaded \(WebWarmup.newestLoaded.map(String.init) ?? "not yet", privacy: .public)), the reader up meanwhile")
                        model.hostMayLoad()
                    }
                }
            } catch {
                readerLog.notice("open: \(book.id, privacy: .public) failed after \(Date().timeIntervalSince(asked), privacy: .public) s: \(String(describing: type(of: error)), privacy: .public)")
                openError = FriendlyError.message(for: error)
                BookOpener.forgetTap()
            }
        }
        return true
    }
}

extension ReaderModel: Identifiable {
    nonisolated var id: String { bookID }
}

/// Ends a background task exactly once, from the expiration handler or the finished work.
@MainActor
final class BackgroundTaskEnd {
    var task: UIBackgroundTaskIdentifier = .invalid
    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

#if DEBUG
/// Draws the launch screen's mark from the welcome's own closed gatefold, so the hand-off is seamless:
/// `-GatefoldRenderLaunchMark YES` writes LaunchMark.png and LaunchMark-dark.png to the app's tmp.
@MainActor
enum LaunchMarkRenderer {
    static func renderIfAsked() {
        guard UserDefaults.standard.bool(forKey: "GatefoldRenderLaunchMark") else { return }
        for dark in [false, true] {
            let view = GatefoldMark(opened: false)
                .frame(width: GatefoldMark.size.width, height: GatefoldMark.size.height)
                .padding(30)
                .environment(\.colorScheme, dark ? .dark : .light)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 3
            var traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            traits = traits.modifyingTraits { $0.displayScale = 3 }
            traits.performAsCurrent {
                if let data = renderer.uiImage?.pngData() {
                    try? data.write(to: URL.temporaryDirectory.appending(path: dark ? "LaunchMark-dark.png" : "LaunchMark.png"))
                }
            }
        }
    }
}
#endif

/// The reader's zoom from its cover on the shelf, or else the full-screen cover's own rise from the bottom.
private struct ZoomFromCover: ViewModifier {
    let enabled: Bool
    let id: String
    let namespace: Namespace.ID

    @ViewBuilder func body(content: _ViewModifier_Content<Self>) -> some View {
        if enabled {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

#if DEBUG
/// Tests only: `-GatefoldSystemInsets "top,leading,bottom,trailing"` (points) makes the screen report at
/// least these insets, the way a device's own do, through `additionalSafeAreaInsets` on every
/// controller on screen, so the simulator can stand in for a device whose status column or camera
/// sits at a side edge. It stands in for the screen's own insets, never adds to them: the Duo
/// simulator's cover screen already reports its 84 pt status column, and build 14's injector stacked
/// 81 on top, so the shelf reserved 165 pt that no device has.
@MainActor
enum SystemInsetInjector {
    static var asked: UIEdgeInsets? {
        guard let raw = UserDefaults.standard.string(forKey: "GatefoldSystemInsets") else { return nil }
        let v = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard v.count == 4 else { return nil }
        return UIEdgeInsets(top: v[0], left: v[1], bottom: v[2], right: v[3])
    }

    static func runIfAsked() async {
        guard let insets = asked else { return }
        readerLog.notice("insets: injecting system insets \(String(describing: insets), privacy: .public)")
        // Presented screens (the reader, sheets) arrive later: keep every controller on screen covered.
        while !Task.isCancelled {
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                for window in scene.windows {
                    // The screen's own insets: the window's, which no controller's additions reach.
                    let own = window.safeAreaInsets
                    let add = UIEdgeInsets(top: max(0, insets.top - own.top), left: max(0, insets.left - own.left),
                                           bottom: max(0, insets.bottom - own.bottom), right: max(0, insets.right - own.right))
                    var vc = window.rootViewController
                    while let c = vc {
                        if c.additionalSafeAreaInsets != add {
                            c.additionalSafeAreaInsets = add
                        }
                        vc = c.presentedViewController
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}
#endif


/// Probe: when main last ran a turn in UIKit's tracking mode (a scroll's drag, coast or bounce), each of the warm-up's
/// pieces timed on the media clock, and with `LaunchOptions.warmIdle` each piece held until main has been out of
/// tracking that long.
@MainActor
enum ScrollIdle {
    /// UI tests with the frame log on: each tracking span, each piece and each focus hold, a line each, in
    /// `warmup.txt` beside the frame log, on the media clock, for the test to read.
    nonisolated(unsafe) private static var file: FileHandle? = {
        guard LaunchOptions.isUITest, let dir = ProcessInfo.processInfo.environment[FrameLogNames.directoryVariable] else { return nil }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("warmup.txt")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()

    nonisolated static func note(_ line: String) {
        guard let file else { return }
        file.seekToEndOfFile()
        file.write(Data((line + "\n").utf8))
    }

    nonisolated(unsafe) private static var lastTracking = 0.0
    nonisolated(unsafe) private static var trackings = 0
    /// Whether the shelf has been touched (tracked) yet in this launch.
    static var touched: Bool { trackings > 0 }
    nonisolated(unsafe) private static var inTracking = false
    nonisolated(unsafe) private static var entered = 0.0
    private static var observer: CFRunLoopObserver?

    static func install() {
        guard observer == nil else { return }
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.allActivities.rawValue, true, 0) { _, activity in
            let now = CACurrentMediaTime()
            lastTracking = now
            if activity == .entry, !inTracking { inTracking = true; entered = now; trackings += 1 }
            if activity == .exit, inTracking {
                inTracking = false
                readerLog.notice("WARMPROBE tracking \(String(format: "%.3f to %.3f", entered, now), privacy: .public)")
                note(String(format: "track %.3f %.3f", entered, now))
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, CFRunLoopMode(RunLoop.Mode.tracking.rawValue as CFString))
        observer = o
    }

    static func untilIdle(_ name: String) async {
        guard let quiet = LaunchOptions.warmIdle else { return }
        let began = CACurrentMediaTime()
        while RunLoop.main.currentMode == .tracking || CACurrentMediaTime() - lastTracking < quiet {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let waited = CACurrentMediaTime() - began
        readerLog.notice("WARMPROBE \(name, privacy: .public) waited \(String(format: "%.3f", waited), privacy: .public) s for the scroll to rest")
    }

    @discardableResult
    static func piece<T>(_ name: String, _ work: () -> T) -> T {
        let start = CACurrentMediaTime()
        let mode = RunLoop.main.currentMode?.rawValue ?? "?"
        #if DEBUG
        let requestsBefore = FocusProbe.requestCount
        FocusProbe.logUntil = .infinity
        #else
        let requestsBefore = 0
        #endif
        let result = work()
        let end = CACurrentMediaTime()
        #if DEBUG
        let requests = FocusProbe.requestCount - requestsBefore
        // From the window piece on, until the trip out has been gone 0.3 s.
        FocusProbe.logUntil = name == "window" ? .infinity : end + 0.3
        #else
        let requests = 0
        #endif
        note(String(format: "piece %@ %.3f %.3f %d", name.replacingOccurrences(of: " ", with: "_"), start, end, requests))
        readerLog.notice("WARMPROBE piece \(name, privacy: .public) made \(requests, privacy: .public) focus requests")
        readerLog.notice("WARMPROBE piece \(name, privacy: .public) \(String(format: "%.3f to %.3f, %.0f ms", start, end, (end - start) * 1000), privacy: .public) mode \(mode, privacy: .public) last tracking \(String(format: "%.3f", lastTracking), privacy: .public)")
        return result
    }
}

/// Probe: a box in which the focus system finds nothing to focus, so its search for the deepest preferred item skips
/// what it holds (the warm-up's web view while it waits in the window).
final class FocusQuietBox: UIView {
    override var canBecomeFocused: Bool { false }
    override var preferredFocusEnvironments: [any UIFocusEnvironment] { [] }
    override func focusItems(in rect: CGRect) -> [any UIFocusItem] { [] }

    /// A book that takes the web view takes it out of the box; the empty box then leaves the window too.
    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        DispatchQueue.main.async { [weak self] in
            guard let self, subviews.isEmpty, superview != nil else { return }
            removeFromSuperview()
        }
    }
}

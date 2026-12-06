import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// A Contents jump whose chapter never places its page (its spread's load messages lost, as on CI's Duo in main run
/// 46568767335). From the tap the screen is never blank: the veil holds, the loading sign over it from 1 s, until the
/// chapter's words show; a tap on the veil brings up the controls; a jump elsewhere ends the wait. When the reload
/// doesn't bring the chapter either, the last resort shows it at his anchor.
@MainActor @Suite(.serialized) struct LastResortHostTests {
    /// A reader on Pride and Prejudice in a window, its first page loaded and its contents read.
    struct Rig {
        let model: ReaderModel
        let host: ReaderHostController
        let window: UIWindow
        /// Chapter XXXVII: about a fifth of the way into its file, h-9, never on its first page.
        let entry: TOCEntry
        let publication: Publication
    }

    private static let chapterFile = "909196632077550380_1342-h-9.htm.html"

    static func rig(_ name: String) async throws -> Rig {
        let publication = try await HighlightTests.publication()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)"))
        let cloud = CloudBook(fastHash: name, name: "pride-and-prejudice.epub", title: "Pride and Prejudice")
        await app.library.merge([cloud])
        let book = try #require(app.library.book(name))
        let model = ReaderModel(book: book, publication: publication, app: app)
        let host = try #require(model.hostController)
        root.addChild(host)
        host.view.frame = root.view.bounds
        root.view.addSubview(host.view)
        host.didMove(toParent: root)
        // Opened as the reader's view opens it (it reads the contents), its page shown (a jump is veiled only from a
        // shown page) and loaded (Readium answers scripts only then). 2 min on the clock is a hang guard.
        Task { await model.load() }
        let deadline = ContinuousClock.now + .seconds(120)
        var ready = false
        while !ready, ContinuousClock.now < deadline {
            if model.pageReady, !model.toc.isEmpty, case .success = await host.navigator.evaluateJavaScript("1") { ready = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(ready, "the book opened within 2 min: page shown \(model.pageReady), \(model.toc.count) contents entries")
        let entry = try #require(model.toc.first { $0.link.href.contains("pgepubid00295") }, "Chapter XXXVII is in the contents")
        // The open's own start-up can hold main for seconds on CI: the page count makes its counters just after the
        // first page shows, and in probe run 46604330946 neither a 100 ms look nor the sign's ran for 3.4 s after a jump
        // made then. The jump waits for main to answer on time for 1 s, so the tests measure the jump, not the open (that
        // hold is gatefold#832). Most tests count no pages (`noPageCount`): none reads a page number, and the count took
        // 15 to 28 s of each test (main's runs 46676547102, 46657121020 and 46632243878). With it on, the jump also
        // waits for the count to begin. Only a host that counts (`countsPagesForTest`): under `noPageCount` the count
        // never begins, and the wait ran its full 15 s in every test (gatefold#1062; `LaunchOptions.counters` is nil in
        // unit tests, and nil is not 0).
        if host.countsPagesForTest {
            let counting = ContinuousClock.now + .seconds(15)
            while !host.countingForTest, ContinuousClock.now < counting { try await Task.sleep(for: .milliseconds(100)) }
        }
        var onTime = 0
        let quiet = ContinuousClock.now + .seconds(30)
        while onTime < 10, ContinuousClock.now < quiet {
            let asked = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(100))
            onTime = ContinuousClock.now - asked < .milliseconds(150) ? onTime + 1 : 0
        }
        print("LASTRESORT \(name): counting \(host.countingForTest), main on time for \(onTime) looks before the jump")
        return Rig(model: model, host: host, window: window, entry: entry, publication: publication)
    }

    /// Jumps to Chapter XXXVII, its load messages lost, and samples the screen every 100 ms until `done` or `seconds`:
    /// it shows the loading sign, or no veil and a page with words or Readium's spinner. A veil held with no sign, or a
    /// bare page with none, is blank. A blank stretch runs from the last sample that wasn't, or from 1 s after the tap
    /// (a veil needs no sign before then). Returns the longest and whether `done` came.
    /// `skipsBlankLimit`: once the page is bare, the host's deadline clock is skipped past `NeverPlaced.blankLimit`
    /// until the judge calls it, rather than the test sitting out 3 s in which nothing happens. Off where a test watches
    /// that wait itself (the screen through it, a resend within it) or races another clock against it.
    /// `skipsReloadLimit`: for a test whose reload never loads (its load lost too). Once a reload waits on a page whose
    /// web view has loaded its file (the last resort shows that page as it stands), the deadline clock is skipped past the
    /// reader's own `LastResort.reloadLimit`, rather than the test sitting out 30 s in which nothing happens. The wait
    /// still ends at that limit, by the clock the product reads (gatefold#1062).
    private static func jump(_ rig: Rig, until done: () -> Bool, seconds: Int = 90, skipsBlankLimit: Bool = false,
                             skipsReloadLimit: Bool = false) async throws -> (blank: Duration, done: Bool, reloadSkips: Int) {
        rig.host.loseNextChapterLoad = true
        let tapped = ContinuousClock.now
        Task { await rig.model.go(to: rig.entry) }
        return try await watch(rig, from: tapped, until: done, seconds: seconds, skipsBlankLimit: skipsBlankLimit,
                               skipsReloadLimit: skipsReloadLimit)
    }

    /// Samples the screen every 100 ms from a tap at `tapped` until `done` or `seconds`, as `jump` does.
    private static func watch(_ rig: Rig, from tapped: ContinuousClock.Instant, until done: () -> Bool,
                              seconds: Int, skipsBlankLimit: Bool = false,
                              skipsReloadLimit: Bool = false) async throws -> (blank: Duration, done: Bool, reloadSkips: Int) {
        let allowed = tapped + .seconds(1)
        var worst: Duration = .zero, lastFine = tapped, blank = false
        var skippedAt: ContinuousClock.Instant?
        var reloadSkips = 0
        var skippedWait: ContinuousClock.Instant?
        while !done(), ContinuousClock.now - tapped < .seconds(seconds) {
            let now = ContinuousClock.now
            let screen = rig.host.screenForTest
            // Once for each reload's wait: a wait that began after the skip is another reload's.
            if skipsReloadLimit, rig.host.reloadWaitHasItsPageForTest,
               let since = rig.host.reloadWaitForTest, since != skippedWait {
                print("LASTRESORT the reload's page has loaded its file \(now - tapped) after the tap; the clock skips its \(LastResort.reloadLimit)")
                rig.host.deadlines.skip(LastResort.reloadLimit)
                skippedWait = since
                reloadSkips += 1
            }
            // Once a skip every 400 ms, longer than one of the placement watch's looks (250 ms): a skip made before the
            // page's look settled is followed by another once it has (`skipPastBlankLimit`).
            if skipsBlankLimit, rig.host.neverPlacedAt == nil, screen.page == .bare,
               skippedAt.map({ now - $0 >= .milliseconds(400) }) ?? true {
                rig.host.deadlines.skip(NeverPlaced.blankLimit)
                skippedAt = now
            }
            if screen.sign || (!screen.veil && screen.page != .bare) {
                lastFine = now
                blank = false
            } else if now > allowed {
                if !blank { print("LASTRESORT blank at \(now - tapped): veil \(screen.veil), page \(screen.page)") }
                blank = true
                worst = max(worst, now - max(lastFine, allowed))
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return (worst, done(), reloadSkips)
    }

    /// The reload never loaded and gave up at the reader's own limit, by the deadline clock: not before it, and on the
    /// skip, not after a real wait of its own.
    private static func expectReloadGaveUpAtItsLimit(_ host: ReaderHostController, skips: Int) {
        #expect(skips >= 1, "the clock was never skipped past the reload's limit: no reload waited on a page that had loaded its file")
        guard let wait = host.lastReloadWaitForTest else {
            Issue.record("no reload's wait ended")
            return
        }
        print("LASTRESORT the reload's wait: waited \(wait.waited) on the clock, loaded \(wait.loaded), \(skips) skips")
        #expect(!wait.loaded, "the reload's page loaded")
        #expect(wait.waited >= LastResort.reloadLimit, "the reload gave up after \(wait.waited) on the clock, before its limit")
        #expect(wait.waited < LastResort.reloadLimit * 2, "the reload gave up after \(wait.waited) on the clock: it waited out real time, not the skip")
    }

    private static func waitFor(_ seconds: Int, _ done: () -> Bool) async -> Bool {
        for _ in 0..<(seconds * 10) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return done()
    }

    /// `waitFor`, with `refresh` run before each look.
    private static func waitFor(_ seconds: Int, _ done: () -> Bool, refresh: () async -> Void) async -> Bool {
        for _ in 0..<(seconds * 5) {
            await refresh()
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        await refresh()
        return done()
    }

    /// Skips the host's deadline clock past `NeverPlaced.blankLimit` until the judge calls the hidden page (its look
    /// unchanged since before the skip), at most `seconds` of real time. The page is bare when it starts. Returns how long
    /// the verdict took from the later of that and Readium's spinner going, or nil if it never came.
    ///
    /// Readium's spinner can come up after the page first shows bare, and it stays up until Readium's own 2 s timeout,
    /// which no skip of this clock shortens. On CI's Duo (run 46984459749) the verdict came 2.56 s after the first skip,
    /// which fits a spinner that came up as the chapter's request was answered. Its going is a change of the page's look,
    /// so the judge's 3 s start again there: a skip that did nothing leaves the verdict at least `blankLimit` after it
    /// (less one 100 ms look here), and a skip that works brings it within one skip and one of the judge's looks.
    private static func skipPastBlankLimit(_ host: ReaderHostController, seconds: Int = 10) async -> Duration? {
        let started = ContinuousClock.now
        var spinnerUp: ContinuousClock.Instant?, spinnerGone: ContinuousClock.Instant?
        while host.neverPlacedAt == nil, ContinuousClock.now - started < .seconds(seconds) {
            host.deadlines.skip(NeverPlaced.blankLimit)
            // Longer than one of the placement watch's looks (250 ms), so a skip is seen before the next.
            for _ in 0..<4 where host.neverPlacedAt == nil {
                try? await Task.sleep(for: .milliseconds(100))
                switch host.screenForTest.page {
                case .spinner:
                    if spinnerUp == nil { spinnerUp = .now }
                    spinnerGone = nil
                case .bare:
                    if spinnerUp != nil, spinnerGone == nil { spinnerGone = .now }
                case .words:
                    break
                }
            }
        }
        if let spinnerUp {
            print("LASTRESORT Readium's spinner came up \(spinnerUp - started) after the first skip and went \(spinnerGone.map { "\($0 - started)" } ?? "never")")
        }
        let from = max(started, spinnerGone ?? started)
        return host.neverPlacedAt.map { $0 - from }
    }

    private static func file(_ locator: Locator?) -> String {
        locator.map { $0.href.string.split(separator: "/").last.map(String.init) ?? "" } ?? "none"
    }

    /// Where a heading (Chapter XXXVII's unless `id` says another) is on the page in view: its left edge from the
    /// screen's left, and the screen's width. Its place in the page is the page's own (its box plus the page's own
    /// scroll), and the page in view is the scroll view's: the page's script can still see itself where the scroll view
    /// was before a native scroll (run 46990963632), so its box alone isn't where the screen shows it. Left to right.
    private static func anchor(_ id: String = "pgepubid00295", in web: WKWebView) async throws -> (left: Double, width: Double) {
        let rect = try await web.evaluateJavaScript(
            "(function(){var e=document.getElementById('\(id)');if(!e)return null;var r=e.getBoundingClientRect();return [r.left + window.scrollX];})()"
        ) as? [Double]
        let x = try #require(rect?.first, "the page has the heading \(id)")
        let scroll = web.scrollView
        return (x - Double(scroll.contentOffset.x), Double(scroll.bounds.width))
    }

    /// A heading's place on the page in view, or nil while the page has none to read.
    private static func anchorNow(_ id: String, in host: ReaderHostController) async -> (left: Double, width: Double)? {
        guard let web = host.webOnScreenForTest else { return nil }
        return try? await anchor(id, in: web)
    }

    // MARK: Bar 1: never blank

    /// The reload brings the chapter: from the tap until its words show, the veil holds with the loading sign over it
    /// from 1 s, never a bare page with nothing on it.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func fromTheTapUntilTheReloadShowsHisChapterTheScreenIsNeverBlank() async throws {
        let rig = try await Self.rig("never-blank-reload")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let run = try await Self.jump(rig, until: {
            host.reloadedForTest == Self.chapterFile && !host.screenForTest.veil && host.screenForTest.page == .words
        }, seconds: 120)
        #expect(run.done, "the reload brought the chapter and its words showed; reloaded \(host.reloadedForTest ?? "none"), screen \(host.screenForTest)")
        #expect(run.blank <= .seconds(1), "the screen showed no words, no veil with its sign and no loading sign for \(run.blank) after the first second")
        if let web = host.webOnScreenForTest, let at = try? await Self.anchor(in: web) {
            print("LASTRESORT the reload's page: anchor left \(at.left) of \(at.width); \(LastResort.miss(anchorLeft: at.left, pageWidth: at.width)) pages off")
        }
    }

    /// The line between the two recoveries of a jump's chapter: one whose web view loaded but never placed its page
    /// (its spread's load messages lost) also stands still to `StalledLoads`, 3 s after its request. It stays its
    /// placement watch's (`NeverPlaced`, its reload, the last resort), never the fresh page's as the jump's reload,
    /// which is for a chapter still loading (gatefold#931 first gave it this one, and every test here ran out its time).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aJumpsChapterLoadedButNeverPlacedStaysWithItsPlacementWatch() async throws {
        let rig = try await Self.rig("loaded-never-placed-owner")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let before = host.stalledJumpOwnersForTest.count
        let run = try await Self.jump(rig, until: {
            host.reloadedForTest == Self.chapterFile && !host.screenForTest.veil && host.screenForTest.page == .words
        }, seconds: 120)
        let owners = Array(host.stalledJumpOwnersForTest.dropFirst(before))
        try #require(!owners.isEmpty, "premise: the jump's chapter, loaded but never placed, stood still to StalledLoads; reloaded \(host.reloadedForTest ?? "none")")
        #expect(owners == ["watch"], "the stalled chapter went to \(owners), not only its placement watch")
        #expect(run.done, "the placement watch's reload brought the chapter and its words showed; reloaded \(host.reloadedForTest ?? "none"), screen \(host.screenForTest)")
    }

    /// The jump whose chapter never placed is sent once, as reloaded. Its move (Readium's go) is the one that lost its
    /// load messages, so it may never return: the never-placed verdict starts its arrival, and the reload is marked in
    /// the same step as the swap, before the reload's page can report itself or show its words (gatefold#632).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aReloadedJumpIsSentOnceAndSaysItWasReloaded() async throws {
        let rig = try await Self.rig("never-blank-arrival")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let before = host.arrivalReportsForTest.count
        let run = try await Self.jump(rig, until: {
            host.reloadedForTest == Self.chapterFile && !host.screenForTest.veil && host.screenForTest.page == .words
        }, seconds: 120, skipsBlankLimit: true)
        try #require(run.done, "the reload brought the chapter and its words showed; reloaded \(host.reloadedForTest ?? "none")")
        // The watch looks every 50 ms: its report comes within a few looks of the words.
        _ = await Self.waitFor(5) { host.arrivalReportsForTest.count > before }
        let sent = Array(host.arrivalReportsForTest.dropFirst(before))
        #expect(sent.count == 1, "the jump was sent \(sent.count) times: \(sent)")
        #expect(sent.first?.via == .jump)
        #expect(sent.first?.recovered == .reload, "the reloaded jump's arrival didn't say it was reloaded: \(sent)")
        #expect(sent.first?.outcome == .arrived, "\(sent)")
    }

    /// Under the veil over a bare page his tap is answered: the controls come up, so he can go elsewhere, and the veil
    /// holds (with its sign) rather than letting go onto nothing.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aTapOnTheVeilOverABarePageBringsUpTheControls() async throws {
        let rig = try await Self.rig("never-blank-tap")
        defer { rig.host.holdReloadForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.holdReloadForTest = true
        let tapped = ContinuousClock.now
        let run = try await Self.jump(rig, until: {
            ContinuousClock.now - tapped >= .milliseconds(1_500) && host.screenForTest.veil && host.screenForTest.page == .bare
        }, seconds: 30)
        try #require(run.done, "the veil was up over a bare page 1.5 s after the tap; screen \(host.screenForTest)")
        #expect(!rig.model.chromeVisible)
        host.tapForTest(at: CGPoint(x: rig.window.bounds.midX, y: rig.window.bounds.midY))
        try await Task.sleep(for: .seconds(1))
        let screen = host.screenForTest
        print("LASTRESORT a second after his tap on the veil: controls \(rig.model.chromeVisible), \(screen)")
        #expect(rig.model.chromeVisible, "his tap on the veil brought up the controls")
        #expect(screen.sign || (!screen.veil && screen.page != .bare), "a second after his tap the screen was blank: \(screen)")
    }

    /// A jump elsewhere while the veil waits on the chapter: the other chapter shows by its own reload, and the first
    /// chapter's reload, its page loaded and let go as the jump begins, never replaces it. Its own reload takes the one
    /// standby slot, so the old one finds another page there and is never swapped in (`promoteStandby`).
    /// The old reload is let go onto its loaded page as soon as the jump elsewhere begins, so nothing but the fix stops
    /// its swap, however long that jump takes. Let go once the jump had shown, it passed on the bug whenever the jump
    /// was slow enough to be reloaded itself first: probe run 46720832123's took 42.8 s, and its reload took the slot.
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aJumpElsewhereEndsTheWaitByItsOwnReloadInTheOldOnesPlace() async throws {
        let rig = try await Self.rig("never-blank-elsewhere")
        defer { rig.host.holdReloadForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let elsewhere = try #require(rig.model.toc.first { $0.link.href.contains("pgepubid00096") }, "a chapter in h-3")
        let elsewhereFile = "909196632077550380_1342-h-3.htm.html"
        host.holdReloadForTest = true
        let first = try await Self.jump(rig, until: { host.heldReloadLoadedForTest }, seconds: 90, skipsBlankLimit: true)
        try #require(first.done, "Chapter XXXVII's reload, held, loaded its page within 90 s")
        let before = host.jumpsStartedForTest
        Task { await rig.model.go(to: elsewhere) }
        try #require(await Self.waitFor(10) { host.jumpsStartedForTest > before }, "the jump elsewhere began")
        host.holdReloadForTest = false
        let shown = await Self.waitFor(90) {
            Self.file(host.navigator.currentLocation) == elsewhereFile && !host.screenForTest.veil && host.screenForTest.page == .words
        }
        print("LASTRESORT the jump elsewhere: at \(Self.file(host.navigator.currentLocation)), by reload \(host.jumpedByReloadForTest ?? "none"), \(host.screenForTest)")
        #expect(host.reloadedForTest != Self.chapterFile, "the old chapter's reload was swapped in over the jump elsewhere")
        #expect(shown, "the other chapter showed its words with no veil within 90 s")
        #expect(Self.file(host.navigator.currentLocation) == elsewhereFile, "the page is at \(Self.file(host.navigator.currentLocation))")
        #expect(host.screenForTest.page == .words)
    }

    /// A jump elsewhere from the hidden page, whose own reload never loads either (its load lost too): that chapter is
    /// shown at its anchor by the last resort, as a chapter that never placed is, and the screen is never blank
    /// meanwhile. Before, the reload's failure left the hidden page in front with no sign once the veil let go.
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aJumpElsewhereWhoseReloadNeverLoadsIsShownAtItsAnchor() async throws {
        let rig = try await Self.rig("elsewhere-never-loads")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let elsewhere = try #require(rig.model.toc.first { $0.link.href.contains("pgepubid00096") }, "a chapter in h-3")
        let elsewhereFile = "909196632077550380_1342-h-3.htm.html"
        host.chapterLoadsToLose = 2
        let tapped = ContinuousClock.now
        let first = try await Self.jump(rig, until: {
            ContinuousClock.now - tapped >= .milliseconds(1_500) && host.screenForTest.page == .bare
        }, seconds: 30)
        try #require(first.done && host.neverPlacedAt == nil, "Chapter XXXVII's page was hidden, not yet judged, 1.5 s after the tap; screen \(host.screenForTest)")
        let jumped = ContinuousClock.now
        Task { await rig.model.go(to: elsewhere) }
        let run = try await Self.watch(rig, from: jumped, until: {
            host.lastResortShown != nil && host.webOnScreenForTest?.url?.lastPathComponent == elsewhereFile
                && !host.screenForTest.veil && host.screenForTest.page == .words
        }, seconds: 100, skipsReloadLimit: true)
        print("LASTRESORT a jump elsewhere whose reload never loads: shown \(run.done), at \(host.webOnScreenForTest?.url?.lastPathComponent ?? "none"), \(host.screenForTest)")
        #expect(run.done, "the other chapter was shown by the last resort within 100 s of the jump; screen \(host.screenForTest)")
        Self.expectReloadGaveUpAtItsLimit(host, skips: run.reloadSkips)
        #expect(run.blank <= .seconds(1), "the screen showed no words, no veil with its sign and no loading sign for \(run.blank) after the first second")
        // Read once the last resort's own check has run, not the moment it shows the page (`expectHisAnchor`).
        try await Self.expectHisAnchor(host, "a jump elsewhere whose reload never loads", id: "pgepubid00096", file: elsewhereFile)
    }

    /// A newer jump to another chapter in the same file (Chapter XXXIX, in h-9 too) while the first one's reload is on
    /// its way: he lands on the newer one. The first one's reload, its page loaded and let go as he jumps again, is
    /// dropped by its `stillWanted` guard rather than swapped in over his newer jump. Let go onto a loaded page, it
    /// meets that guard at once: let go onto a page still loading, it could run out its 30 s first and pass on the bug.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aNewerJumpInTheSameFileLandsThereNotOnTheOldReload() async throws {
        let rig = try await Self.rig("newer-same-file")
        defer { rig.host.holdReloadForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let next = try #require(rig.model.toc.first { $0.link.href.contains("pgepubid00307") }, "Chapter XXXIX is in the contents")
        host.holdReloadForTest = true
        let first = try await Self.jump(rig, until: { host.heldReloadLoadedForTest }, seconds: 90, skipsBlankLimit: true)
        try #require(first.done, "Chapter XXXVII's reload, held, loaded its page within 90 s")
        let before = host.jumpsStartedForTest
        Task { await rig.model.go(to: next) }
        try #require(await Self.waitFor(10) { host.jumpsStartedForTest > before }, "the jump to Chapter XXXIX began")
        host.holdReloadForTest = false
        var at: (left: Double, width: Double)?
        let shown = await Self.waitFor(90) {
            guard !host.screenForTest.veil, host.screenForTest.page == .words, let at else { return false }
            return at.left >= 0 && at.left < at.width
        } refresh: {
            at = await Self.anchorNow("pgepubid00307", in: host)
        }
        print("LASTRESORT a newer jump in the same file: Chapter XXXIX's heading at \(at.map { "\($0.left) of \($0.width)" } ?? "none"), reloaded \(host.reloadedAnchorForTest ?? "none"), \(host.screenForTest)")
        #expect(host.reloadedAnchorForTest != "pgepubid00295", "Chapter XXXVII's reload was swapped in after he had jumped to Chapter XXXIX")
        #expect(shown, "Chapter XXXIX's heading came into view within 90 s of his jump to it")
    }

    /// A newer jump to a place in the same file with no anchor (a bookmark's, a scrub's: 0.8 into h-9) while the
    /// anchored jump to Chapter XXXVII waits on its reload: he lands at that place, not on Chapter XXXVII. A jump with
    /// no anchor is not the anchored jump's own correction; only the model's correction says it is (`go(correcting:)`).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aNewerJumpToAPlaceInTheSameFileLandsThereNotOnTheAnchoredReload() async throws {
        let rig = try await Self.rig("newer-place-same-file")
        defer { rig.host.holdReloadForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        nonisolated(unsafe) let book = rig.publication
        let link = rig.entry.link
        let located = await book.locate(link)
        let chapter = try #require(located, "Chapter XXXVII's place")
        let place = chapter.copy(locations: { $0.fragments = []; $0.progression = 0.8; $0.totalProgression = nil; $0.position = nil },
                                 text: { $0 = Locator.Text() })
        host.holdReloadForTest = true
        // The never-placed verdict runs on the host's deadline clock (`DeadlineClock`): skipped past its 3 s once the
        // page is bare, the chapter is judged at once, as the reader's would be 3 s on. The other tests skip that wait,
        // in which nothing happens, on the strength of this.
        let bare = try await Self.jump(rig, until: { host.screenForTest.page == .bare }, seconds: 30)
        try #require(bare.done && host.neverPlacedAt == nil, "Chapter XXXVII's page went bare, not yet judged; screen \(host.screenForTest)")
        let judged = await Self.skipPastBlankLimit(host)
        print("LASTRESORT skipped past the blank limit: judged \(judged.map { "\($0)" } ?? "never") after the page went bare or, if later, its spinner went")
        let took = try #require(judged, "the judge called Chapter XXXVII within 10 s of the first skip, its reload held")
        #expect(took < .milliseconds(1_500), "judged \(took) after the page went bare or, if later, its spinner went, its clock skipped past the 3 s limit, not at once")
        let before = host.jumpsStartedForTest
        Task { await rig.model.go(to: place, rememberBack: true) }
        try #require(await Self.waitFor(10) { host.jumpsStartedForTest > before }, "the jump to 0.8 into h-9 began")
        host.holdReloadForTest = false
        let landed = await Self.waitFor(60) {
            guard !host.screenForTest.veil, host.screenForTest.page == .words, let at = host.navigator.currentLocation,
                  Self.file(at) == Self.chapterFile, let p = at.locations.progression else { return false }
            return abs(p - 0.8) < 0.1
        }
        let at = host.navigator.currentLocation
        print("LASTRESORT a newer jump to a place in the same file: at \(Self.file(at)) \(at?.locations.progression ?? -1), reloaded \(host.reloadedAnchorForTest ?? "none"), \(host.screenForTest)")
        #expect(host.reloadedAnchorForTest != "pgepubid00295", "Chapter XXXVII's reload was swapped in after he had jumped to 0.8 into its file")
        #expect(landed, "he landed 0.8 into h-9 within 60 s of his jump there")
    }

    /// A resend of the jump being watched (the model sends a refused jump again every 2 s) leaves its watch be: the judge
    /// still calls the chapter that never placed a few seconds after its page hid, not 3 s after the last send.
    @Test(.timeLimit(.minutes(3)), .noPageCount) func aResendOfTheSameJumpLeavesItsWatchBe() async throws {
        let rig = try await Self.rig("never-placed-resend")
        let resending = Resending()
        defer { resending.on = false; rig.host.holdReloadForTest = false; rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.holdReloadForTest = true
        let link = rig.entry.link
        let tapped = ContinuousClock.now
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            while resending.on, ContinuousClock.now - tapped < .seconds(40) {
                Task { await host.go(to: link) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        let run = try await Self.jump(rig, until: { host.neverPlacedAt != nil }, seconds: 30)
        let after = host.neverPlacedAt.map { $0 - tapped }
        print("LASTRESORT resent every second: judged \(after.map { "\($0)" } ?? "never") after the tap")
        #expect(run.done, "the judge called the chapter within 30 s while its jump was resent every second")
        #expect((after ?? .seconds(99)) < .seconds(15), "the judge called it \(String(describing: after)) after the tap")
    }

    @MainActor private final class Resending { var on = true }

    // MARK: Bar 2: the last resort shows his anchor

    /// The reload fails: the last resort shows the chapter at his anchor, read from the page itself.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func whenTheReloadFailsTheLastResortShowsHisAnchor() async throws {
        let rig = try await Self.rig("last-resort-fails")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.reloadFailsForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        #expect(run.blank <= .seconds(1), "the screen showed no words, no veil with its sign and no loading sign for \(run.blank) after the first second")
        try await Self.expectHisAnchor(host, "the reload failed")
    }

    /// The reload's own page loses its load messages too, so it never loads: after its limit the last resort shows the
    /// chapter at his anchor. (A reload that loads is swapped in; a lost load is the one way this rig makes it fail.)
    @Test(.timeLimit(.minutes(5)), .noPageCount) func whenTheReloadNeverLoadsEitherTheLastResortShowsHisAnchor() async throws {
        let rig = try await Self.rig("last-resort-twice")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.chapterLoadsToLose = 2
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, seconds: 150,
                                      skipsBlankLimit: true, skipsReloadLimit: true)
        try #require(run.done, "the last resort showed the chapter within 150 s and the veil lifted; screen \(host.screenForTest)")
        Self.expectReloadGaveUpAtItsLimit(host, skips: run.reloadSkips)
        #expect(host.reloadedForTest == nil, "the reload never loaded, so it was never swapped in; swapped in \(host.reloadedForTest ?? "none")")
        #expect(run.blank <= .seconds(1), "the screen showed no words, no veil with its sign and no loading sign for \(run.blank) after the first second")
        try await Self.expectHisAnchor(host, "the reload never loaded")
    }

    /// On the last resort's page Readium's navigator may refuse every jump (its go into the chapter never returned), so a
    /// Contents jump to another chapter goes by a reload: that chapter's words show, and he is never stuck in the one.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func fromTheLastResortsPageAJumpToAnotherChapterShowsIt() async throws {
        let rig = try await Self.rig("last-resort-leaves")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let elsewhere = try #require(rig.model.toc.first { $0.link.href.contains("pgepubid00096") }, "a chapter in h-3")
        let elsewhereFile = "909196632077550380_1342-h-3.htm.html"
        host.reloadFailsForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        host.reloadFailsForTest = false
        Task { await rig.model.go(to: elsewhere) }
        let shown = await Self.waitFor(60) {
            Self.file(host.navigator.currentLocation) == elsewhereFile && host.webOnScreenForTest?.url?.lastPathComponent == elsewhereFile
                && !host.screenForTest.veil && host.screenForTest.page == .words
        }
        print("LASTRESORT a jump from its page: at \(Self.file(host.navigator.currentLocation)), by reload \(host.jumpedByReloadForTest ?? "none"), \(host.screenForTest)")
        #expect(shown, "the other chapter's words showed within 60 s of the jump from the last resort's page")
    }

    /// From the last resort's page, a jump to another chapter in its own file (Chapter XXXIX, in h-9 too) goes by a
    /// reload as well: its heading comes into view.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func fromTheLastResortsPageAJumpWithinItsFileShowsThatChapter() async throws {
        let rig = try await Self.rig("last-resort-within")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        let next = try #require(rig.model.toc.first { $0.link.href.contains("pgepubid00307") }, "Chapter XXXIX is in the contents")
        host.reloadFailsForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        host.reloadFailsForTest = false
        Task { await rig.model.go(to: next) }
        var left = -1.0, width = 0.0
        let shown = await Self.waitFor(60) {
            guard !host.screenForTest.veil, host.screenForTest.page == .words else { return false }
            return left >= 0 && left < width
        } refresh: {
            guard let web = host.webOnScreenForTest, let rect = try? await web.evaluateJavaScript(
                "(function(){var e=document.getElementById('pgepubid00307');if(!e)return null;var r=e.getBoundingClientRect();return [r.left, window.innerWidth];})()"
            ) as? [Double], rect.count == 2 else { return }
            left = rect[0]
            width = rect[1]
        }
        print("LASTRESORT a jump within its file: Chapter XXXIX's heading at \(left) of \(width), by reload \(host.jumpedByReloadForTest ?? "none"), \(host.screenForTest)")
        #expect(shown, "Chapter XXXIX's heading came into view within 60 s of the jump from the last resort's page")
    }

    private static func expectHisAnchor(_ host: ReaderHostController, _ why: String, id: String = "pgepubid00295",
                                        file: String = chapterFile) async throws {
        let shown = try #require(host.lastResortShown)
        let web = try #require(host.webOnScreenForTest)
        #expect(Self.file(host.navigator.currentLocation) == file || web.url?.lastPathComponent == file)
        // The check may move the page (a miss is scrolled away until a look agrees), so the anchor is read after it.
        _ = await waitFor(5) { host.lastAnchorMissChecked }
        let at = try await anchor(id, in: web)
        print("LASTRESORT \(why): landed by \(shown.how); anchor left \(at.left) of \(at.width); own check \(host.lastAnchorMiss.map(String.init) ?? "unchecked") pages")
        #expect(at.left >= 0 && at.left < at.width, "his anchor is \(at.left) pt from the page in view, \(at.width) wide")
        #expect(host.lastAnchorMiss == 0, "the landing's own check")
        #expect(host.screenForTest.page == .words)
        // Readium's own scroll lands where it is asked on the hidden, just-loaded page, before the check has anything to
        // move: its scrollToId put his anchor in view, and its scrollToPosition(0.5) landed on the middle page. In run
        // 47655582386 scrollToId answered that it landed, at 0, his anchor 2 pages on (#950).
        if let probe = host.lastScriptProbeForTest {
            _ = await waitFor(2) { host.lastScriptProbeForTest?.frameRan != nil }
            let frame = host.lastScriptProbeForTest?.frameRan.map { $0 ? "drew a frame" : "drew no frame" } ?? "didn't answer"
            print("LASTRESORT \(why): the script landed at \(probe.landed), missing his anchor by \(host.lastLandingMissForTest.map(String.init) ?? "unchecked") pages; the page \(probe.visibility), \(probe.innerWidth ?? -1) wide to its scripts, \(probe.scrollWidth ?? -1) across, \(frame) within 200 ms")
            if shown.how == "its scripts", !host.scriptLandsAtItsHeadForTest {
                #expect(host.lastLandingMissForTest == 0, "Readium's scrollToId landed \(probe.landed), his anchor \(host.lastLandingMissForTest.map(String.init) ?? "unchecked") pages from it")
            }
        }
        // What he saw first: the page as the scroll view showed it the moment it was revealed. Landed by its scripts, the
        // scroll view only follows the script's scroll on WebKit's next update; revealed before it, the page showed its
        // file's head first, two pages short of his anchor (main runs 47534039965 and 47585383103: 956 of 466).
        if shown.how == "its scripts", let revealed = host.lastResortRevealedAtForTest {
            let left = at.left + Double(web.scrollView.contentOffset.x - revealed.x)
            print("LASTRESORT \(why): as revealed, the scroll view at \(revealed.x), anchor left \(left) of \(at.width)")
            #expect(left >= 0 && left < at.width, "revealed with his anchor \(left) pt from the page in view, \(at.width) wide: another page showed first")
        }
    }

    /// With the page's scripts dead too, the native estimate lands within a page of his anchor.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func withItsScriptsDeadTheEstimateLandsWithinAPageOfHisAnchor() async throws {
        let rig = try await Self.rig("last-resort-estimate")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.reloadFailsForTest = true
        host.scriptsDeadForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        let shown = try #require(host.lastResortShown)
        #expect(shown.how == "an estimate")
        #expect(await Self.waitFor(3) { host.lastAnchorMissChecked }, "the landing's check ran")
        let web = try #require(host.webOnScreenForTest)
        let at = try await Self.anchor(in: web)
        let miss = LastResort.miss(anchorLeft: at.left, pageWidth: at.width)
        print("LASTRESORT estimate: anchor left \(at.left) of \(at.width); miss \(miss) pages")
        #expect(abs(miss) <= 1, "the estimate missed his anchor by \(miss) pages")
    }

    /// The page's scripts answer too late to land it (after `LastResort.scriptWait`), so the estimate lands it, up to a
    /// page off; the check that follows does answer, and its miss is scrolled away: his anchor is on screen.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func whenItsScriptsAnswerTooLateToLandItTheCheckPutsHisAnchorOnScreen() async throws {
        let rig = try await Self.rig("last-resort-slow")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.reloadFailsForTest = true
        host.scriptsSlowForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        #expect(host.lastResortShown?.how == "an estimate")
        try await Self.expectHisAnchor(host, "its scripts answered too late to land it")
    }

    /// The page's script says it landed, but at its chapter's head, short of his anchor (#950, run 47644725827: scrollToId
    /// answered with the page at 0, and the page was revealed there, two pages short; only then was the miss scrolled
    /// away). The landing's check moves the page before it is revealed, so the first page he sees has his anchor on it.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func whenItsScriptLandsAtTheChaptersHeadHisAnchorIsOnScreenAsItIsRevealed() async throws {
        let rig = try await Self.rig("last-resort-short")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.reloadFailsForTest = true
        host.scriptLandsAtItsHeadForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        #expect(host.lastResortShown?.how == "its scripts")
        try await Self.expectHisAnchor(host, "its script landed at its chapter's head")
    }

    /// Just after the landing's check scrolls the miss away, the page scrolls itself back to its head and the scroll view
    /// follows, as a late scroll from the page's process did in run 47660625696: its re-measure still said 9 pages off,
    /// and the page was revealed there anyway. The check holds the reveal until a re-measure agrees, scrolling again.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func whenThePageScrollsBackAfterTheCheckHisAnchorIsStillOnScreenAsItIsRevealed() async throws {
        let rig = try await Self.rig("last-resort-scrolls-back")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.reloadFailsForTest = true
        host.scriptLandsAtItsHeadForTest = true
        host.pageScrollsBackAfterTheCheckForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        #expect(!host.pageScrollsBackAfterTheCheckForTest, "the page scrolled itself back after the check's move")
        #expect(host.lastResortShown?.how == "its scripts")
        try await Self.expectHisAnchor(host, "the page scrolled back after the check")
        #expect(host.lastCheckMovesForTest == 2, "the check moved the page, the page went back, and the check moved it again")
    }

    /// Just before the last resort's script lands, its scroll view is moved two pages on natively, and the page is asked
    /// at once, before it can have heard of the move (#1097). Readium's scroll adds his anchor's box to the page's own
    /// scroll; read from a page that hadn't heard, the two can be from different places. The page lands only once it has
    /// heard where its scroll view is, and his anchor is on screen as revealed.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func whenTheScrollViewMovesUnheardBeforeTheScriptHisAnchorIsOnScreenAsItIsRevealed() async throws {
        let rig = try await Self.rig("last-resort-unheard-move")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        host.reloadFailsForTest = true
        host.scrollViewMovesUnheardForTest = true
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        #expect(!host.scrollViewMovesUnheardForTest, "the scroll view was moved before the script")
        #expect(host.lastResortShown?.how == "its scripts")
        try await Self.expectHisAnchor(host, "the scroll view moved unheard before the script")
    }

    /// A page whose stylesheets come only after the last resort's script has landed is laid out again when they do, and
    /// his anchor moves with it: in run 47676665399 the check found it on screen, and as the page was revealed it was 2
    /// pages on. The chapter's stylesheets are held until the page begins its wait for its layout to settle, or, with no
    /// such wait, until the page is revealed; his anchor must be on screen as revealed, read once the page is laid out
    /// from them.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageWhoseStylesheetsComeLateIsRevealedWithHisAnchorOnScreen() async throws {
        let rig = try await Self.rig("last-resort-late-stylesheets")
        defer {
            rig.host.layoutSettleBeganForTest = nil
            rig.host.revealedForTest = nil
            BookOpener.releaseStylesheets()
            rig.model.close()
            rig.window.isHidden = true
        }
        let host = rig.host
        host.reloadFailsForTest = true
        var releasedAt = "never"
        host.layoutSettleBeganForTest = { releasedAt = "its layout's wait"; BookOpener.releaseStylesheets() }
        host.revealedForTest = { if releasedAt == "never" { releasedAt = "its reveal" }; BookOpener.releaseStylesheets() }
        BookOpener.holdStylesheets()
        let run = try await Self.jump(rig, until: { host.lastResortShown != nil && !host.screenForTest.veil }, skipsBlankLimit: true)
        try #require(run.done, "the last resort showed the chapter within 90 s and the veil lifted; screen \(host.screenForTest)")
        let held = BookOpener.stylesheetsHeld
        print("LASTRESORT late stylesheets: \(held) held, released at \(releasedAt)")
        try #require(held > 0, "the chapter's stylesheets were asked for while held")
        #expect(host.lastResortShown?.how == "its scripts")
        #expect(releasedAt == "its layout's wait", "the page waited for its layout before its landing")
        #expect(host.lastLayoutSettleForTest?.settled == true, "its layout settled on its stylesheets' load: \(host.lastLayoutSettleForTest.map { "\($0)" } ?? "no answer")")
        // Read once the page is laid out from its stylesheets.
        let web = try #require(host.webOnScreenForTest)
        let reply = try? await web.callAsyncJavaScript(ReaderJS.layoutSettled, arguments: ["ms": 5_000], contentWorld: .page)
        let settled = ReaderJS.settleAnswer(reply)
        print("LASTRESORT late stylesheets: the page's layout \(settled.map { "\($0)" } ?? "didn't answer") before the anchor is read")
        #expect(settled?.settled == true, "the page's stylesheets came: \(settled.map { "\($0)" } ?? "no answer")")
        _ = await Self.waitFor(3) { host.loadProbeForTest != nil }
        print("LASTRESORT late stylesheets: the load probe saw \(host.loadProbeForTest ?? "nothing")")
        try await Self.expectHisAnchor(host, "the page's stylesheets came late")
    }

    // MARK: A page that is only a picture

    /// A page that is only a picture (the book's cover, wrap0000: an image and no text) is a page, not a blank: it shows
    /// no loading sign and no veil, its chapter is never judged unplaced, and it is never reloaded or shown by the last
    /// resort. It is the first page a book opens on (FirstTurnUITests' Moby-Dick opened on its drawn cover, probe run
    /// 46609675351), and the page a jump to the book's start lands on.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageThatIsOnlyAPictureIsAPageNotABlank() async throws {
        let rig = try await Self.rig("picture-page")
        defer { rig.model.close(); rig.window.isHidden = true }
        let host = rig.host
        try #require(Self.file(host.navigator.currentLocation) == "wrap0000.html", "the book opened on its cover")
        try await Self.expectAPage(host, "opened on its cover")
        // To Chapter XXXVII, its load kept, and back to the cover: a jump that lands on the picture.
        Task { await rig.model.go(to: rig.entry) }
        try #require(await Self.waitFor(60) {
            Self.file(host.navigator.currentLocation) == Self.chapterFile && !host.screenForTest.veil && host.screenForTest.page == .words
        }, "Chapter XXXVII shown within 60 s")
        nonisolated(unsafe) let book = rig.publication
        let coverLink = try #require(book.readingOrder.first)
        let located = await book.locate(coverLink)
        let cover = try #require(located, "the cover's place")
        Task { await rig.model.go(to: cover, rememberBack: true) }
        try #require(await Self.waitFor(60) {
            // Its sign gone too: the jump's sign is taken down at the sign watch's next look, up to 100 ms after the
            // words show, and a first look in that gap read words under the sign (run 46641415028). A sign that stays
            // or comes back is still caught over the 5 s that follow.
            Self.file(host.navigator.currentLocation) == "wrap0000.html" && !host.screenForTest.veil && !host.screenForTest.sign
                && host.screenForTest.page == .words
        }, "the cover shown within 60 s of the jump back; screen \(host.screenForTest)")
        try await Self.expectAPage(host, "jumped back to its cover")
    }

    /// Past the never-placed judge's 3 s and the bare page's 1 s to its sign: the page shows, with no sign and no veil,
    /// and nothing judged, reloaded or shown by the last resort.
    /// The judge's 3 s is skipped on the host's deadline clock (`DeadlineClock`), at the start and again a second on,
    /// so a look first seen after the first skip has its 3 s passed too; the 1 s to the sign is real, and watched for 2.
    private static func expectAPage(_ host: ReaderHostController, _ what: String) async throws {
        let started = ContinuousClock.now
        let until = started + .seconds(2)
        var looks = 0, wrong: [String] = [], skips = 0
        while ContinuousClock.now < until {
            if skips < 2, ContinuousClock.now - started >= .seconds(skips) {
                host.deadlines.skip(NeverPlaced.blankLimit)
                skips += 1
            }
            let screen = host.screenForTest
            if screen.page != .words || screen.sign || screen.veil { wrong.append("\(screen)") }
            looks += 1
            try await Task.sleep(for: .milliseconds(100))
        }
        print("LASTRESORT a picture page, \(what): \(looks) looks, \(wrong.count) not a plain page; judged \(host.neverPlacedAt != nil), reloaded \(host.reloadedForTest ?? "none"), last resort \(host.lastResortShown?.how ?? "none")")
        #expect(wrong.isEmpty, "\(what): \(wrong.count) of \(looks) looks showed a sign, a veil or no page: \(wrong.prefix(3))")
        #expect(host.neverPlacedAt == nil, "\(what): the picture page was judged never placed")
        #expect(host.reloadedForTest == nil, "\(what): the picture page was reloaded")
        #expect(host.lastResortShown == nil, "\(what): the last resort showed the picture page")
    }
}

/// No page count behind the page while a test runs (`ReaderHostController.countersInTests` 0): a test that reads no
/// page number doesn't wait out a count it never looks at. Scoped to the test's own task, so the suites running
/// alongside count as the app does (gatefold#989).
struct NoPageCount: TestTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await ReaderHostController.$countersInTests.withValue(0) { try await function() }
    }
}

extension Trait where Self == NoPageCount {
    /// See `NoPageCount`.
    static var noPageCount: Self { Self() }
}

import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit
@testable import Gatefold

/// A Contents jump whose chapter never places its page (its spread's load messages lost, as on CI's Duo in main run
/// 46568767335). The last resort shows his anchor at once, the screen is never blank with no words or loading sign,
/// his turns move the page natively until the reload is swapped in, and the swap keeps the page he turned to.
@MainActor @Suite(.serialized) struct LastResortHostTests {
    /// A reader on Pride and Prejudice in a window, its first page loaded and its contents read.
    private struct Rig {
        let model: ReaderModel
        let host: ReaderHostController
        let window: UIWindow
        /// Chapter XXXVII: about a fifth of the way into its file, h-9, never on its first page.
        let entry: TOCEntry
    }

    private static func rig(_ name: String) async throws -> Rig {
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
        // Its page loaded (Readium answers scripts only then) and its contents read.
        var ready = false
        for _ in 0..<600 where !ready {
            if case .success = await host.navigator.evaluateJavaScript("1"), !model.toc.isEmpty { ready = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(ready, "the book opened and read its contents within 60 s")
        let entry = try #require(model.toc.first { $0.link.href.contains("pgepubid00295") }, "Chapter XXXVII is in the contents")
        return Rig(model: model, host: host, window: window, entry: entry)
    }

    /// Jumps to Chapter XXXVII, its load messages lost and its reload held, and waits for the last resort, sampling
    /// the screen every 100 ms from the tap: past 1 s, it shows the loading sign or a page with words or Readium's
    /// spinner and no veil. Returns the longest stretch that showed neither.
    private static func jumpUntilTheLastResort(_ rig: Rig) async throws -> Duration {
        rig.host.loseNextChapterLoad = true
        rig.host.holdReloadForTest = true
        let tapped = ContinuousClock.now
        Task { await rig.model.go(to: rig.entry) }
        var worst: Duration = .zero, since: ContinuousClock.Instant?
        while rig.host.lastResortShown == nil, ContinuousClock.now - tapped < .seconds(90) {
            let now = ContinuousClock.now
            let screen = rig.host.screenForTest
            let fine = screen.sign || (!screen.veil && screen.page != .bare)
            if now - tapped >= .milliseconds(1_200), !fine {
                let start = since ?? now
                since = start
                worst = max(worst, now - start)
            } else {
                since = nil
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try #require(rig.host.lastResortShown != nil, "the last resort never showed the chapter within 90 s")
        return worst
    }

    private static func waitFor(_ seconds: Int, _ done: () -> Bool) async -> Bool {
        for _ in 0..<(seconds * 10) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return done()
    }

    private static func file(_ locator: Locator?) -> String {
        locator.map { $0.href.string.split(separator: "/").last.map(String.init) ?? "" } ?? "none"
    }

    /// A swipe made by hand: its state, travel and speed set by the test.
    private final class Swipe: UIPanGestureRecognizer {
        var travel: CGFloat = 0, speed: CGFloat = 0
        /// Its own state, past UIKit's checks on how a recognizer's state may change.
        private var told: UIGestureRecognizer.State = .possible
        override var state: UIGestureRecognizer.State {
            get { told }
            set { told = newValue }
        }
        init(_ state: UIGestureRecognizer.State, travel: CGFloat = 0, speed: CGFloat = 0) {
            super.init(target: nil, action: nil)
            self.travel = travel
            self.speed = speed
            told = state
        }
        override func translation(in view: UIView?) -> CGPoint { CGPoint(x: travel, y: 0) }
        override func velocity(in view: UIView?) -> CGPoint { CGPoint(x: speed, y: 0) }
        override func location(in view: UIView?) -> CGPoint { CGPoint(x: 300 + travel, y: 300) }
    }


    @Test(.timeLimit(.minutes(4))) func theLastResortShowsHisAnchorAtOnceAndTurnsNatively() async throws {
        let rig = try await Self.rig("last-resort-anchor")
        defer { rig.model.close(); rig.window.isHidden = true }
        let blank = try await Self.jumpUntilTheLastResort(rig)
        #expect(blank == .zero, "the screen showed no words and no loading sign for \(blank) after the first second")
        let shown = try #require(rig.host.lastResortShown)
        let verdict = try #require(rig.host.neverPlacedAt, "the judge called the chapter")
        #expect(shown.at - verdict < .seconds(1), "the last resort came \(shown.at - verdict) after the verdict, not at once")

        // His anchor is on the page in view, read from the page itself.
        #expect(await Self.waitFor(3) { rig.host.lastAnchorMissChecked }, "the landing's check ran")
        let web = try #require(rig.host.lastResortWebForTest)
        let rect = try await web.evaluateJavaScript(
            "(function(){var e=document.getElementById('pgepubid00295');if(!e)return null;var r=e.getBoundingClientRect();return [r.left, window.innerWidth];})()"
        ) as? [Double]
        let pair = try #require(rect, "the page has Chapter XXXVII's heading")
        print("LASTRESORT landed by \(shown.how); anchor left \(pair[0]) of \(pair[1]); miss \(rig.host.lastAnchorMiss.map(String.init) ?? "unchecked") pages")
        #expect(pair[0] >= 0 && pair[0] < pair[1], "the anchor is \(pair[0]) pt from the page in view, \(pair[1]) wide")
        #expect(rig.host.lastAnchorMiss == 0, "the landing's own check")

        // His turns move the page natively, a page at a time.
        let width = web.scrollView.bounds.width
        let x0 = web.scrollView.contentOffset.x
        #expect(rig.host.turn(forward: true))
        #expect(await Self.waitFor(3) { abs(web.scrollView.contentOffset.x - (x0 + width)) < 1 }, "a forward turn moved the page a page on")
        #expect(rig.host.turn(forward: false))
        #expect(await Self.waitFor(3) { abs(web.scrollView.contentOffset.x - x0) < 1 }, "a back turn moved it back")

        // On the chapter's last page, a forward turn goes on to the next chapter.
        let pages = (web.scrollView.contentSize.width / width).rounded()
        web.scrollView.setContentOffset(CGPoint(x: (pages - 1) * width, y: 0), animated: false)
        #expect(rig.host.turn(forward: true))
        #expect(rig.host.lastResortNeighbour == "909196632077550380_1342-h-10.htm.html", "on to the next chapter")
        #expect(await Self.waitFor(60) { Self.file(rig.host.navigator.currentLocation) == "909196632077550380_1342-h-10.htm.html" },
                "the next chapter came up; the page is at \(Self.file(rig.host.navigator.currentLocation))")
    }

    /// When the page's scripts are dead too, the last resort lands by the estimate (his anchor's share of the chapter's
    /// text) and can't check itself: its miss is "unchecked". Read here from the page, it is within a page of his anchor.
    @Test(.timeLimit(.minutes(4))) func withItsScriptsDeadTheEstimateLandsWithinAPageOfHisAnchor() async throws {
        let rig = try await Self.rig("last-resort-estimate")
        defer { rig.model.close(); rig.window.isHidden = true }
        rig.host.scriptsDeadForTest = true
        let blank = try await Self.jumpUntilTheLastResort(rig)
        #expect(blank == .zero, "the screen showed no words and no loading sign for \(blank) after the first second")
        let shown = try #require(rig.host.lastResortShown)
        #expect(shown.how == "an estimate")
        #expect(await Self.waitFor(3) { rig.host.lastAnchorMissChecked }, "the landing's check ran")
        #expect(rig.host.lastAnchorMiss == nil, "with its scripts dead the landing can't check itself")
        let web = try #require(rig.host.lastResortWebForTest)
        let rect = try await web.evaluateJavaScript(
            "(function(){var e=document.getElementById('pgepubid00295');if(!e)return null;var r=e.getBoundingClientRect();return [r.left, window.innerWidth];})()"
        ) as? [Double]
        let pair = try #require(rect, "the page has Chapter XXXVII's heading")
        let miss = LastResort.miss(anchorLeft: pair[0], pageWidth: pair[1])
        print("LASTRESORT estimate: anchor left \(pair[0]) of \(pair[1]); miss \(miss) pages")
        #expect(abs(miss) <= 1, "the estimate missed his anchor by \(miss) pages")
    }

    @Test(.timeLimit(.minutes(4))) func aBackTurnOnTheChaptersFirstPageGoesToTheChapterBefore() async throws {
        let rig = try await Self.rig("last-resort-back")
        defer { rig.model.close(); rig.window.isHidden = true }
        _ = try await Self.jumpUntilTheLastResort(rig)
        let web = try #require(rig.host.lastResortWebForTest)
        web.scrollView.setContentOffset(.zero, animated: false)
        #expect(rig.host.turn(forward: false))
        #expect(rig.host.lastResortNeighbour == "909196632077550380_1342-h-8.htm.html", "back to the chapter before")
        #expect(await Self.waitFor(60) { Self.file(rig.host.navigator.currentLocation) == "909196632077550380_1342-h-8.htm.html" },
                "the chapter before came up; the page is at \(Self.file(rig.host.navigator.currentLocation))")
        let end = rig.host.navigator.currentLocation?.locations.progression ?? 0
        #expect(end > 0.8, "at its end, not its start (\(end))")
    }

    @Test(.timeLimit(.minutes(4))) func theReloadIsSwappedInAtThePageHeTurnedTo() async throws {
        let rig = try await Self.rig("last-resort-swap")
        defer { rig.model.close(); rig.window.isHidden = true }
        _ = try await Self.jumpUntilTheLastResort(rig)
        let web = try #require(rig.host.lastResortWebForTest)
        let width = web.scrollView.bounds.width
        let x0 = web.scrollView.contentOffset.x
        rig.host.turn(forward: true)
        #expect(await Self.waitFor(3) { abs(web.scrollView.contentOffset.x - (x0 + width)) < 1 })
        rig.host.turn(forward: true)
        #expect(await Self.waitFor(3) { abs(web.scrollView.contentOffset.x - (x0 + 2 * width)) < 1 })
        let content = web.scrollView.contentSize.width
        let his = LastResort.progression(x: x0 + 2 * width, contentWidth: content)
        let old = rig.host.navigator
        rig.host.holdReloadForTest = false
        #expect(await Self.waitFor(60) { rig.host.navigator !== old }, "the reload was swapped in")
        let place = rig.host.navigator.currentLocation
        #expect(Self.file(place) == "909196632077550380_1342-h-9.htm.html")
        let at = place?.locations.progression ?? -1
        #expect(abs(at - his) < width / content, "swapped in at \(at), not the page he turned to (\(his))")
    }

    /// A swipe that begins while the last resort's page is off screen is left to the usual turn, not taken and dropped;
    /// that look ends nothing, and once the page is back in view a swipe turns it natively, a page on.
    @Test(.timeLimit(.minutes(4))) func theLastResortTakesASwipeOnlyWhenItCanTurnIt() async throws {
        let rig = try await Self.rig("last-resort-swipe")
        defer { rig.model.close(); rig.window.isHidden = true }
        _ = try await Self.jumpUntilTheLastResort(rig)
        let web = try #require(rig.host.lastResortWebForTest)
        web.isHidden = true
        rig.host.handlePan(Swipe(.began, speed: -900))
        #expect(!rig.host.panTakenByLastResortForTest, "a swipe was taken for a page off screen, which it can't turn")
        rig.host.handlePan(Swipe(.cancelled))
        web.isHidden = false
        #expect(rig.host.lastResortWebForTest === web, "a look that found its page off screen ended the last resort")
        let width = web.scrollView.bounds.width
        let x0 = web.scrollView.contentOffset.x
        rig.host.handlePan(Swipe(.began, speed: -900))
        #expect(rig.host.panTakenByLastResortForTest)
        rig.host.handlePan(Swipe(.ended, travel: -width / 2, speed: -900))
        #expect(await Self.waitFor(3) { abs(web.scrollView.contentOffset.x - (x0 + width)) < 1 }, "the swipe turned the page a page on")
    }

    /// Once the reload is swapped in, the last resort is done: its page is let go, the reload's page is watched, and a
    /// swipe is the usual turn's again.
    @Test(.timeLimit(.minutes(4))) func onceTheReloadIsSwappedInSwipesAreTheUsualTurnsAgain() async throws {
        let rig = try await Self.rig("last-resort-swap-swipe")
        defer { rig.model.close(); rig.window.isHidden = true }
        _ = try await Self.jumpUntilTheLastResort(rig)
        let old = rig.host.navigator
        rig.host.holdReloadForTest = false
        #expect(await Self.waitFor(60) { rig.host.navigator !== old }, "the reload was swapped in")
        #expect(await Self.waitFor(3) { rig.host.lastResortReloaded == "909196632077550380_1342-h-9.htm.html" },
                "the reload's swap was never finished (\(rig.host.lastResortReloaded ?? "nothing") reloaded)")
        #expect(rig.host.lastResortWebForTest == nil, "the last resort still holds the old page")
        rig.host.handlePan(Swipe(.began, speed: -900))
        #expect(!rig.host.panTakenByLastResortForTest, "a swipe went to the last resort's old page")
        rig.host.handlePan(Swipe(.cancelled))
    }

    /// The Contents trip still under way sends the page to his place again (`JumpLanding.resendEvery`), by its link and
    /// by the place it locates: the reload goes on and is swapped in.
    @Test(.timeLimit(.minutes(4))) func theContentsTripsOwnSendsKeepTheReload() async throws {
        let rig = try await Self.rig("last-resort-resend")
        defer { rig.model.close(); rig.window.isHidden = true }
        _ = try await Self.jumpUntilTheLastResort(rig)
        let old = rig.host.navigator
        let target = try #require(await rig.model.publication.locate(rig.entry.link))
        let jumps = rig.host.jumpsSeenForTest
        Task { await rig.host.resend(to: rig.entry.link) }
        Task { await rig.host.resend(to: target) }
        #expect(await Self.waitFor(5) { rig.host.jumpsSeenForTest == jumps + 2 }, "both sends reached the page")
        rig.host.holdReloadForTest = false
        #expect(await Self.waitFor(60) { rig.host.navigator !== old }, "the reload was dropped by the trip's own sends")
        #expect(await Self.waitFor(3) { rig.host.lastResortReloaded == "909196632077550380_1342-h-9.htm.html" })
        #expect(rig.host.lastResortWebForTest == nil)
    }

    /// His newer place in the chapter the last resort shows (a search hit, a bookmark: one send, no trip after it): the
    /// page shown moves there, and the reload is swapped in there, not at the place he first jumped to.
    @Test(.timeLimit(.minutes(4))) func hisNewerPlaceInTheChapterIsWhereTheReloadLands() async throws {
        let rig = try await Self.rig("last-resort-newer-place")
        defer { rig.model.close(); rig.window.isHidden = true }
        _ = try await Self.jumpUntilTheLastResort(rig)
        let web = try #require(rig.host.lastResortWebForTest)
        let target = try #require(await rig.model.publication.locate(rig.entry.link))
        let newer = target.copy(locations: { $0 = Locator.Locations(progression: 0.8) }, text: { $0 = Locator.Text() })
        Task { await rig.model.go(to: newer, rememberBack: true) }
        let scroll = web.scrollView
        let width = scroll.bounds.width
        #expect(await Self.waitFor(5) {
            abs(LastResort.progression(x: scroll.contentOffset.x + width / 2, contentWidth: scroll.contentSize.width) - 0.8) < width / scroll.contentSize.width
        }, "the page shown never moved to his newer place")
        let old = rig.host.navigator
        rig.host.holdReloadForTest = false
        #expect(await Self.waitFor(60) { rig.host.navigator !== old }, "the reload was swapped in")
        let content = web.scrollView.contentSize.width
        #expect(await Self.waitFor(5) { abs((rig.host.navigator.currentLocation?.locations.progression ?? -1) - 0.8) < width / content },
                "the reload landed at \(rig.host.navigator.currentLocation?.locations.progression ?? -1), not his newer place 0.8")
        #expect(Self.file(rig.host.navigator.currentLocation) == "909196632077550380_1342-h-9.htm.html")
    }

    /// His newer place in the chapter is in view by the time his send returns, so the veil over it lifts onto it, even
    /// when the page's scripts are dead and it moves by the estimate.
    @Test(.timeLimit(.minutes(4))) func hisNewerPlaceIsInViewWhenHisSendReturns() async throws {
        let rig = try await Self.rig("last-resort-move-awaited")
        defer { rig.model.close(); rig.window.isHidden = true }
        rig.host.scriptsDeadForTest = true
        _ = try await Self.jumpUntilTheLastResort(rig)
        let web = try #require(rig.host.lastResortWebForTest)
        let target = try #require(await rig.model.publication.locate(rig.entry.link))
        let newer = target.copy(locations: { $0 = Locator.Locations(progression: 0.8) }, text: { $0 = Locator.Text() })
        let scroll = web.scrollView
        let width = scroll.bounds.width
        #expect(await rig.host.go(to: newer))
        let at = LastResort.progression(x: scroll.contentOffset.x + width / 2, contentWidth: scroll.contentSize.width)
        #expect(abs(at - 0.8) < width / scroll.contentSize.width, "his send returned with the page at \(at), not his newer place 0.8")
    }

    /// His turn while the page is still on its way to his newer place: his turn is the newer place, and the move
    /// doesn't land over it afterwards.
    @Test(.timeLimit(.minutes(4))) func hisTurnDuringAMoveStands() async throws {
        let rig = try await Self.rig("last-resort-turn-in-move")
        defer { rig.model.close(); rig.window.isHidden = true }
        rig.host.scriptsDeadForTest = true
        _ = try await Self.jumpUntilTheLastResort(rig)
        let web = try #require(rig.host.lastResortWebForTest)
        let target = try #require(await rig.model.publication.locate(rig.entry.link))
        let newer = target.copy(locations: { $0 = Locator.Locations(progression: 0.8) }, text: { $0 = Locator.Text() })
        let scroll = web.scrollView
        let width = scroll.bounds.width
        let x0 = scroll.contentOffset.x
        Task { await rig.host.go(to: newer) }
        // The move waits on the page's dead scripts for `LastResort.scriptWait` (500 ms) before it moves by the estimate.
        try await Task.sleep(for: .milliseconds(150))
        #expect(rig.host.turn(forward: true))
        try await Task.sleep(for: .seconds(2))
        #expect(abs(scroll.contentOffset.x - (x0 + width)) < 1,
                "the page is at \(scroll.contentOffset.x), not the page his turn went to (\(x0 + width))")
    }

    /// The reload never places either (its navigator loses the chapter's load messages too): the last resort shows the
    /// chapter again, at the page the reload was placed at (the page he turned to), not his first anchor, and the
    /// trip's resend during that landing is the hold's, so the landing goes on.
    @Test(.timeLimit(.minutes(5))) func whenTheReloadNeverPlacesEitherTheLastResortShowsHisPlacedPage() async throws {
        let rig = try await Self.rig("last-resort-reload-starved")
        defer { rig.model.close(); rig.window.isHidden = true }
        rig.host.chapterLoadsToLose = 2
        _ = try await Self.jumpUntilTheLastResort(rig)
        let web = try #require(rig.host.lastResortWebForTest)
        let width = web.scrollView.bounds.width
        let x0 = web.scrollView.contentOffset.x
        rig.host.turn(forward: true)
        #expect(await Self.waitFor(3) { abs(web.scrollView.contentOffset.x - (x0 + width)) < 1 })
        rig.host.turn(forward: true)
        #expect(await Self.waitFor(3) { abs(web.scrollView.contentOffset.x - (x0 + 2 * width)) < 1 })
        let his = LastResort.progression(x: x0 + 2.5 * width, contentWidth: web.scrollView.contentSize.width)
        let target = try #require(await rig.model.publication.locate(rig.entry.link))
        let firstVerdict = try #require(rig.host.neverPlacedAt)
        let firstShown = try #require(rig.host.lastResortShown).at
        // The second landing goes by the estimate (500 ms of dead scripts first), so a send can come during it.
        rig.host.scriptsDeadForTest = true
        let old = rig.host.navigator
        rig.host.holdReloadForTest = false
        #expect(await Self.waitFor(60) { rig.host.navigator !== old }, "the reload was swapped in")
        // Its page never places: the watch after the swap calls it, and the last resort lands it again.
        var verdict = false
        for _ in 0..<(60 * 50) where !verdict {
            verdict = (rig.host.neverPlacedAt ?? firstVerdict) > firstVerdict
            if !verdict { try await Task.sleep(for: .milliseconds(20)) }
        }
        try #require(verdict, "the reload's page was never called never placed")
        let taken = rig.host.sendsTakenByHoldForTest
        await rig.host.resend(to: target)
        #expect(rig.host.sendsTakenByHoldForTest == taken + 1, "the trip's resend during the landing wasn't the hold's")
        #expect(await Self.waitFor(10) { (rig.host.lastResortShown?.at ?? firstShown) > firstShown },
                "the last resort never showed the reload's page")
        let shownWeb = try #require(rig.host.lastResortWebForTest)
        let scroll = shownWeb.scrollView
        let at = LastResort.progression(x: scroll.contentOffset.x + scroll.bounds.width / 2, contentWidth: scroll.contentSize.width)
        #expect(abs(at - his) < scroll.bounds.width / scroll.contentSize.width,
                "the last resort showed \(at), not the page the reload was placed at (\(his))")
    }
}

import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// Main run 46790996619 at 8bff0e19, duo-position-rest, `PositionUITests.swift:211`: a test's launch jump showed its page
/// (the scroll view at 4660 of 32154 pt, the page's script on its words) while Readium's report stayed on the book's
/// first file. `JumpLanding` called it landed only once Readium's report named the page too, so it never ended: the
/// page was never ready, the opening cover stayed under the page and took both of the test's taps as the controls'
/// (up, then down), and the bookmark never showed. A landing the screen shows is done, and one that can't be judged
/// done by its cap is finished from the screen and says why, so the page is always ready and taps reach it.
@MainActor @Suite(.serialized) struct LaunchJumpOnScreenTests {
    private struct Opened {
        let model: ReaderModel
        let page: ScriptedPage
        let app: AppModel
        let opening: Locator
        let target: Locator
        let load: Task<Void, Never>
    }

    /// A launch jump to a place well inside a later file, with Readium's report staying on the book's first page.
    /// `holdsFirstJump`: the jump is held until the test lets it go, as a chapter's load holds Readium's go; that first
    /// go then opens the file's first page and drops the place inside it.
    /// `refusals`: gos Readium refuses first, as it does while the web view loads.
    private func open(screenStaysPut: Bool, cap: Duration = .seconds(15), holdsFirstJump: Bool = false,
                      refusals: Int = 0, limit: Duration = .seconds(65)) async throws -> Opened {
        let publication = try await ReaderSyncTests.publication()
        var goTo = 0.0
        var target: Locator?
        for candidate in [0.31, 0.33, 0.47, 0.6] {
            if let found = await ReaderSyncTests.locate(publication, candidate), (found.locations.progression ?? 0) > 0.2 {
                goTo = candidate
                target = found
                break
            }
        }
        let place = try #require(target, "no launch place well inside its file")
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "launch-jump-screen-\(UUID().uuidString)"))
        await app.library.refresh()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let opening = Locator(href: try #require(AnyURL(string: publication.readingOrder[0].url().string)), mediaType: .xhtml,
                              locations: .init(progression: 0, totalProgression: 0))
        let page = ScriptedPage(at: opening)
        page.readiumStaysPut = true
        page.screenStaysPut = screenStaysPut
        page.screen = page.screenShowing(opening)
        if holdsFirstJump {
            page.holdsJumps = true
            page.dropsPlaceInFile = 1
            page.screenShowsDrops = refusals > 0
        }
        page.refusesJumps = refusals
        // A beat as a device's: 200 ms. Its reads run out only after 30 s.
        let model = ReaderModel(book: book, publication: publication, app: app, page: page, goTo: goTo,
                                jumpBeat: { try? await Task.sleep(for: .milliseconds(200)) })
        model.landingCap = cap
        model.launchJumpLimit = limit
        page.model = model
        let load = Task { await model.load() }
        return Opened(model: model, page: page, app: app, opening: opening, target: place, load: load)
    }

    /// Waits up to `seconds` on the clock for the page to be ready.
    private func readyWithin(_ seconds: Double, _ model: ReaderModel) async throws -> Bool {
        let until = ContinuousClock.now + .seconds(seconds)
        while !model.pageReady, ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(50)) }
        return model.pageReady
    }

    private func saved(_ o: Opened) -> Locator? {
        o.app.library.book(ReaderSyncTests.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }
    }

    @Test func aLaunchJumpTheScreenShowsIsDoneThoughReadiumStaysOnTheBooksStart() async throws {
        let o = try await open(screenStaysPut: false)
        // The page is ready, so the opening cover (which answers a tap with the controls while the page isn't) is gone
        // and his taps reach the page's own host.
        #expect(try await readyWithin(4, o.model), "the page is still not ready 4 s after a launch jump the screen shows")
        #expect(!o.page.jumps.isEmpty, "the launch jump was never sent")
        let screen = try #require(o.page.screen)
        #expect(ScriptedPage.shows(o.target, on: screen), "the scroll view never showed the launch jump's page")
        for _ in 0..<60 where saved(o)?.href.string != o.target.href.string { try await Task.sleep(for: .milliseconds(50)) }
        let kept = try #require(saved(o), "the launch jump kept no place")
        #expect(kept.href.string == o.target.href.string && ScriptedPage.shows(kept, on: screen),
                "kept \(ReaderModel.placeTag(kept)), not the jump's page the screen shows, \(ReaderModel.placeTag(o.target))")
        o.model.close()
        await o.load.value
    }

    /// Run 47221739074, duo-reviewer-rest (`ReviewerChecksUITests.testTheLastPagesNumberIsTheCount`): a launch jump to
    /// 0.993 whose chapter's document reached the server 10.6 s late. Readium's go came back about 13 s into the 15 s cap
    /// with the page on its file's first page, the place inside it dropped (as `JumpLanding` says a loading web view
    /// does), and main held up to 1.3 s at a time, so the landing's first look came after the cap. It was finished from
    /// the screen without a read or a resend: the chapter's first page, 68 pages short of the jump, kept as the place,
    /// and the test ran out of turns. The cap judges the landing, not the load: it counts from the go's return, so the
    /// landing reads the page, sends the jump again, and lands.
    @Test func aLaunchJumpWhoseLoadOutlastsItsCapStillLandsOnItsPlace() async throws {
        // A 3 s cap, past the landing's first resend (`JumpLanding.resendEvery` reads of 200 ms beats: 2 s).
        let o = try await open(screenStaysPut: false, cap: .seconds(3), holdsFirstJump: true)
        for _ in 0..<200 where o.page.heldJumps == 0 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(o.page.heldJumps == 1, "the launch jump was never sent")
        // The chapter loads past the cap; then the go comes back, its place dropped.
        try await Task.sleep(for: .milliseconds(3500))
        o.page.holdsJumps = false
        o.page.releaseJumps()
        let ready = try await readyWithin(10, o.model)
        #expect(ready, "the page is still not ready 10 s after the launch jump came back")
        #expect(o.page.dropsPlaceInFile == 0, "the dropped go never happened")
        #expect(o.page.jumps.count >= 2, "the launch jump was never sent again after its go dropped the place (\(o.page.jumps.count) sent)")
        for _ in 0..<60 where saved(o).map({ ($0.locations.progression ?? 0) > 0 }) != true { try await Task.sleep(for: .milliseconds(50)) }
        let kept = try #require(saved(o), "the launch jump kept no place")
        #expect(kept.href.string == o.target.href.string && abs((kept.locations.progression ?? -1) - (o.target.locations.progression ?? 0)) < 0.05,
                "kept \(ReaderModel.placeTag(kept)), not the launch jump's \(ReaderModel.placeTag(o.target))")
        o.model.close()
        await o.load.value
    }

    /// Screenshots run 47274657781, Shots (iphone), `catch-up` (and 46920823729, Shots (ipad), `spread`): on a starved
    /// runner, one pass's App Store shot showed the first page of the jump's file, not the jump's page. Moby-Dick's
    /// `-GatefoldGoTo 0.47` showed Chapter 46, where its file starts, while the other pass showed chapters 54-55. Main run
    /// 47209166097, ipad-rotate-restore, logged the same at 0.31: "finished from the screen at its cap: the scroll view
    /// shows ...-h-5 @0.00000". The web view was still loading when the jump was first sent, and Readium refuses a go
    /// then, answering false at once. The cap started at that refused go's return, not at the return of the go Readium
    /// took. The taken go came back with the chapter's load, about 15 s later, on the file's first page. The cap ran out
    /// 0.44 s later, before a read or a resend, and finished the jump from the screen on that first page. A refused go
    /// is not the jump coming back: the cap counts from the first go Readium takes.
    @Test func aLaunchJumpRefusedWhileTheWebViewLoadsStillLandsOnItsPlace() async throws {
        // Three refused gos (a read apart, 200 ms beats), then the go Readium takes, held past the 3 s cap by the load.
        let o = try await open(screenStaysPut: false, cap: .seconds(3), holdsFirstJump: true, refusals: 3)
        for _ in 0..<200 where o.page.heldJumps == 0 { try await Task.sleep(for: .milliseconds(25)) }
        try #require(o.page.heldJumps == 1, "the launch jump was never taken")
        #expect(o.page.refusedJumps == 3, "\(o.page.refusedJumps) gos refused, not 3")
        try await Task.sleep(for: .milliseconds(3500))
        o.page.holdsJumps = false
        o.page.releaseJumps()
        let ready = try await readyWithin(10, o.model)
        #expect(ready, "the page is still not ready 10 s after the launch jump came back")
        #expect(o.page.jumps.count >= 2, "the launch jump was never sent again after its go dropped the place (\(o.page.jumps.count) taken)")
        for _ in 0..<60 where saved(o).map({ ($0.locations.progression ?? 0) > 0 }) != true { try await Task.sleep(for: .milliseconds(50)) }
        let kept = try #require(saved(o), "the launch jump kept no place")
        #expect(kept.href.string == o.target.href.string && abs((kept.locations.progression ?? -1) - (o.target.locations.progression ?? 0)) < 0.05,
                "kept \(ReaderModel.placeTag(kept)), not the launch jump's \(ReaderModel.placeTag(o.target))")
        let screen = try #require(o.page.screen)
        #expect(ScriptedPage.shows(o.target, on: screen),
                "the screen shows \(screen.path) at \(screen.scrollLeft) of \(screen.scrollWidth) pt, not the launch jump's page")
        o.model.close()
        await o.load.value
    }

    /// The cap counts only from a go Readium takes, so a go it refuses for good mustn't hold the open: the launch jump
    /// has a limit on the clock from its first send, and says which limit ended it. Without it, the jump went on to the
    /// end of `JumpLanding`'s 150 reads, 30 s of 200 ms beats and longer where the beats stretch under load.
    @Test func aLaunchJumpReadiumNeverTakesEndsAtItsLimitFromItsFirstSend() async throws {
        let o = try await open(screenStaysPut: false, cap: .seconds(1), refusals: .max, limit: .seconds(2))
        let ready = try await readyWithin(6, o.model)
        #expect(ready, "the page is still not ready 6 s after a launch jump Readium never took, with a 2 s limit")
        #expect(o.page.jumps.isEmpty && o.page.refusedJumps > 0, "\(o.page.jumps.count) gos taken, \(o.page.refusedJumps) refused")
        #expect(o.model.launchJumpEnd == .limited, "the launch jump ended \(String(describing: o.model.launchJumpEnd)), not at its limit")
        o.model.close()
        await o.load.value
    }

    @Test func aLaunchJumpNotJudgedDoneByItsCapFinishesFromTheScreen() async throws {
        let o = try await open(screenStaysPut: true, cap: .seconds(1))
        #expect(try await readyWithin(4, o.model), "the page is still not ready 4 s after a launch jump with a 1 s cap")
        let screen = try #require(o.page.screen)
        try await Task.sleep(for: .milliseconds(600))
        // Finished from the screen: the place kept, if any, is the page he sees, never the jump's page it never showed.
        if let kept = saved(o) {
            #expect(ScriptedPage.shows(kept, on: screen),
                    "kept \(ReaderModel.placeTag(kept)); the screen shows \(screen.path) at \(screen.scrollLeft) of \(screen.scrollWidth) pt")
        }
        o.model.close()
        await o.load.value
    }
}

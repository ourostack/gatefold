import GatefoldCore
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// An unfold's restore ends with his words on the screen, the scroll view's, not only on the page as its script reads
/// it. On Real unfold (main runs 47602411844, 47661572439 and 47667449232) the late look brought the scroll view to his
/// words' spread, and the page, which had not heard of the move, put its own old scroll back: the scroll view followed it
/// to the spread before his, and the restore called the page placed there, his words off the screen.
@MainActor @Suite(.serialized) struct UnfoldRestoreHostTests {
    private static func waitFor(_ seconds: Int, _ done: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if await done() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await done()
    }

    /// His place half way into Chapter XXXVII on one page, and the words his place is anchored to.
    private static func halfWayIn(_ rig: LastResortHostTests.Rig) async throws -> String {
        let model = rig.model, host = rig.host
        // His place: a few pages into Chapter XXXVII, so the restore can leave the scroll view a spread before his.
        await model.go(to: rig.entry)
        let file = "909196632077550380_1342-h-9.htm.html"
        let inChapter = await Self.waitFor(30) { host.screenNow()?.path.hasSuffix(file) == true && !host.isLoadingChapter }
        try #require(inChapter, "Chapter XXXVII's file is on screen")
        let chapter = try #require(host.navigator.currentLocation)
        await model.go(to: chapter.copy(locations: { $0.progression = 0.5 }, text: { $0 = Locator.Text() }), rememberBack: false)
        let along = await Self.waitFor(30) { (host.screenNow()?.scrollLeft ?? 0) > 2 * 466 }
        try #require(along, "the page went half way into the chapter; screen \(String(describing: host.screenNow()))")
        try await Task.sleep(for: .seconds(1))
        let captured = await model.captureAnchor()
        let anchor = try #require(captured, "his place has an anchor")
        return try #require(anchor.text?.trimmingCharacters(in: .whitespacesAndNewlines), "his anchor has words")
    }

    /// Unfolded to a spread: the scroll view is a spread before his as the late look looks at the screen, and once the
    /// late look has brought it to his words' spread, the page takes the move back.
    private static func unfold(_ rig: LastResortHostTests.Rig, to spread: CGSize) {
        rig.host.screenLagsPlaceForTest = true
        rig.host.pageTakesBackTheMoveForTest = true
        rig.model.updateLayout(ReaderLayoutResolver.resolve(LayoutInput(containerSize: spread)), reason: .posture)
        rig.window.frame = CGRect(origin: .zero, size: spread)
        rig.window.rootViewController?.view.frame = rig.window.bounds
        rig.host.view.frame = rig.window.bounds
        rig.window.layoutIfNeeded()
    }

    @Test(.timeLimit(.minutes(4)), .noPageCount) func whenThePageTakesBackTheLateLooksMoveHisWordsAreStillOnScreenOnceTheUnfoldIsPlaced() async throws {
        let rig = try await LastResortHostTests.rig("unfold-stale-scroll")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        let words = try await Self.halfWayIn(rig)

        let placed = host.restoresPlacedForTest, moves = host.lateLookMovesForTest
        let spread = CGSize(width: 951, height: 607)
        Self.unfold(rig, to: spread)

        let done = await Self.waitFor(90) { host.restoresPlacedForTest > placed && model.keeper.reflowing == nil }
        try #require(done, "the unfold's restore placed the page within 90 s")
        try #require(host.lateLookMovesForTest > moves, "setup: the late look found the scroll view off his spread and moved it")
        #expect(!host.pageTakesBackTheMoveForTest, "the page took back the late look's move")
        // The screen as he sees it: the scroll view's spread, judged by where his words are in the page now.
        let progression = await host.progression(of: words)
        let at = try #require(progression, "his words are in the page on screen")
        let screen = try #require(host.screenNow())
        print("UNFOLD: his words at \(at) of \(screen.scrollWidth) pt, the scroll view at \(screen.scrollLeft), \(screen.viewportWidth) wide")
        #expect(abs(screen.viewportWidth - Double(spread.width)) < 1, "the page is a spread, \(screen.viewportWidth) wide")
        #expect(ScreenPageGeometry.holds(progression: at, scrollWidth: screen.scrollWidth, scrollLeft: screen.scrollLeft,
                                         viewportWidth: screen.viewportWidth),
                "his words at \(Int(at * screen.scrollWidth)) pt, the scroll view at \(Int(screen.scrollLeft)) pt")
    }

    /// The late look never fights him: once his drag has the page, it moves the scroll view no more, though the page
    /// took its move back, and leaves his place to his drag.
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aDragBegunBetweenTheLateLooksMovesStopsItsMoves() async throws {
        let rig = try await LastResortHostTests.rig("unfold-drag")
        defer { rig.model.close(); rig.window.isHidden = true }
        let model = rig.model, host = rig.host
        try #require(model.pageTurn == .curl || model.pageTurn == .fade, "his drag lifts a leaf: \(model.pageTurn)")
        _ = try await Self.halfWayIn(rig)

        // After the late look's first move, which the page takes back, his finger goes down and drags the page.
        var dragging = false
        host.afterLateLookMoveForTest = { moves in
            guard moves == 1 else { return }
            host.beginDragForTest(forward: true)
            dragging = await Self.waitFor(10) { host.isTurningForTest }
        }
        defer { host.afterLateLookMoveForTest = nil }
        let ended = host.lateLooksEndedForTest, before = host.lateLookMovesForTest
        Self.unfold(rig, to: CGSize(width: 951, height: 607))

        let looked = await Self.waitFor(90) { host.lateLooksEndedForTest > ended }
        try #require(looked, "the unfold's late look ended within 90 s")
        try #require(host.lateLookMovesForTest > before, "setup: the late look found the scroll view off his spread and moved it")
        try #require(dragging, "his drag lifted a leaf")
        #expect(!host.pageTakesBackTheMoveForTest, "the page took back the late look's move")
        #expect(host.lateLookMovesForTest - before == 1, "the late look moved the scroll view \(host.lateLookMovesForTest - before) times, his drag begun after the first")

        // He lets go without turning; the reflow ends.
        host.liftDragForTest()
        let settled = await Self.waitFor(30) { !host.isTurningForTest && model.keeper.reflowing == nil }
        #expect(settled, "his drag let go and the reflow ended")
    }
}

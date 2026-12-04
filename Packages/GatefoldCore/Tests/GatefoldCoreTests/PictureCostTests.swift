import Testing
@testable import GatefoldCore

/// The reader's pictures of the page (`snapshot()`) hold the main thread while WebKit's snapshot waits on the render
/// server and while the parts are drawn into one picture: 1.0 to 1.9 s each, 24 times, on four green main runs
/// (gatefold#850). The tally says how many pictures a landing takes and what they cost main.
struct PictureCostTests {
    @Test func aTallyCountsPicturesTheirWebViewSnapshotsAndTheirMainTime() {
        var cost = PictureCost()
        cost.add(serverMs: [120, 80], drawingMs: 40)
        cost.add(serverMs: [30], drawingMs: 30)
        #expect(cost.pictures == 2)
        #expect(cost.webSnapshots == 3)
        #expect(cost.mainMs == 300)
        #expect(cost.slow == 0)
        cost.add(serverMs: [200], drawingMs: 50)
        #expect(cost.slow == 1, "a picture that held main 250 ms or more is slow")
        #expect(cost.line == "3 pictures, 0 used and 3 only judging the page (4 web view snapshots), 550 ms on main: 0 used, 550 judging; 430 waiting on the render server, 120 drawing; 1 of 250 ms or more")
    }

    /// A picture is taken to judge whether the page is ready until its pixels are kept (the veil, the curl's
    /// pages, the unfold's held page): the split says whether the looks or the kept pictures cost main.
    @Test func aPictureWhosePixelsAreKeptCountsAsUsed() {
        var cost = PictureCost()
        let judged = cost.add(serverMs: [100], drawingMs: 20)
        let kept = cost.add(serverMs: [200, 40], drawingMs: 60)
        #expect(judged == 120)
        cost.markUsed(kept)
        #expect(cost.used == 1)
        #expect(cost.judging == 1)
        #expect(cost.usedMs == 300)
        #expect(cost.judgingMs == 120)
        #expect(cost.line == "2 pictures, 1 used and 1 only judging the page (3 web view snapshots), 420 ms on main: 300 used, 120 judging; 340 waiting on the render server, 80 drawing; 1 of 250 ms or more")
        let began = cost
        cost.add(serverMs: [10], drawingMs: 5)
        cost.markUsed(15)
        #expect(cost.since(began).used == 1)
        #expect(cost.since(began).usedMs == 15)
    }

    @Test func whatALandingCostIsTheTallySinceItBegan() {
        var cost = PictureCost()
        cost.add(serverMs: [400], drawingMs: 100)
        let began = cost
        cost.add(serverMs: [20, 20], drawingMs: 5)
        let landing = cost.since(began)
        #expect(landing.pictures == 1)
        #expect(landing.webSnapshots == 2)
        #expect(landing.mainMs == 45)
        #expect(landing.slow == 0)
        #expect(PictureCost().line == "no pictures")
    }

    /// A picture kept as the web view's own snapshot is not drawn again on main (gatefold#991): the tally says how many
    /// were, so a turn can show its one picture of the page beneath copied no pixels.
    @Test func aTallyCountsThePicturesDrawnAgain() {
        var cost = PictureCost()
        cost.add(serverMs: [40], drawingMs: 60)
        let began = cost
        cost.add(serverMs: [30], drawingMs: 0, redrawn: false)
        #expect(cost.redrawn == 1)
        #expect(cost.since(began).redrawn == 0)
        #expect(cost.since(began).pictures == 1)
    }
}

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
        #expect(cost.line == "3 pictures (4 web view snapshots), 550 ms on main: 430 waiting on the render server, 120 drawing; 1 of 250 ms or more")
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
}

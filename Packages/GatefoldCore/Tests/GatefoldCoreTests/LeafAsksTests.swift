import Testing
@testable import GatefoldCore

/// The order of the page's asks and a leaf's making, made up for the test (`LeafAsks`).
struct LeafAsksTests {
    @Test func anAskWithNothingBeingMadeMakesOne() {
        var asks = LeafAsks()
        let make = asks.ask()
        #expect(make)
        #expect(asks.state == .making)
        let again = asks.made()
        #expect(!again, "nothing asked meanwhile: nothing to ask again")
        #expect(asks.state == .idle)
    }

    /// The regression (probe run 47526079814): an ask while a leaf is being made is kept, and makes a fresh leaf once
    /// that making ends, kept or not.
    @Test func anAskWhileOneIsBeingMadeMakesAFreshOneWhenItEnds() {
        var asks = LeafAsks()
        let first = asks.ask()
        #expect(first)
        let during = asks.ask()
        #expect(!during, "one at a time")
        #expect(asks.state == .makingWanted)
        let again = asks.made()
        #expect(again, "asked again once the making ends")
        let fresh = asks.ask()
        #expect(fresh, "the fresh one is made")
        #expect(asks.state == .making)
    }

    @Test func manyAsksDuringOneMakingAreOneFreshLeaf() {
        var asks = LeafAsks()
        _ = asks.ask()
        for _ in 0..<5 {
            let during = asks.ask()
            #expect(!during)
        }
        let again = asks.made()
        #expect(again)
        let fresh = asks.ask()
        #expect(fresh)
        let afterFresh = asks.made()
        #expect(!afterFresh, "the fresh one had no ask during it")
    }

    @Test func anAskWithNothingToMakeLeavesItIdle() {
        var asks = LeafAsks()
        _ = asks.ask()
        asks.notMade()
        #expect(asks.state == .idle)
        let next = asks.ask()
        #expect(next, "the next ask makes one")
    }
}

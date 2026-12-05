import Testing
@testable import GatefoldCore

struct ReadyLeafTests {
    @Test func aTurnOnThePageItWasMadeOnTakesIt() {
        var leaf = ReadyLeaf<String>()
        leaf.keep("page 7", key: "ch3@0.31")
        #expect(leaf.holds(key: "ch3@0.31"))
        #expect(leaf.take(key: "ch3@0.31") == "page 7")
        #expect(leaf.counts.ready == 1)
        #expect(leaf.picture == nil, "a leaf serves one turn")
    }

    @Test func aTurnOnAnotherPageTakesItsOwnAndTheStaleLeafGoes() {
        var leaf = ReadyLeaf<String>()
        leaf.keep("page 7", key: "ch3@0.31")
        #expect(leaf.take(key: "ch3@0.33") == nil)
        #expect(leaf.counts.taken == 1)
        #expect(leaf.counts.stale == 1)
        #expect(leaf.picture == nil)
    }

    @Test func aPageThatCantBeKeyedNeverGetsALeaf() {
        var leaf = ReadyLeaf<String>()
        leaf.keep("page 7", key: "ch3@0.31")
        #expect(leaf.take(key: nil) == nil)
        #expect(leaf.counts.stale == 1)
    }

    @Test func aTurnWithNoLeafReadyTakesItsOwn() {
        var leaf = ReadyLeaf<String>()
        #expect(leaf.take(key: "ch3@0.31") == nil)
        #expect(leaf.counts.taken == 1)
        #expect(leaf.counts.stale == 0)
    }

    @Test func aDropLetsTheLeafGoAndCountsWhy() {
        var leaf = ReadyLeaf<String>()
        leaf.keep("page 7", key: "ch3@0.31")
        leaf.drop(.pageChanged)
        leaf.drop(.memory)
        #expect(leaf.picture == nil)
        #expect(!leaf.holds(key: "ch3@0.31"))
        #expect(leaf.counts.dropped == [.pageChanged: 1], "a drop with nothing kept counts nothing")
        #expect(leaf.take(key: "ch3@0.31") == nil)
    }

    @Test func theLineCountsEachAndSaysWhyLeavesWentInOrder() {
        var leaf = ReadyLeaf<String>()
        leaf.keep("a", key: "k")
        _ = leaf.take(key: "k")
        leaf.keep("b", key: "k")
        leaf.drop(.memory)
        leaf.keep("c", key: "k")
        leaf.drop(.pageChanged)
        _ = leaf.take(key: "k")
        #expect(leaf.line == "ready 1 taken 1 stale 0 kept 3 dropped 2 (page changed 1, memory 1)")
    }
}

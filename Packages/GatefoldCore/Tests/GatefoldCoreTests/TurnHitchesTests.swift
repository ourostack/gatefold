import Testing
@testable import GatefoldCore

/// MetricKit's measures of the turn signposts, made up for the test: a count, total hitch time and total animation time.
struct TurnHitchesTests {
    /// A day's turns: hitch milliseconds per second of turning, from MetricKit's totals.
    @Test func aDaysTurnsGiveHitchMillisecondsPerSecondOfTurning() throws {
        let h = try #require(TurnHitches.sum([
            .init(name: TurnHitches.name, category: TurnHitches.category, turns: 40, hitchMs: 120, animationMs: 30_000),
        ]))
        #expect(h.turns == 40)
        #expect(h.hitchMs == 120)
        #expect(h.animationMs == 30_000)
        #expect(abs(h.msPerSecond - 4) < 0.001)
        #expect(h.bucket == .under5)
    }

    /// Apple's bars for hitch time: under 5 ms a second good, 5 to 10 a warning, 10 or more critical.
    @Test func theBucketsAreApplesBars() {
        #expect(TurnHitches.bucket(msPerSecond: 0) == .under5)
        #expect(TurnHitches.bucket(msPerSecond: 4.99) == .under5)
        #expect(TurnHitches.bucket(msPerSecond: 5) == .to10)
        #expect(TurnHitches.bucket(msPerSecond: 9.99) == .to10)
        #expect(TurnHitches.bucket(msPerSecond: 10) == .over10)
        #expect(TurnHitches.bucket(msPerSecond: 250) == .over10)
    }

    /// A report can hold the turn signposts more than once (an entry for each state): their totals add up. Other
    /// signposts, and turns MetricKit measured no hitch time for, are left out.
    @Test func onlyTheTurnSignpostsWithTimesAreSummed() throws {
        let h = try #require(TurnHitches.sum([
            .init(name: TurnHitches.name, category: TurnHitches.category, turns: 10, hitchMs: 50, animationMs: 8_000),
            .init(name: TurnHitches.name, category: TurnHitches.category, turns: 30, hitchMs: 250, animationMs: 22_000),
            .init(name: "open", category: TurnHitches.category, turns: 5, hitchMs: 900, animationMs: 1_000),
            .init(name: TurnHitches.name, category: "other", turns: 5, hitchMs: 900, animationMs: 1_000),
            .init(name: TurnHitches.name, category: TurnHitches.category, turns: 3, hitchMs: nil, animationMs: nil),
        ]))
        #expect(h.turns == 40)
        #expect(h.hitchMs == 300)
        #expect(h.animationMs == 30_000)
        #expect(abs(h.msPerSecond - 10) < 0.001)
        #expect(h.bucket == .over10)
    }

    /// Nothing to send without a turn MetricKit timed.
    @Test func noTimedTurnSendsNothing() {
        #expect(TurnHitches.sum([]) == nil)
        #expect(TurnHitches.sum([.init(name: TurnHitches.name, category: TurnHitches.category, turns: 4, hitchMs: nil,
                                       animationMs: nil)]) == nil)
        #expect(TurnHitches.sum([.init(name: TurnHitches.name, category: TurnHitches.category, turns: 4, hitchMs: 0,
                                       animationMs: 0)]) == nil)
    }
}

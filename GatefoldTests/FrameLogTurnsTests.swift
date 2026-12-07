#if DEBUG
import Foundation
import GatefoldCore
import Testing
@testable import Gatefold

/// The UI tests' frame log carries each turn's span after its frames, and the test reads back the turn's own frames.
struct FrameLogTurnsTests {
    @Test func aLogsTurnsAreReadBackAsTheTurnsFrames() throws {
        let times = stride(from: 10.0, through: 13.0, by: 1.0 / 60).map { $0 }
        let text = FrameLog.text(refresh: 1.0 / 60, times: times, turns: [(began: 10.5, ended: 11.2)])
        #expect(FrameHitches.parse(text).times == times, "the turn's line is no frame time")
        #expect(FrameHitches.turns(text) == [10.5...11.2])
        let turn = try #require(FrameHitches.turnFrames(text))
        #expect(try #require(turn.first) <= 10.5)
        #expect(try #require(turn.last) >= 11.2)
        #expect(try #require(turn.last) < 11.25, "the log's tail past the landing is left out")
    }

    @Test func aLogWithNoTurnSaysSo() {
        #expect(FrameHitches.turnFrames(FrameLog.text(refresh: 1.0 / 60, times: [1, 2, 3])) == nil)
    }
}
#endif

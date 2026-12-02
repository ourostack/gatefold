import Testing
@testable import GatefoldCore

/// What a jump with no veil showed, frame by frame (gatefold#870). The veil was there to hide a blank page, a page half
/// laid out, or the old page flashing past on its way to the new one. With no veil, each frame shows the old page or the
/// new one, with one move between them.
@MainActor
struct JumpScreenTests {
    private func frame(_ page: String?, width: Int = 37800, shows: PageShows = .words) -> JumpScreen.Frame {
        .init(shows: shows, page: page, width: width)
    }

    @Test func theOldPageThenTheNewIsOneMoveAndClean() {
        let screen = JumpScreen.judge([frame("0:12"), frame("0:12"), frame(nil), frame("0:27"), frame("0:27")],
                                      blankShots: [false, false, false])
        #expect(screen.pages == ["0:12", "0:27"])
        #expect(screen.moves == 1)
        #expect(screen.between == 1)
        #expect(screen.clean)
    }

    @Test func aPageOnTheWayBetweenTheOldAndTheNewIsAFlash() {
        let screen = JumpScreen.judge([frame("0:12"), frame("0:0"), frame("0:27")], blankShots: [false])
        #expect(screen.pages == ["0:12", "0:0", "0:27"])
        #expect(screen.flashes == 1)
        #expect(!screen.clean)
    }

    @Test func goingBackToTheOldPageAfterTheNewIsAFlash() {
        let screen = JumpScreen.judge([frame("0:12"), frame("0:27"), frame("0:12")], blankShots: [false])
        #expect(screen.flashes == 1)
        #expect(!screen.clean)
    }

    @Test func aFrameWithoutTheWordsIsNotClean() {
        let spinner = JumpScreen.judge([frame("0:12"), frame(nil, shows: .spinner), frame("0:27")], blankShots: [false])
        #expect(spinner.notWords == 1)
        #expect(!spinner.clean)
        let bare = JumpScreen.judge([frame("0:12"), frame(nil, width: 0, shows: .bare), frame("0:27")], blankShots: [false])
        #expect(bare.notWords == 1)
        #expect(!bare.clean)
    }

    @Test func aPagePicturedBlankIsNotClean() {
        let screen = JumpScreen.judge([frame("0:12"), frame("0:27")], blankShots: [false, true, false])
        #expect(screen.shots == 3)
        #expect(screen.blankShots == 1)
        #expect(!screen.clean)
    }

    @Test func theDocumentLaidOutAgainIsNotClean() {
        let screen = JumpScreen.judge([frame("0:12"), frame("0:12", width: 36900), frame("0:27", width: 36900)],
                                      blankShots: [false])
        #expect(screen.relaid == 1)
        #expect(!screen.clean)
    }

    @Test func aWatchThatSawNoPageOrTookNoPictureJudgesNothing() {
        #expect(!JumpScreen.judge([frame(nil), frame(nil)], blankShots: [false]).clean)
        #expect(!JumpScreen.judge([frame("0:12"), frame("0:27")], blankShots: []).clean)
    }

    @Test func itsSummaryNamesItsCounts() {
        let screen = JumpScreen.judge([frame("0:12"), frame(nil), frame("0:27")], blankShots: [false, false])
        #expect(screen.summary == "clean yes; frames 3, not words 0, between pages 1, laid out again 0, pages 0:12 > 0:27 (1 move), pictures 2, blank 0")
    }
}

import Testing
@testable import Gatefold

/// A turn under a jump's veil would move his page from wherever the jump has got to (gatefold#228):
/// a bare catch-up no longer riffles, so nothing else holds turns off while it runs.
@Suite struct TurnGateTests {
    @Test func noTurnStartsUnderAVeil() {
        #expect(!TurnGate.starts(turning: false, veiled: true, jumpStarting: false), "a turn started under a jump's veil")
    }

    @Test func noTurnStartsWhileAJumpIsStarting() {
        #expect(!TurnGate.starts(turning: false, veiled: false, jumpStarting: true), "a turn started as a jump began")
    }

    @Test func noTurnStartsDuringATurn() {
        #expect(!TurnGate.starts(turning: true, veiled: false, jumpStarting: false))
    }

    @Test func aTurnStartsOnAPageAtRest() {
        #expect(TurnGate.starts(turning: false, veiled: false, jumpStarting: false))
    }

    // A turn he asks for while Readium is busy is refused by Readium (its go answers false): he would see nothing, or
    // the end leaf. Our own turn inputs (margin taps, keys, VoiceOver, the deck, a drag) call the navigator themselves,
    // so Readium's `blocksTouches` doesn't stop them.

    @Test func aTurnWhileAJumpOfHisIsHeldWaitsForReadiumAndReplacesIt() {
        #expect(TurnGate.waitsForReadium(holdingHisJump: true, readiumBusy: true, turning: false, veiled: true, jumpStarting: false),
                "a turn while his jump was held was refused by Readium: a silently dropped turn")
        #expect(TurnGate.waitsForReadium(holdingHisJump: true, readiumBusy: true, turning: false, veiled: false, jumpStarting: false))
    }

    @Test func aTurnWhileReadiumIsBusyWithNoVeilWaitsForIt() {
        #expect(TurnGate.waitsForReadium(holdingHisJump: false, readiumBusy: true, turning: false, veiled: false, jumpStarting: false),
                "a turn while Readium was busy went to Readium, which refuses it")
    }

    @Test func aTurnUnderAVeilWithNothingHeldIsTheGatesAsBefore() {
        #expect(!TurnGate.waitsForReadium(holdingHisJump: false, readiumBusy: true, turning: false, veiled: true, jumpStarting: false))
        #expect(!TurnGate.waitsForReadium(holdingHisJump: false, readiumBusy: true, turning: false, veiled: false, jumpStarting: true))
    }

    @Test func aTurnDuringATurnOrOnAnIdleReadiumDoesNotWait() {
        #expect(!TurnGate.waitsForReadium(holdingHisJump: false, readiumBusy: true, turning: true, veiled: false, jumpStarting: false))
        #expect(!TurnGate.waitsForReadium(holdingHisJump: false, readiumBusy: false, turning: false, veiled: false, jumpStarting: false))
    }

    // gatefold#1082: his drag began while his scrubber jump was held, so it lifted no leaf. Before he let go the jump
    // was resent and went under its veil, so nothing was held. Asked again at the lift, the gate let the turn neither
    // wait nor start: the swipe was dropped, with no turn and no line in the log (main run 47610441509).
    @Test func aDragBegunWaitingStillWaitsWhenItsJumpWasResentBeforeTheLift() {
        #expect(TurnGate.waitsForReadium(holdingHisJump: true, readiumBusy: true, turning: false, veiled: true, jumpStarting: false),
                "the drag began waiting")
        #expect(TurnGate.liftedDragWaits(begunWaiting: true, holdingHisJump: false, readiumBusy: true, turning: false, veiled: true,
                                         jumpStarting: false),
                "a drag begun while his jump was held, lifted once it was resent under its veil, neither waited nor turned")
        #expect(TurnGate.liftedDragWaits(begunWaiting: true, holdingHisJump: false, readiumBusy: false, turning: false, veiled: true,
                                         jumpStarting: false),
                "a drag begun waiting, lifted under the veil with Readium idle, neither waited nor turned")
    }

    @Test func aDragBegunOnAPageAtRestIsGatedAsATapIs() {
        #expect(!TurnGate.liftedDragWaits(begunWaiting: false, holdingHisJump: false, readiumBusy: true, turning: false, veiled: true,
                                          jumpStarting: false))
        #expect(!TurnGate.liftedDragWaits(begunWaiting: false, holdingHisJump: false, readiumBusy: false, turning: false, veiled: false,
                                          jumpStarting: false))
    }

    // gatefold#1159: a held jump arrived and was no longer held, but its veil was still up for 0.7 s. His swipe then
    // never began, and nothing turned (main run 47887912628). A swipe under any veil is kept and turns once it lifts.
    @Test func aDragUnderAVeilWithNothingHeldBeginsAndWaitsForTheVeil() {
        #expect(TurnGate.dragBegins(holdingHisJump: false, veiled: true, jumpStarting: false),
                "a swipe under the veil of a jump that had arrived never began")
        #expect(TurnGate.dragWaitsForVeil(waitsForReadium: false, veiled: true),
                "a swipe under the veil would turn at once, moving the page from wherever the jump has got to")
    }

    @Test func aDragWhileHisJumpIsHeldWaitsForReadiumNotTheVeil() {
        #expect(TurnGate.dragBegins(holdingHisJump: true, veiled: true, jumpStarting: false))
        #expect(!TurnGate.dragWaitsForVeil(waitsForReadium: true, veiled: true), "a held jump's swipe waits for Readium, as before")
    }

    @Test func aDragAsAJumpBeginsOrOnABarePageIsAsBefore() {
        #expect(!TurnGate.dragBegins(holdingHisJump: false, veiled: false, jumpStarting: true), "a swipe began as a jump began")
        #expect(TurnGate.dragBegins(holdingHisJump: false, veiled: false, jumpStarting: false))
        #expect(!TurnGate.dragWaitsForVeil(waitsForReadium: false, veiled: false), "a swipe with no veil waited for one")
    }
}

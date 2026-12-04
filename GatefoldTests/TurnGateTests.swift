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
}

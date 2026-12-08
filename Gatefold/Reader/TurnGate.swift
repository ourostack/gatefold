/// Whether a page turn (arrow key, space, deck button, edge tap or a kept reopen turn) may start.
enum TurnGate {
    static func starts(turning: Bool, veiled: Bool, jumpStarting: Bool) -> Bool {
        // Under a jump's veil the page beneath is on its way somewhere; a turn would move it from
        // wherever the jump has got to, and the place he chose is lost.
        !turning && !veiled && !jumpStarting
    }

    /// Whether a turn he asks for waits for Readium to be idle (`RefusedJumps`) instead of going now. Readium refuses a
    /// turn while it is busy (another go under way): his margin tap, key, VoiceOver swipe, deck button or drag would do
    /// nothing, or show the end leaf. While his jump is held, the turn replaces it, under its veil or not: the newest move
    /// wins. With nothing held, a turn waits only where the gate would let it start: under a veil, or during his own turn,
    /// the gate holds it off as before.
    static func waitsForReadium(holdingHisJump: Bool, readiumBusy: Bool, turning: Bool, veiled: Bool, jumpStarting: Bool) -> Bool {
        holdingHisJump || readiumBusy && starts(turning: turning, veiled: veiled, jumpStarting: jumpStarting)
    }

    /// Whether the turn of a drag he lets go of waits for Readium. A drag begun while a turn would wait (`panWaits`:
    /// his jump held, or Readium busy) lifted no leaf and promised a turn once Readium is idle: it keeps waiting, even if
    /// his jump was resent before he let go and nothing is held now (gatefold#1082). Asked again at the lift, the gate
    /// would neither let it wait (nothing held) nor start (the resent jump's veil), and the swipe was dropped. Waiting, it
    /// goes once Readium is idle, after the resent jump: the newest move wins.
    static func liftedDragWaits(begunWaiting: Bool, holdingHisJump: Bool, readiumBusy: Bool, turning: Bool, veiled: Bool,
                                jumpStarting: Bool) -> Bool {
        begunWaiting || waitsForReadium(holdingHisJump: holdingHisJump, readiumBusy: readiumBusy, turning: turning, veiled: veiled,
                        jumpStarting: jumpStarting)
    }

    /// Whether his drag of the page (curl or fade) may begin. While his jump is held under its veil, it begins, and its
    /// turn waits for Readium as a tap's does (`waitsForReadium`). Under a veil with nothing held (the jump on its way,
    /// or arrived and not yet lifted), it begins too, and its turn waits for the veil (`dragWaitsForVeil`): kept off, the
    /// swipe was lost (gatefold#1159). Not while a jump is starting, its old page still being pictured.
    static func dragBegins(holdingHisJump: Bool, veiled: Bool, jumpStarting: Bool) -> Bool {
        holdingHisJump || !jumpStarting
    }

    /// Whether a drag begun now lifts no leaf and turns only once the jump's veil has lifted: under a veil, unless its
    /// turn already waits for Readium. Turned at once, it would move the page from wherever the jump has got to (`starts`).
    static func dragWaitsForVeil(waitsForReadium: Bool, veiled: Bool) -> Bool {
        !waitsForReadium && veiled
    }
}

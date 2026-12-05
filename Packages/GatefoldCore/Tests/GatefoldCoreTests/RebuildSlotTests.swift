import Testing
@testable import GatefoldCore

/// A rebuild of the page shares the reader's one standby slot with the recoveries that already replace a page (a jump's
/// reload, a chapter that never placed, Try again, a stalled load's fresh page): it never takes the slot from one, and
/// is never lost to one (gatefold#1043, #829). Pages are told apart by a number here.
@Suite struct RebuildSlotTests {
    @Test func aRebuildWithTheSlotFreeIsBuiltNow() {
        var slot = RebuildSlot<Int>()
        let now = slot.due(.noReply, page: 1, slotHeld: false)
        #expect(now, "a rebuild with the slot free waited")
        #expect(!slot.isHolding)
    }

    @Test func aRebuildStepsAsideWhileARecoveryHoldsTheSlot() {
        var slot = RebuildSlot<Int>()
        let now = slot.due(.noReply, page: 1, slotHeld: true)
        #expect(!now, "a rebuild took the slot from a recovery")
        #expect(slot.isHolding, "the rebuild that stepped aside wasn't held")
    }

    /// The recovery ended or timed out with the silent page still in front: the rebuild it held is built then.
    @Test func aHeldRebuildIsBuiltWhenTheSlotFreesWithItsPageInFront() {
        var slot = RebuildSlot<Int>()
        _ = slot.due(.noReply, page: 1, slotHeld: true)
        let first = slot.freed(front: 1)
        #expect(first == .rebuild(.noReply))
        #expect(!slot.isHolding)
        let again = slot.freed(front: 1)
        #expect(again == .none, "a held rebuild was built twice")

        _ = slot.due(.processEnded, page: 2, slotHeld: true)
        let ended = slot.freed(front: 2)
        #expect(ended == .rebuild(.processEnded))
    }

    /// The recovery swapped in a page of its own: that page is asked, and its own silence builds it again. A page whose
    /// process ended is gone with the swap.
    @Test func aRecoverysNewPageIsAskedNotRebuilt() {
        var slot = RebuildSlot<Int>()
        _ = slot.due(.noReply, page: 1, slotHeld: true)
        let asked = slot.freed(front: 2)
        #expect(asked == .probe, "the recovery's new page wasn't asked whether it answers")

        _ = slot.due(.processEnded, page: 3, slotHeld: true)
        let gone = slot.freed(front: 4)
        #expect(gone == .none, "a page whose process ended, already replaced, was built again")
    }

    /// A rebuild held twice keeps the newest: the page in front then is the one it is for.
    @Test func theNewestHeldRebuildIsKept() {
        var slot = RebuildSlot<Int>()
        _ = slot.due(.noReply, page: 1, slotHeld: true)
        _ = slot.due(.processEnded, page: 1, slotHeld: true)
        let next = slot.freed(front: 1)
        #expect(next == .rebuild(.processEnded))
    }

    @Test func nothingHeldNothingDue() {
        var slot = RebuildSlot<Int>()
        let next = slot.freed(front: 1)
        #expect(next == .none)
    }

    /// A recovery took the slot from the rebuild's page: the place gets its rebuild back, and the rebuild is held for
    /// that recovery to end.
    @Test func aRebuildLostToARecoveryIsHeldAndGivesItsPlaceBack() {
        var slot = RebuildSlot<Int>()
        let lost = slot.lost(.noReply, page: 1, slotHeld: true, front: 1)
        #expect(lost.giveBack, "a place lost its rebuild though none happened")
        #expect(lost.next == .none)
        #expect(slot.isHolding)
        let next = slot.freed(front: 1)
        #expect(next == .rebuild(.noReply))
    }

    /// Something not a recovery took the slot (a Cloud catch-up's page): a silent page is asked again at once, and a
    /// page whose process ended is built again at once.
    @Test func aRebuildLostToAnythingElseGoesOn() {
        var slot = RebuildSlot<Int>()
        let silent = slot.lost(.noReply, page: 1, slotHeld: false, front: 1)
        #expect(silent.giveBack)
        #expect(silent.next == .probe, "a silent page that lost its rebuild's slot was left to the watchdog")
        let ended = slot.lost(.processEnded, page: 1, slotHeld: false, front: 1)
        #expect(ended.next == .rebuild(.processEnded), "a page whose process ended was left as it was")
        #expect(!slot.isHolding)
    }

    /// The page it was for is no longer in front: nothing more is owed to it.
    @Test func aLostRebuildForAPageGoneIsOwedNothing() {
        var slot = RebuildSlot<Int>()
        let ended = slot.lost(.processEnded, page: 1, slotHeld: false, front: 2)
        #expect(ended.next == .none)
        let silent = slot.lost(.noReply, page: 1, slotHeld: false, front: 2)
        #expect(silent.next == .none)
    }
}

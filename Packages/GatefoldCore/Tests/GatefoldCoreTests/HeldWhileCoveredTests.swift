import Testing
@testable import GatefoldCore

/// The shelf's header measurements while a book covers it: applied at once while the shelf shows, kept (the latest
/// only) while it is covered, and applied once when it shows again. A new width applies at once even under the
/// cover, so the shelf is laid out at the screen's size before the close zooms back to a cover in it.
struct HeldWhileCoveredTests {
    @Test func aMeasurementWhileShownAppliesAtOnce() {
        var held = HeldWhileCovered<Int>()
        #expect(held.offer(40, shown: true) == 40)
        #expect(held.revealed() == nil)
    }

    @Test func measurementsWhileCoveredWaitAndOnlyTheLatestApplies() {
        var held = HeldWhileCovered<Int>()
        #expect(held.offer(40, shown: false) == nil)
        #expect(held.offer(0, shown: false) == nil)
        #expect(held.offer(40, shown: false) == nil)
        #expect(held.revealed() == 40)
        #expect(held.revealed() == nil)
    }

    @Test func aMeasurementOnceShownAgainReplacesTheHeldOne() {
        var held = HeldWhileCovered<Int>()
        _ = held.offer(40, shown: false)
        #expect(held.offer(0, shown: true) == 0)
        #expect(held.revealed() == nil)
    }

    /// A rotation or an unfold under the reader changes the shelf's width: that applies now, and replaces what waited.
    @Test func aResizeUnderTheCoverAppliesAtOnce() {
        var held = HeldWhileCovered<Int>()
        _ = held.offer(40, shown: false)
        #expect(held.offer(0, shown: false, resized: true) == 0)
        #expect(held.revealed() == nil)
    }
}

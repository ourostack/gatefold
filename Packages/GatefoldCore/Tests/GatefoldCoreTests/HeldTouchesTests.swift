import CoreGraphics
import Testing
@testable import GatefoldCore

/// A long press is never a tap, whenever the page's selection is reported. The glass times each touch itself; the
/// page's report of a finger down claims the touch the glass saw there, and its lift is a tap only if that touch was
/// let go before a long press's time (`HeldTouches.pressSeconds`).
struct HeldTouchesTests {
    let here = CGPoint(x: 405, y: 682)

    @Test func aTouchHeldPastAPressIsAPress() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 11.2)
        let page = touches.claim(at: here, time: 12)
        #expect(touches.wasPress(page))
    }

    @Test func aQuickTouchIsNoPress() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 10.12)
        #expect(!touches.wasPress(touches.claim(at: here, time: 10.2)))
    }

    @Test func thePageCanClaimATouchBeforeItLifts() {
        // Unloaded, the page reports the finger down while it is still on the glass.
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        let page = touches.claim(at: here, time: 10.05)
        touches.lifted(glass, time: 11.2)
        #expect(touches.wasPress(page))
    }

    @Test func aTouchStillDownWhenItsLiftIsReportedIsNoPress() {
        // The glass always hears a lift before the page does; if it hasn't, nothing is known, and a tap is a tap.
        var touches = HeldTouches()
        _ = touches.began(at: here, time: 10)
        #expect(!touches.wasPress(touches.claim(at: here, time: 10.05)))
    }

    @Test func thePressIsJustUnderAndOverItsTime() {
        for (held, press) in [(HeldTouches.pressSeconds - 0.01, false), (HeldTouches.pressSeconds, true)] {
            var touches = HeldTouches()
            let glass = touches.began(at: here, time: 10)
            touches.lifted(glass, time: 10 + held)
            #expect(touches.wasPress(touches.claim(at: here, time: 12)) == press, "held \(held) s")
        }
    }

    @Test func eachReportClaimsTheOldestTouchThereInTurn() {
        // Loaded, a long press and then a quick tap on the same spot are both off the glass before the page reports
        // either: each report takes its own touch, in order.
        var touches = HeldTouches()
        let press = touches.began(at: here, time: 10)
        touches.lifted(press, time: 11.2)
        let tap = touches.began(at: here, time: 11.5)
        touches.lifted(tap, time: 11.6)
        #expect(touches.wasPress(touches.claim(at: here, time: 13)))
        #expect(!touches.wasPress(touches.claim(at: here, time: 13.1)))
    }

    @Test func aClaimedTouchIsNotClaimedAgain() {
        // A long press the page reported as a selection's (down, then cancelled): the next tap there claims its own touch.
        var touches = HeldTouches()
        let press = touches.began(at: here, time: 10)
        let first = touches.claim(at: here, time: 10.05)
        touches.lifted(press, time: 11.2)
        #expect(touches.wasPress(first))
        let tap = touches.began(at: here, time: 20)
        touches.lifted(tap, time: 20.1)
        #expect(!touches.wasPress(touches.claim(at: here, time: 20.2)))
    }

    @Test func anUnclaimedTouchBehindAClaimedOneIsDropped() {
        // A press the page never reported (its web view went away), then a tap elsewhere: claiming the tap drops it,
        // so a later report near the press finds nothing of it.
        var touches = HeldTouches()
        let lost = touches.began(at: here, time: 10)
        touches.lifted(lost, time: 11.2)
        let elsewhere = CGPoint(x: 100, y: 100)
        let tap = touches.began(at: elsewhere, time: 12)
        touches.lifted(tap, time: 12.1)
        #expect(!touches.wasPress(touches.claim(at: elsewhere, time: 12.2)))
        #expect(touches.claim(at: here, time: 12.3) == nil)
    }

    @Test func aReportFarFromEveryTouchClaimsNone() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 11.2)
        let far = CGPoint(x: here.x + HeldTouches.matchPoints + 1, y: here.y)
        #expect(touches.claim(at: far, time: 11.3) == nil)
        #expect(!touches.wasPress(nil))
        #expect(touches.wasPress(touches.claim(at: here, time: 11.4)), "still there to be claimed")
    }

    @Test func oldTouchesAreForgotten() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 11.2)
        #expect(touches.claim(at: here, time: 11.2 + HeldTouches.keepSeconds + 1) == nil)
    }
}

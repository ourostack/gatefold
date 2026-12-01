import CoreGraphics
import Testing
@testable import GatefoldCore

/// A long press is never a tap, whenever the page's selection is reported. The glass times each touch itself; the
/// page's report of a finger down claims the touch the glass saw there, and its lift is a tap only if that touch was
/// let go before a long press's time (`TurnZoneCatch.longPress`) without dragging.
struct HeldTouchesTests {
    let here = CGPoint(x: 405, y: 682)

    @Test func aTouchHeldPastAPressIsAPress() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 11.2)
        let page = touches.claim(at: here, time: 12)
        #expect(touches.isNoTap(page))
    }

    @Test func aQuickTouchIsNoPress() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 10.12)
        #expect(!touches.isNoTap(touches.claim(at: here, time: 10.2)))
    }

    @Test func thePageCanClaimATouchBeforeItLifts() {
        // Unloaded, the page reports the finger down while it is still on the glass.
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        let page = touches.claim(at: here, time: 10.05)
        touches.lifted(glass, time: 11.2)
        #expect(touches.isNoTap(page))
    }

    @Test func aTouchStillDownWhenItsLiftIsReportedIsNoPress() {
        // The glass always hears a lift before the page does; if it hasn't, nothing is known, and a tap is a tap.
        var touches = HeldTouches()
        _ = touches.began(at: here, time: 10)
        #expect(!touches.isNoTap(touches.claim(at: here, time: 10.05)))
    }

    @Test func thePressIsJustUnderAndOverItsTime() {
        for (held, press) in [(TurnZoneCatch.longPress - 0.01, false), (TurnZoneCatch.longPress, true)] {
            var touches = HeldTouches()
            let glass = touches.began(at: here, time: 10)
            touches.lifted(glass, time: 10 + held)
            #expect(touches.isNoTap(touches.claim(at: here, time: 12)) == press, "held \(held) s")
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
        #expect(touches.isNoTap(touches.claim(at: here, time: 13)))
        #expect(!touches.isNoTap(touches.claim(at: here, time: 13.1)))
    }

    @Test func aClaimedTouchIsNotClaimedAgain() {
        // A long press the page reported as a selection's (down, then cancelled): the next tap there claims its own touch.
        var touches = HeldTouches()
        let press = touches.began(at: here, time: 10)
        let first = touches.claim(at: here, time: 10.05)
        touches.lifted(press, time: 11.2)
        #expect(touches.isNoTap(first))
        let tap = touches.began(at: here, time: 20)
        touches.lifted(tap, time: 20.1)
        #expect(!touches.isNoTap(touches.claim(at: here, time: 20.2)))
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
        #expect(!touches.isNoTap(touches.claim(at: elsewhere, time: 12.2)))
        #expect(touches.claim(at: here, time: 12.3) == nil)
    }

    @Test func aReportFarFromEveryTouchClaimsNone() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 11.2)
        let far = CGPoint(x: here.x + HeldTouches.matchPoints + 1, y: here.y)
        #expect(touches.claim(at: far, time: 11.3) == nil)
        #expect(!touches.isNoTap(nil))
        #expect(touches.isNoTap(touches.claim(at: here, time: 11.4)), "still there to be claimed")
    }

    @Test func aTouchThePageNeverReportsShiftsNoLaterMatch() {
        // A link's touch (Readium reports none for a link, a highlight or a prevented default), then a press a few
        // points off it and a quick tap on the link's spot: each report takes its own touch, the nearest.
        var touches = HeldTouches()
        let link = touches.began(at: here, time: 10)
        touches.lifted(link, time: 10.1)
        let near = CGPoint(x: here.x + 3, y: here.y)
        let press = touches.began(at: near, time: 11)
        touches.lifted(press, time: 12.2)
        let tap = touches.began(at: here, time: 13)
        touches.lifted(tap, time: 13.1)
        #expect(touches.isNoTap(touches.claim(at: near, time: 14)), "the press, not the link's touch")
        #expect(!touches.isNoTap(touches.claim(at: here, time: 14.1)), "the tap")
    }

    @Test func aStaleTouchNearbyLosesToAnExactOne() {
        // A long press on a link (no report), then a quick tap two points off it: the tap's report takes the tap.
        var touches = HeldTouches()
        let link = touches.began(at: here, time: 10)
        touches.lifted(link, time: 11.5)
        let off = CGPoint(x: here.x + 2, y: here.y + 1)
        let tap = touches.began(at: off, time: 12)
        touches.lifted(tap, time: 12.1)
        #expect(!touches.isNoTap(touches.claim(at: off, time: 12.2)))
    }

    @Test func aTouchThatDraggedIsNoTap() {
        // A finger that drifted on the glass past a drag's distance, however slowly, is no tap: the page's own reports
        // of a slow drift can each move less than its slop.
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.dragged(glass)
        touches.lifted(glass, time: 10.2)
        #expect(touches.isNoTap(touches.claim(at: here, time: 10.3)))
    }

    @Test func oldTouchesAreForgotten() {
        var touches = HeldTouches()
        let glass = touches.began(at: here, time: 10)
        touches.lifted(glass, time: 11.2)
        #expect(touches.claim(at: here, time: 11.2 + HeldTouches.keepSeconds + 1) == nil)
    }
}

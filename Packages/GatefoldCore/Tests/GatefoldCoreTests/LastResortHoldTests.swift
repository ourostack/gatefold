import Testing
@testable import GatefoldCore

/// The last resort's hold on a chapter that never placed: what each send means while it holds, when his turns are its
/// own, and where its reload is placed. The third review of gatefold#821 found these drifting apart as four flags: his
/// newer place in the chapter was lost, a trip's resend after the reload timed out ended his turns, a turn back past the
/// chapter's edge wasn't watched, and another page in front was still taken for the last resort's.
@Suite struct LastResortHoldTests {
    final class Navigator {}
    final class Web {}
    typealias Hold = LastResortHold<Navigator, Web, String>

    let navigator = Navigator()
    let web = Web()

    private func hold(reloading: Bool = true) -> Hold {
        Hold(file: "h-9", navigator: navigator, jump: "h-9 #anchor", reloading: reloading)
    }

    /// The Contents trip sends the page to his place again while it waits: nothing new, and the reload goes on.
    @Test func theTripsOwnResendIsNothingNew() {
        var h = hold()
        #expect(h.send(to: "h-9 #anchor", file: "h-9", inFront: navigator) == .resend)
        #expect(h.place == "h-9 #anchor")
        #expect(h.reloads)
        #expect(h.reloadPlace(turned: nil) == nil, "the reload is already prepared at his anchor")
    }

    /// His newer jump into the chapter (a search hit, a bookmark, the scrubber): the page shown moves there, and the
    /// reload is placed there, or at the page he turns to after it.
    @Test func hisNewerPlaceInTheChapterMovesThePageAndTheReload() {
        var h = hold()
        #expect(h.send(to: "h-9 @0.8", file: "h-9", inFront: navigator) == .moves)
        #expect(h.place == "h-9 @0.8")
        #expect(h.reloads)
        #expect(h.reloadPlace(turned: nil) == "h-9 @0.8")
        #expect(h.reloadPlace(turned: "h-9 @0.85") == "h-9 @0.85", "the page he turned to after it")
        #expect(h.send(to: "h-9 @0.8", file: "h-9", inFront: navigator) == .resend, "its own trip's resend")
    }

    /// A jump to another chapter ends the hold, and is watched whatever the navigator says: its place is the chapter
    /// before the last resort's (the reports were lost).
    @Test func anotherChapterEndsTheHoldAndIsWatched() {
        var h = hold()
        #expect(h.send(to: "h-3 #x", file: "h-3", inFront: navigator) == .leaves(watched: true))
    }

    /// Another page in front (a Cloud catch-up swapped in its own): the hold is over, and that page's own reports
    /// stand, so its jumps go as usual.
    @Test func anotherPageInFrontEndsTheHold() {
        var h = hold()
        h.shown(web)
        let other = Navigator()
        #expect(h.send(to: "h-9 #anchor", file: "h-9", inFront: other) == .leaves(watched: false))
        #expect(!h.canTurn(onScreen: web, inFront: other, leftToRight: true))
    }

    /// The reload never loaded: the chapter stays shown and his turns stay its own, so the trip's next resend is nothing
    /// new and doesn't hand his turns to the navigator that never placed it.
    @Test func afterTheReloadEndsTheChapterIsStillHeld() {
        var h = hold()
        h.shown(web)
        h.reloadEnded()
        #expect(!h.reloads)
        #expect(h.send(to: "h-9 #anchor", file: "h-9", inFront: navigator) == .resend)
        #expect(h.canTurn(onScreen: web, inFront: navigator, leftToRight: true))
    }

    /// A last resort shown by the watch after a reload holds the chapter with no reload of its own.
    @Test func aLastResortWithNoReload() {
        let h = hold(reloading: false)
        #expect(!h.reloads)
    }

    /// His turn past the chapter's edge leaves it: his turns are no longer its own, its reload is over, and the jump to
    /// the next chapter is watched, even into the chapter the navigator still names.
    @Test func aTurnPastTheEdgeLeavesAndTheNextJumpIsWatched() {
        var h = hold()
        h.shown(web)
        h.turnedPast()
        #expect(!h.reloads)
        #expect(!h.canTurn(onScreen: web, inFront: navigator, leftToRight: true))
        var back = h
        #expect(back.send(to: "h-8 @end", file: "h-8", inFront: navigator) == .leaves(watched: true))
        #expect(h.send(to: "h-9 #anchor", file: "h-9", inFront: navigator) == .leaves(watched: true))
    }

    /// His turns are the last resort's only while its own page is in view, in its navigator, in a left-to-right book. A
    /// look that finds it out of view doesn't end the hold: the reload is still placed at the page he turned to.
    @Test func itTurnsOnlyItsOwnPageInViewLeftToRight() {
        var h = hold()
        #expect(!h.canTurn(onScreen: web, inFront: navigator, leftToRight: true), "nothing shown yet")
        h.shown(web)
        #expect(h.canTurn(onScreen: web, inFront: navigator, leftToRight: true))
        #expect(!h.canTurn(onScreen: Web(), inFront: navigator, leftToRight: true))
        #expect(!h.canTurn(onScreen: nil, inFront: navigator, leftToRight: true))
        #expect(h.canTurn(onScreen: web, inFront: navigator, leftToRight: true), "back in view, its own again")
        #expect(!h.canTurn(onScreen: web, inFront: navigator, leftToRight: false), "a right-to-left book turns as usual")
        #expect(h.web === web)
    }
}

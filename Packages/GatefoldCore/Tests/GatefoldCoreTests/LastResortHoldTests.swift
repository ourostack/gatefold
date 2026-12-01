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
        #expect(h.send(to: "h-9 #anchor", file: "h-9", resend: true, inFront: navigator, onScreen: nil) == .resend, "before the page is shown")
        h.shown(web)
        #expect(h.send(to: "h-9 #anchor", file: "h-9", resend: true, inFront: navigator, onScreen: web) == .resend)
        #expect(h.place == "h-9 #anchor")
        #expect(h.reloads)
        #expect(h.reloadPlace(turned: nil) == nil, "the reload is already prepared at his anchor")
    }

    /// His newer jump into the chapter (a search hit, a bookmark, the scrubber): the page shown moves there, and the
    /// reload is placed there, or at the page he turns to after it.
    @Test func hisNewerPlaceInTheChapterMovesThePageAndTheReload() {
        var h = hold()
        h.shown(web)
        #expect(h.send(to: "h-9 @0.8", file: "h-9", resend: false, inFront: navigator, onScreen: web) == .moves)
        #expect(h.place == "h-9 @0.8")
        #expect(h.reloads)
        #expect(h.reloadPlace(turned: nil) == "h-9 @0.8")
        #expect(h.reloadPlace(turned: "h-9 @0.85") == "h-9 @0.85", "the page he turned to after it")
        #expect(h.send(to: "h-9 @0.3", file: "h-9", resend: true, inFront: navigator, onScreen: web) == .resend, "its own trip's resend")
        #expect(h.place == "h-9 @0.8")
    }

    /// A jump to another chapter ends the hold, and is watched whatever the navigator says: its place is the chapter
    /// before the last resort's (the reports were lost).
    @Test func anotherChapterEndsTheHoldAndIsWatched() {
        var h = hold()
        h.shown(web)
        #expect(h.send(to: "h-3 #x", file: "h-3", resend: false, inFront: navigator, onScreen: web) == .leaves(watched: true))
    }

    /// Another page in front (a Cloud catch-up swapped in its own): the hold is over, and that page's own reports
    /// stand, so its jumps go as usual.
    @Test func anotherPageInFrontEndsTheHold() {
        var h = hold()
        h.shown(web)
        let other = Navigator()
        #expect(h.send(to: "h-9 #anchor", file: "h-9", resend: true, inFront: other, onScreen: web) == .leaves(watched: false))
        #expect(!h.canTurn(onScreen: web, inFront: other, leftToRight: true))
    }

    /// The reload never loaded: the chapter stays shown and his turns stay its own, so the trip's next resend is nothing
    /// new and doesn't hand his turns to the navigator that never placed it.
    @Test func afterTheReloadEndsTheChapterIsStillHeld() {
        var h = hold()
        h.shown(web)
        h.reloadEnded()
        #expect(!h.reloads)
        #expect(h.send(to: "h-9 #anchor", file: "h-9", resend: true, inFront: navigator, onScreen: web) == .resend)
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
        #expect(back.send(to: "h-8 @end", file: "h-8", resend: false, inFront: navigator, onScreen: nil) == .leaves(watched: true))
        #expect(h.send(to: "h-9 #anchor", file: "h-9", resend: true, inFront: navigator, onScreen: nil) == .leaves(watched: true),
                "a resend of the chapter he left is a jump of its own")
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

    /// His jump into the chapter while its page isn't shown yet, or is no longer in view (he turned out of it some other
    /// way): the hold has no page to move, so it ends and the jump is watched as any other.
    @Test func withNoPageInViewHisJumpEndsTheHold() {
        var unshown = hold()
        #expect(unshown.send(to: "h-9 @0.8", file: "h-9", resend: false, inFront: navigator, onScreen: nil) == .leaves(watched: true))
        var away = hold()
        away.shown(web)
        #expect(away.send(to: "h-9 @0.8", file: "h-9", resend: false, inFront: navigator, onScreen: Web()) == .leaves(watched: true))
        #expect(away.send(to: "h-9 @0.8", file: "h-9", resend: false, inFront: navigator, onScreen: nil) == .leaves(watched: true))
    }

    /// He chooses the place he first jumped to again (the same Contents entry, after turning on): a move of his, not
    /// the trip's resend, so the page goes back there. Only the caller can tell the two apart.
    @Test func hisSamePlaceAgainIsAMoveNotAResend() {
        var h = hold()
        h.shown(web)
        #expect(h.send(to: "h-9 #anchor", file: "h-9", resend: false, inFront: navigator, onScreen: web) == .moves)
        #expect(h.reloadPlace(turned: nil) == nil, "the reload is prepared there already")
    }

    /// The reload is placed at his place as it is swapped in, and a newer place that comes while it goes there is gone
    /// to as well (`LastResort.place`): he saw the page move there, and the swap mustn't put it back.
    @Test func theReloadGoesOnToANewerPlaceThatCameWhileItWent() async {
        var place: String? = "h-9 @0.2"
        var sent: [String] = []
        let placed = await LastResort.place({ place }, go: { p in
            sent.append(p)
            if p == "h-9 @0.2" { place = "h-9 @0.8" }
            return true
        }, stillWanted: { true })
        #expect(sent == ["h-9 @0.2", "h-9 @0.8"])
        #expect(placed == "h-9 @0.8")
        var none: [String] = []
        #expect(await LastResort.place({ String?.none }, go: { none.append($0); return true }, stillWanted: { true }) == nil)
        #expect(none.isEmpty)
        var gone: [String] = []
        #expect(await LastResort.place({ "h-9 @0.2" }, go: { gone.append($0); return true }, stillWanted: { false }) == nil)
        #expect(gone.isEmpty, "not wanted: nothing is sent")
    }
}

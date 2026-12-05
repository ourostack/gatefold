import Foundation
import Testing
@testable import GatefoldCore

/// Long presses are counted for counts-only telemetry: a press the glass held a long press's time without dragging,
/// on words, and whether the page then held a selection. On CI a first long press sometimes selected nothing and was
/// taken for a tap (main run 47035371719); these counts say how often a reader's press is dropped.
struct LongPressesTests {
    @Test func aTouchIsAPressOnlyIfHeldLongEnoughWithoutDragging() {
        #expect(LongPresses.isPress(heldFor: TurnZoneCatch.longPress, dragged: false))
        #expect(LongPresses.isPress(heldFor: 1.2, dragged: false))
        #expect(!LongPresses.isPress(heldFor: TurnZoneCatch.longPress - 0.01, dragged: false))
        #expect(!LongPresses.isPress(heldFor: 1.2, dragged: true))
    }

    @Test func pressesOnWordsCountTheirDropsAndTheFirstSinceLaunchApart() {
        var presses = LongPresses()
        presses.add(.dropped, firstSinceLaunch: true)
        presses.add(.selected, firstSinceLaunch: false)
        presses.add(.selected, firstSinceLaunch: false)
        presses.add(.dropped, firstSinceLaunch: false)
        presses.add(.offWords, firstSinceLaunch: false)
        let counts = presses.take()
        #expect(counts.total == 4)
        #expect(counts.dropped == 2)
        #expect(counts.firstTotal == 1)
        #expect(counts.firstDropped == 1)
        #expect(counts.offWords == 1)
        #expect(!counts.isEmpty)
    }

    @Test func aPressOffTheWordsIsNoPressOnWords() {
        var presses = LongPresses()
        presses.add(.offWords, firstSinceLaunch: true)
        let counts = presses.take()
        #expect(counts.total == 0)
        #expect(counts.firstTotal == 0)
        #expect(counts.offWords == 1)
        #expect(!counts.isEmpty, "a press off the words is still sent")
    }

    @Test func takeHandsBackWhatIsCountedAndStartsAfresh() {
        var presses = LongPresses()
        #expect(presses.take().isEmpty)
        presses.add(.selected, firstSinceLaunch: false)
        #expect(presses.take().total == 1)
        #expect(presses.take().isEmpty)
    }

    @Test func pressesWhoseWebKitRecognizersWereNotFoundAreCounted() {
        var presses = LongPresses()
        presses.add(.selected, firstSinceLaunch: true)
        presses.recognizersNotFound()
        presses.add(.dropped, firstSinceLaunch: false)
        presses.recognizersNotFound()
        let counts = presses.take()
        #expect(counts.recognizersNotFound == 2)
        #expect(presses.take().recognizersNotFound == 0)
    }

    @Test func aSelectedPressGivenTheReadersMenuLateIsCounted() {
        var presses = LongPresses()
        presses.add(.selected, firstSinceLaunch: true)
        presses.lateMenuOffered()
        #expect(presses.take().lateMenuOffered == 1)
        #expect(presses.take().lateMenuOffered == 0)
    }

    /// A press whose page held a selection and had no menu after the reader's wait, given the reader's menu by the
    /// last look (`PressRecovery.postcheck`), is counted apart, so device counts show how often that net catches one.
    @Test func aMenuOfferedByTheLastLookIsCountedApart() {
        var presses = LongPresses()
        presses.add(.selected, firstSinceLaunch: true)
        presses.menuOfferedByPostcheck()
        let counts = presses.take()
        #expect(counts.menuOfferedByPostcheck == 1)
        #expect(counts.lateMenuOffered == 0)
        #expect(presses.take().menuOfferedByPostcheck == 0)
        var only = LongPresses()
        only.menuOfferedByPostcheck()
        #expect(!only.take().isEmpty)
    }

    /// A press whose menu WebKit announced but that the last look found gone, the selection still there, is counted
    /// apart and not acted on: device counts say whether an announced menu is ever dropped (gatefold#1005).
    @Test func anAnnouncedMenuMissingAtTheLastLookIsCountedApart() {
        var presses = LongPresses()
        presses.announcedMenuMissingAtLastLook()
        let counts = presses.take()
        #expect(counts.announcedMenuMissingAtLastLook == 1)
        #expect(!counts.isEmpty, "a summary with only this count is still sent")
        #expect(presses.take().announcedMenuMissingAtLastLook == 0)
    }

    @Test func aRecoveredPressIsCountedWithTheDropped() {
        var presses = LongPresses()
        presses.add(.dropped, firstSinceLaunch: true)
        presses.recovered()
        presses.add(.dropped, firstSinceLaunch: false)
        let counts = presses.take()
        #expect(counts.dropped == 2)
        #expect(counts.recovered == 1)
        #expect(presses.take().recovered == 0)
    }
}

/// A long press WebKit dropped is recovered by the reader: the word under it is selected and its menu offered. Only a
/// dropped press on words, never under VoiceOver (whose own selection is another path), never with the controls up, a
/// panel over the page or a turn under way. A press WebKit's own selection began on is given time for that selection
/// first, so the reader never shows a second one beside it.
struct PressRecoveryTests {
    private let still = PressRecovery.Scene(voiceOver: false, controlsUp: false, panelOver: false, turning: false)

    @Test func onlyADroppedPressIsRecovered() {
        #expect(PressRecovery.decide(.dropped, webKitBegan: false, waited: false, liftLate: 0, scene: still) == .recover)
        #expect(PressRecovery.decide(.selected, webKitBegan: false, waited: false, liftLate: 0, scene: still) == .leave)
        #expect(PressRecovery.decide(.offWords, webKitBegan: false, waited: false, liftLate: 0, scene: still) == .leave)
    }

    @Test func notUnderVoiceOverNorWithAnythingElseUnderWay() {
        let scenes = [
            PressRecovery.Scene(voiceOver: true, controlsUp: false, panelOver: false, turning: false),
            PressRecovery.Scene(voiceOver: false, controlsUp: true, panelOver: false, turning: false),
            PressRecovery.Scene(voiceOver: false, controlsUp: false, panelOver: true, turning: false),
            PressRecovery.Scene(voiceOver: false, controlsUp: false, panelOver: false, turning: true),
        ]
        for scene in scenes {
            #expect(PressRecovery.decide(.dropped, webKitBegan: false, waited: false, liftLate: 0, scene: scene) == .leave)
            #expect(PressRecovery.decide(.dropped, webKitBegan: true, waited: true, liftLate: 0, scene: scene) == .leave)
        }
    }

    /// A new iOS can rename or rebuild WebKit's selection recognizers, and the reader then can't hear WebKit's press
    /// begin. Not knowing, it waits for WebKit's selection as if the press had begun, then recovers.
    @Test func aPressWhoseWebKitRecognizersWereNotFoundWaitsThenRecovers() {
        #expect(PressRecovery.decide(.dropped, webKitBegan: nil, waited: false, liftLate: 0, scene: still) == .waitForWebKit)
        #expect(PressRecovery.decide(.dropped, webKitBegan: nil, waited: true, liftLate: 0, scene: still) == .recover)
        #expect(PressRecovery.decide(.selected, webKitBegan: nil, waited: true, liftLate: 0, scene: still) == .leave)
    }

    /// With main held past the lift, WebKit's selection can come with no menu: the page holds the word, and nothing
    /// offers Highlight (probe run 47109426924, `-GatefoldDropLongPress late`). A selected press whose lift reached the
    /// app late has WebKit's own menu offered for it; one heard on time is WebKit's to finish.
    @Test func aSelectedPressWhoseLiftCameLateHasAMenuOffered() {
        let late = PressRecovery.lateLift
        #expect(PressRecovery.decide(.selected, webKitBegan: true, waited: false, liftLate: late, scene: still) == .offerMenu)
        #expect(PressRecovery.decide(.selected, webKitBegan: nil, waited: false, liftLate: late, scene: still) == .offerMenu)
        #expect(PressRecovery.decide(.selected, webKitBegan: true, waited: false, liftLate: late - 0.01, scene: still) == .leave)
        let voiceOver = PressRecovery.Scene(voiceOver: true, controlsUp: false, panelOver: false, turning: false)
        #expect(PressRecovery.decide(.selected, webKitBegan: true, waited: false, liftLate: late, scene: voiceOver) == .leave)
        #expect(PressRecovery.decide(.offWords, webKitBegan: true, waited: false, liftLate: late, scene: still) == .leave)
        // Above every lift a press without main's hold reached the app by (34 ms at most in probe runs 47116189297 and
        // 47131634798), below the earliest at which WebKit lost its menu there (141 ms).
        #expect(PressRecovery.lateLift == 0.1)
        // Past the latest WebKit's own menu came after a first press's lift there (1081 ms after the reader heard the
        // lift, in 47131634798), so the reader's is never offered over WebKit's still on its way.
        #expect(PressRecovery.webKitMenuWait == 1.5)
    }

    /// The last look (gatefold run 47317088908): WebKit selected, the lift was heard 121 ms late, and no menu came and
    /// none was offered, the decision having ended with no line in the log. Whatever the decision was, once
    /// `postcheckWait` has passed, a page holding a selection with no edit menu up, and nothing else on screen, gets the
    /// reader's menu. After WebKit's own wait and the late lift's, so the two menus never both come.
    @Test func theLastLookOffersAMenuForASelectionLeftWithoutOne() {
        #expect(PressRecovery.postcheck(pageHoldsSelection: true, menuCame: false, scene: still))
        #expect(!PressRecovery.postcheck(pageHoldsSelection: true, menuCame: true, scene: still), "a menu is up")
        #expect(!PressRecovery.postcheck(pageHoldsSelection: false, menuCame: false, scene: still), "nothing selected")
        for scene in [
            PressRecovery.Scene(voiceOver: true, controlsUp: false, panelOver: false, turning: false),
            PressRecovery.Scene(voiceOver: false, controlsUp: true, panelOver: false, turning: false),
            PressRecovery.Scene(voiceOver: false, controlsUp: false, panelOver: true, turning: false),
            PressRecovery.Scene(voiceOver: false, controlsUp: false, panelOver: false, turning: true),
        ] {
            #expect(!PressRecovery.postcheck(pageHoldsSelection: true, menuCame: false, scene: scene))
        }
    }

    /// The decision's waits chain: a dropped press waits `webKitWait` for WebKit's selection, and if the selection came
    /// with a late lift, `webKitMenuWait` more for WebKit's menu, each wait then asking the page (a JS round trip). The
    /// last look comes after the whole chain, by a margin for those round trips, so it never offers a menu as the
    /// chain's end is about to (gatefold#1005's review).
    @Test func theLastLookComesAfterTheDecisionsWaitsChained() {
        let chain = PressRecovery.webKitWait + PressRecovery.webKitMenuWait
        #expect(PressRecovery.postcheckWait >= chain + PressRecovery.postcheckMargin)
        #expect(PressRecovery.postcheckMargin >= 0.4, "two JS round trips on a loaded runner")
        #expect(PressRecovery.postcheckWait <= 3, "the menu still answers the press")
    }

    /// One press's menu is offered by one path at a time, and by none once a menu came for it: the late lift's
    /// (`offerMenu`), the dropped press's (`recover`) and the last look (`postcheck`) each claim the offer first.
    /// Without this, the late lift's wait ending just after the last look offered the reader's menu again: a re-shown
    /// menu, and the press counted as both `late_menu_offered` and `menu_offered_by_postcheck` (gatefold#1005's review).
    @Test func aPressesMenuIsOfferedByOnePathOnly() {
        var offers = PressRecovery.MenuOffers()
        let claimed1 = offers.claim(press: 1, pressedAt: 10)
        #expect(claimed1, "the last look claims it")
        #expect(offers.menuCame(press: 1, pressedAt: 10), "a menu being offered for this press has come")
        let claimed2 = offers.claim(press: 1, pressedAt: 10)
        #expect(!claimed2, "the late lift's path stands down while the last look offers")
        offers.finish(press: 1, offeredAt: 13)
        let claimed3 = offers.claim(press: 1, pressedAt: 10)
        #expect(!claimed3, "and after it: the reader's menu came")
        let claimed4 = offers.claim(press: 2, pressedAt: 20)
        #expect(claimed4, "the next press is its own")
    }

    @Test func noPathOffersAMenuOnceWebKitsCame() {
        var offers = PressRecovery.MenuOffers()
        offers.came(at: 11, webKit: true)
        #expect(offers.menuCame(press: 1, pressedAt: 10))
        let claimed5 = offers.claim(press: 1, pressedAt: 10)
        #expect(!claimed5, "WebKit's menu came since the press began")
        let claimed6 = offers.claim(press: 2, pressedAt: 12)
        #expect(claimed6, "a menu before the press began is another press's")
    }

    /// The last look measures, and doesn't act on, a menu WebKit announced that isn't up: the selection is still there,
    /// no edit menu is on screen, and nothing else is. Acting on it would bring back a menu after he chose Copy from
    /// WebKit's, whose touch the reader doesn't see.
    @Test func theLastLookCountsAnAnnouncedMenuThatIsMissing() {
        #expect(PressRecovery.announcedMenuMissing(pageHoldsSelection: true, webKitAnnounced: true, menuOnScreen: false,
                                                   scene: still))
        #expect(!PressRecovery.announcedMenuMissing(pageHoldsSelection: true, webKitAnnounced: true, menuOnScreen: true,
                                                    scene: still), "the menu is up")
        #expect(!PressRecovery.announcedMenuMissing(pageHoldsSelection: false, webKitAnnounced: true, menuOnScreen: false,
                                                    scene: still), "the selection went with the menu")
        #expect(!PressRecovery.announcedMenuMissing(pageHoldsSelection: true, webKitAnnounced: false, menuOnScreen: false,
                                                    scene: still), "no announcement: the last look offers its own")
        let controls = PressRecovery.Scene(voiceOver: false, controlsUp: true, panelOver: false, turning: false)
        #expect(!PressRecovery.announcedMenuMissing(pageHoldsSelection: true, webKitAnnounced: true, menuOnScreen: false,
                                                    scene: controls))
    }

    /// Only WebKit's announcement is measured: a press the reader offered its own menu for, or is offering one now, is not.
    @Test func webKitsAnnouncementIsKeptApartFromTheReadersMenu() {
        var offers = PressRecovery.MenuOffers()
        offers.came(at: 11, webKit: true)
        #expect(offers.onlyWebKitAnnounced(press: 1, pressedAt: 10))
        #expect(!offers.onlyWebKitAnnounced(press: 2, pressedAt: 12), "an announcement before the press began")
        offers.came(at: 13, webKit: false)
        #expect(!offers.onlyWebKitAnnounced(press: 1, pressedAt: 10), "the reader's menu came too")
        var offering = PressRecovery.MenuOffers()
        offering.came(at: 21, webKit: true)
        let claimed = offering.claim(press: 3, pressedAt: 22)
        #expect(claimed)
        #expect(!offering.onlyWebKitAnnounced(press: 3, pressedAt: 20), "the reader is offering one now")
    }

    @Test func anOfferThatFoundNoWordLeavesThePressFreeForTheNextPath() {
        var offers = PressRecovery.MenuOffers()
        let claimed7 = offers.claim(press: 1, pressedAt: 10)
        #expect(claimed7)
        offers.finish(press: 1, offeredAt: nil)
        #expect(!offers.menuCame(press: 1, pressedAt: 10))
        let claimed8 = offers.claim(press: 1, pressedAt: 10)
        #expect(claimed8)
    }

    @Test func aPressWebKitBeganOnWaitsForItsSelectionOnce() {
        #expect(PressRecovery.decide(.dropped, webKitBegan: true, waited: false, liftLate: 0, scene: still) == .waitForWebKit)
        #expect(PressRecovery.decide(.dropped, webKitBegan: true, waited: true, liftLate: 0, scene: still) == .recover)
        #expect(PressRecovery.decide(.selected, webKitBegan: true, waited: true, liftLate: 0, scene: still) == .leave,
                "WebKit's selection came in the wait")
        #expect(PressRecovery.webKitWait > 0.35 && PressRecovery.webKitWait < 1)
    }
}

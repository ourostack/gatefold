#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif
import Testing
@testable import GatefoldCore

/// A tap in a turn zone is caught before WebKit's own tap, which made the page's web view first responder on every
/// tap's turn: 590 ms of main's time over six turns on CI's iPad (gatefold probe run 46350457539's profile). The page
/// keeps every tap that is its own: a link, a highlight, a selection's dismissal, the middle's controls, and VoiceOver.
@Suite struct TurnZoneCatchTests {
    private let width: CGFloat = 466
    private let link = CGRect(x: 400, y: 300, width: 40, height: 20)

    private func verdict(_ x: CGFloat, _ y: CGFloat = 200, map: TurnZoneCatch.HitMap? = nil, key: String? = "p1",
                         selecting: Bool = false, voiceOver: Bool = false, scrolling: Bool = false) -> TurnZoneCatch.Verdict {
        TurnZoneCatch.verdict(at: CGPoint(x: x, y: y), viewWidth: width, spread: false,
                              map: map ?? .init(key: "p1", rects: [link]), key: key,
                              selecting: selecting, voiceOver: voiceOver, scrolling: scrolling)
    }

    @Test func aTapInATurnZoneIsCaught() {
        #expect(verdict(450) == .caught)
        #expect(verdict(10) == .caught)
    }

    @Test func theMiddleIsThePages() {
        #expect(verdict(233) == .page(.middle))
    }

    /// A link the finger lands on still opens, with a finger's slop around it.
    @Test func aLinkInATurnZoneIsThePages() {
        #expect(verdict(420, 310) == .page(.link))
        #expect(verdict(450, 325) == .page(.link), "within a finger's slop of the link")
        #expect(verdict(450, 360) == .caught, "well clear of the link")
    }

    /// A map read on another page, or none yet, says nothing about this one: the page keeps the tap.
    @Test func aMapFromAnotherPageIsNoMap() {
        #expect(verdict(450, key: "p2") == .page(.noMap))
        #expect(verdict(450, key: nil) == .page(.noMap))
        let none = TurnZoneCatch.verdict(at: CGPoint(x: 450, y: 200), viewWidth: width, spread: false, map: nil, key: "p1",
                                         selecting: false, voiceOver: false, scrolling: false)
        #expect(none == .page(.noMap))
    }

    /// A tap on a selection lets it go, as it did.
    @Test func aSelectionKeepsItsTap() {
        #expect(verdict(450, selecting: true) == .page(.selection))
    }

    /// VoiceOver's activation goes the way it always has.
    @Test func voiceOverKeepsEveryTap() {
        #expect(verdict(450, voiceOver: true) == .page(.voiceOver))
    }

    @Test func aScrollingPageTurnsNothing() {
        #expect(verdict(450, scrolling: true) == .page(.scrolling))
    }

    /// A press held as long as a long press is WebKit's (a selection, a link's menu), never a caught tap: probe run
    /// 46368631650 caught a 1.2 s press that selected words.
    @Test func aLongPressIsNoTap() {
        #expect(TurnZoneCatch.isTap(heldFor: 0.1))
        #expect(TurnZoneCatch.isTap(heldFor: 0.49))
        #expect(!TurnZoneCatch.isTap(heldFor: 0.5))
        #expect(!TurnZoneCatch.isTap(heldFor: 1.2))
    }
}

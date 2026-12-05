#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif
import Testing
@testable import GatefoldCore

/// Where the sign-in tab stands while he reads (gatefold#654, #660): in the running head's band, clear of the camera
/// and of every line, and only where no band holds it does it float at the top centre.
@Suite("Sign-in tab place")
struct SignInTabPlaceTests {
    /// The half-open Duo on its side, stood on a table (the hunt at 617eeb37: window 669 x 951).
    private let duoTall = CGSize(width: 669, height: 951)
    private let fold = FoldRegion(frame: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: false)
    private let tabHeight: CGFloat = 26

    private func place(_ layout: ReaderLayout, camera: CGRect? = nil, textTop: CGFloat = 70, headBand: CGFloat = 40,
                       scrolling: Bool = false) -> (frame: CGRect, alignment: SignInTabPlace.Alignment) {
        SignInTabPlace.place(layout: layout, camera: camera, textTop: textTop, headBand: headBand, scrolling: scrolling,
                             screenWidth: layout.pageFrame.maxX, slipTop: 50, tabHeight: tabHeight)
    }

    /// Tabletop's page fills the screen now, so the tab takes the head band at its top as on a flat single page, not
    /// the floating place it had while a deck held the lower half (#638).
    @Test func onATabletopPageItStandsInTheHeadBandAsOnASinglePage() {
        let tabletop = ReaderLayoutResolver.resolve(.init(containerSize: duoTall, division: fold, hinge: .partiallyOpen(angleDegrees: 110)))
        let single = ReaderLayoutResolver.resolve(.init(containerSize: duoTall))
        #expect(tabletop.posture == .tabletop)
        let atTable = place(tabletop)
        #expect(atTable.frame == CGRect(x: 48, y: 0, width: 669 - 96, height: 40))
        #expect(atTable.alignment == .center)
        #expect(atTable.frame == place(single).frame)
    }

    /// Beside the camera, on the side with more room, at the leading edge, when the camera's band is clear of the text.
    @Test func besideACameraItTakesTheCamerasBandOnTheWiderSide() {
        let tabletop = ReaderLayoutResolver.resolve(.init(containerSize: duoTall, division: fold, hinge: .partiallyOpen(angleDegrees: 110)))
        let camera = CGRect(x: 200, y: 10, width: 80, height: 30)
        let at = place(tabletop, camera: camera, textTop: 70)
        #expect(at.alignment == .leading)
        #expect(at.frame == CGRect(x: 280 + 14, y: 10, width: 669 - 24 - (280 + 14), height: 30))
    }

    /// A band the system reports across the whole top (the iPad's) leaves no room beside it, so the tab stands in the
    /// page's head band, centred, as the running head does.
    @Test func aBandAcrossTheTopIsNoCameraToStandBeside() {
        let single = ReaderLayoutResolver.resolve(.init(containerSize: duoTall))
        let band = CGRect(x: 0, y: 0, width: 669, height: 32)
        let at = place(single, camera: band, textTop: 70)
        #expect(at.frame == CGRect(x: 48, y: 0, width: 669 - 96, height: 40))
        #expect(at.alignment == .center)
    }

    /// On a spread, it stands in the last page's head band.
    @Test func onASpreadItTakesTheLastPagesHeadBand() {
        let wide = CGSize(width: 951, height: 545)
        let spreadFold = FoldRegion(frame: CGRect(x: 475.5, y: 0, width: 0, height: 545), isActive: false)
        let spread = ReaderLayoutResolver.resolve(.init(containerSize: wide, division: spreadFold, hinge: .fullyOpen))
        let at = place(spread)
        #expect(at.frame == CGRect(x: 475.5 + 48, y: 0, width: 951 - 475.5 - 96, height: 40))
        #expect(at.alignment == .center)
    }

    /// A scrolling page, or a head band too small for it, has no band: it floats at the top centre.
    @Test func withNoBandItFloatsAtTheTopCentre() {
        let tabletop = ReaderLayoutResolver.resolve(.init(containerSize: duoTall, division: fold, hinge: .partiallyOpen(angleDegrees: 110)))
        let floating = CGRect(x: 254.5, y: 50, width: 160, height: 44)
        #expect(place(tabletop, scrolling: true).frame == floating)
        #expect(place(tabletop, headBand: 29).frame == floating)
        #expect(place(tabletop, headBand: 30).frame.minY == 0)
    }
}

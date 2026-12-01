#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif
import Testing
@testable import GatefoldCore

/// The reader's first layout is the one its page is first sized to: a pass that measured nothing places no page, and
/// nothing animates before the page shows, so the page is sized once before it has a place to keep (gatefold#742).
struct FirstLayoutTests {
    private func layout(_ width: CGFloat, _ height: CGFloat) -> ReaderLayout {
        ReaderLayout(posture: .single, pageFrame: CGRect(x: 0, y: 46.3, width: width, height: height), gutter: nil, columns: .one, spineShadow: 0)
    }

    @Test func aPassThatMeasuredNothingPlacesNoPage() {
        #expect(!layout(0, 0).isMeasured)
        #expect(!layout(466, 0).isMeasured)
        #expect(!layout(0, 678).isMeasured)
        #expect(layout(466, 678).isMeasured)
    }

    @Test func theFirstRealSizeAfterAnEmptyPassIsNotAnimated() {
        #expect(!layout(466, 678).animates(from: layout(0, 0), pageShown: true))
        #expect(!layout(466, 678).animates(from: layout(0, 0), pageShown: false))
    }

    @Test func nothingAnimatesBeforeThePageShows() {
        // The Duo's camera band arrives a moment after the size: the page is not yet up, so it is placed at once.
        #expect(!layout(466, 631.667).animates(from: layout(466, 678), pageShown: false))
    }

    @Test func aChangeOnAPageHeCanSeeAnimates() {
        #expect(layout(466, 631.667).animates(from: layout(466, 678), pageShown: true))
        #expect(layout(678, 466).animates(from: layout(466, 678), pageShown: true))
    }
}

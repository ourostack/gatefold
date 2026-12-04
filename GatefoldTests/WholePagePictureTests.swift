import CoreImage
import Testing
import UIKit
@testable import Gatefold

/// gatefold#991: a picture of the page is the web view's own snapshot when that one web view fills the page, so main
/// copies no pixels; drawing it again into a new picture held main 31 to 96 ms a turn on CI's Duo (run 47294751155).
/// Anything else (a spread's two web views, one inset or scrolled aside, a picture of another size) is drawn on the
/// paper as before, and says why.
@MainActor @Suite struct WholePagePictureTests {
    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)

    private func picture(_ size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func reason(_ parts: [(UIImage, CGRect)]) -> String? { ReaderHostController.redrawReason(parts, bounds: bounds) }

    @Test func aWebViewThatFillsThePageIsThePicture() {
        #expect(reason([(picture(bounds.size), bounds)]) == nil)
    }

    @Test func aWebViewInsetOrAsideIsDrawnOnThePaper() {
        #expect(reason([(picture(bounds.size), bounds.offsetBy(dx: 0, dy: 20))]) == "a web view not filling the page")
        #expect(reason([(picture(bounds.size), bounds.offsetBy(dx: -400, dy: 0))]) == "a web view not filling the page")
    }

    @Test func aSpreadsTwoWebViewsAreDrawnOnThePaper() {
        let half = CGSize(width: 200, height: 600)
        #expect(reason([(picture(half), CGRect(origin: .zero, size: half)),
                        (picture(half), CGRect(origin: CGPoint(x: 200, y: 0), size: half))]) == "2 web views")
    }

    @Test func aPictureOfAnotherSizeIsDrawnOnThePaper() {
        #expect(reason([(picture(CGSize(width: 200, height: 300)), bounds)]) == "a picture of another size")
    }

    @Test func aPictureWithNoBitmapIsDrawnOnThePaper() {
        let image = UIImage(ciImage: CIImage(color: .white).cropped(to: bounds))
        #expect(reason([(image, bounds)]) == "a picture with no bitmap")
    }

    @Test func noSnapshotIsDrawnFromTheScreen() {
        #expect(reason([]) == "no web view snapshot")
    }

    /// The UI test's color check reads two copies of one page the same, and a shifted copy as unlike.
    @Test func theColorCheckTellsAShiftedCopyApart() throws {
        let page = picture(bounds.size)
        let a = try #require(WholePageColors(page)), same = try #require(WholePageColors(page))
        #expect(a.difference(same).max == 0)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let shifted = UIGraphicsImageRenderer(size: bounds.size, format: format).image { ctx in
            UIColor(red: 1, green: 0.9, blue: 0.8, alpha: 1).setFill()
            ctx.fill(bounds)
        }
        #expect(try a.difference(#require(WholePageColors(shifted))).max > 8)
    }
}

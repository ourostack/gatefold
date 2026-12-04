import CoreImage
import Testing
import UIKit
@testable import Gatefold

/// gatefold#991: a turn's picture of the page beneath is the web view's own snapshot, kept where the one web view sits,
/// so main copies no pixels; drawing it again into a new picture held main 31 to 96 ms a turn on CI's Duo (run
/// 47294751155). Anything else (a spread's two web views, one scrolled past the page, a picture of another size) is
/// drawn on the paper as before, and says why.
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

    /// As on CI's iPad and Duo, where the web view sits below the running head's band and above the page number's.
    @Test func anInsetWebViewIsKeptWhereItSits() {
        let inset = CGRect(x: 0, y: 44, width: 400, height: 500)
        #expect(reason([(picture(inset.size), inset)]) == nil)
    }

    @Test func aWebViewPastThePageIsDrawnOnThePaper() {
        #expect(reason([(picture(bounds.size), bounds.offsetBy(dx: 0, dy: 20))]) == "a web view past the page")
        #expect(reason([(picture(bounds.size), bounds.offsetBy(dx: -400, dy: 0))]) == "a web view past the page")
    }

    /// The landing's checks compare a kept picture with the screen at its frame: the crop is that part, at its scale.
    @Test func aCropIsThePartAtTheFrame() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let whole = UIGraphicsImageRenderer(size: bounds.size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(bounds)
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 44, width: 400, height: 500))
        }
        let part = ReaderHostController.cropped(whole, to: CGRect(x: 0, y: 44, width: 400, height: 500))
        #expect(part.size == CGSize(width: 400, height: 500))
        #expect(part.scale == 2)
        let black = try #require(WholePageColors(picture(CGSize(width: 400, height: 500)))).difference(#require(WholePageColors(part)))
        #expect(black.max > 200)
        #expect(ReaderHostController.cropped(whole, to: nil) === whole)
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

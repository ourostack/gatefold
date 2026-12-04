import Testing
@testable import GatefoldCore

/// The block of words in a grey picture of the screen, and whether a picture of a page keeps its shape (gatefold#970).
struct InkBlockTests {
    /// A paper-white picture `width` by `height` with black ink filling `box` (x, y, width, height).
    func picture(_ width: Int, _ height: Int, ink box: (Int, Int, Int, Int)?) -> [UInt8] {
        var pixels = [UInt8](repeating: 245, count: width * height)
        if let (x0, y0, w, h) = box {
            for y in y0..<(y0 + h) { for x in x0..<(x0 + w) { pixels[y * width + x] = 20 } }
        }
        return pixels
    }

    @Test func theBlockIsTheBoxAroundTheInk() {
        let ratio = InkBlock.ratio(gray: picture(300, 400, ink: (60, 80, 180, 300)), width: 300, height: 400)
        #expect(ratio == 0.6)
    }

    @Test func aPictureWithNoInkIsBlank() {
        #expect(InkBlock.ratio(gray: picture(300, 400, ink: nil), width: 300, height: 400) == nil)
    }

    /// The running head's grey is lighter than the ink: it isn't counted in the block.
    @Test func greyLighterThanInkIsNotInk() {
        var pixels = picture(300, 400, ink: (60, 80, 180, 300))
        for x in 0..<300 { pixels[10 * 300 + x] = 130; pixels[11 * 300 + x] = 130 }
        #expect(InkBlock.ratio(gray: pixels, width: 300, height: 400) == 0.6)
    }

    /// The probe's screenshots: 0.600 upright, 1.381 stretched into the turned screen.
    @Test func aStretchedPageDoesNotKeepItsShape() {
        #expect(!InkBlock.keepsShape(1.381, of: 0.600))
        #expect(InkBlock.keepsShape(0.62, of: 0.600))
        #expect(!InkBlock.keepsShape(0.66, of: 0.600))
    }
}

#if canImport(CoreGraphics)
import CoreGraphics

/// A picture of the screen measured as the screen shows it: one grey pixel a point, the home indicator left out
/// (gatefold#970, fix-verify run 47333848734: a 400-pixel copy of the turned iPad's correct picture found no ink, and a
/// black home indicator stretched the block to the screen's bottom).
struct InkBlockScreenTests {
    /// The turned iPad, 1376 by 1032 points: a column 536 points wide of thin lines of words, 1 point tall and ink-grey,
    /// one every 6 points from 80 down to 896, so 817 tall.
    func column(_ ctx: CGContext, _ rect: CGRect) {
        ctx.setFillColor(gray: 0.96, alpha: 1)
        ctx.fill(rect)
        ctx.setFillColor(gray: 0.25, alpha: 1)
        var y = 80.0
        while y <= 896 {
            ctx.fill(CGRect(x: 420, y: y, width: 536, height: 1))
            y += 6
        }
    }

    @Test func thinWordsOnTheTurnedScreenAreInk() throws {
        let ratio = try #require(InkBlock.ratio(points: CGSize(width: 1376, height: 1032), draw: column))
        #expect(abs(ratio - 536.0 / 817.0) < 0.01)
    }

    /// The home indicator, black under a light page, isn't a word of it.
    @Test func theHomeIndicatorIsLeftOut() throws {
        let ratio = try #require(InkBlock.ratio(points: CGSize(width: 1376, height: 1032), leavingOutBottom: InkBlock.homeIndicator) { ctx, rect in
            column(ctx, rect)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 621, y: 1032 - 13, width: 134, height: 5))
        })
        #expect(abs(ratio - 536.0 / 817.0) < 0.01)
    }

    /// The context's origin is its top left, as UIKit draws: ink drawn at the top is at the top.
    @Test func inkDrawnAtTheTopIsNotLeftOut() {
        let ratio = InkBlock.ratio(points: CGSize(width: 100, height: 100), leavingOutBottom: 50) { ctx, rect in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(rect)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 10, y: 10, width: 20, height: 20))
        }
        #expect(ratio == 1)
    }
}
#endif

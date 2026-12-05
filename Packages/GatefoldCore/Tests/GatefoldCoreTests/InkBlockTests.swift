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

    /// Black in a corner of the picture is the screen's corner; ink elsewhere still counts.
    @Test func inkAtACornerIsLeftOutAndTheWordsKept() {
        var pixels = [UInt8](repeating: 245, count: 300 * 400)
        for y in 80..<380 { for x in 60..<240 { pixels[y * 300 + x] = 20 } }
        for (cx, cy) in [(0, 0), (299, 0), (0, 399), (299, 399)] {
            for dy in 0..<12 { for dx in 0..<12 where dx + dy < 12 {
                pixels[abs(cy - dy) * 300 + abs(cx - dx)] = 0
            } }
        }
        #expect(InkBlock.ratio(gray: pixels, width: 300, height: 400) == 0.6)
    }

    /// A dark theme's page (midnight's black, dusk's 0x1C paper) is darker than ink, its words lighter: the measure
    /// can't read it, and says so (blank, which the test fails) rather than taking the paper, or a part of it, for words.
    @Test func aDarkPageReadsBlankNeverAShape() {
        for paper: UInt8 in [0x00, 0x1C] {
            var pixels = [UInt8](repeating: paper, count: 300 * 400)
            for y in 80..<380 where y % 12 < 8 { for x in 60..<240 { pixels[y * 300 + x] = 0xB8 } }
            #expect(InkBlock.ratio(gray: pixels, width: 300, height: 400) == nil)
        }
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
import Foundation
import ImageIO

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

    /// A screenshot from probe run 47291203680 (and fix-verify run 47333848734), as the screen showed it, grey, one
    /// pixel a point, measured as the test measures a screenshot.
    func shot(_ name: String) throws -> Double? {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "jpg", subdirectory: "Fixtures/InkBlock"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return InkBlock.ratio(points: CGSize(width: image.width, height: image.height), leavingOutBottom: InkBlock.homeIndicator) { ctx, rect in
            ctx.saveGState()
            ctx.translateBy(x: 0, y: rect.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: rect)
            ctx.restoreGState()
        }
    }

    /// The measure still catches the stretch it was made for: the reopen picture upright, then drawn into the turned
    /// iPad (probe run 47291203680, its second reopen at 0 ms and its first at 4445 ms), 1.78 times as wide to tall.
    @Test func thePictureStretchedIntoTheTurnedIPadIsOutOfShape() throws {
        let upright = try #require(try shot("reopen-upright"))
        let stretched = try #require(try shot("reopen-stretched-turned"))
        #expect(abs(upright - 0.776) < 0.01)
        #expect(abs(stretched / upright - 1.78) < 0.02)
        #expect(!InkBlock.keepsShape(stretched, of: upright))
    }

    /// The picture set into the turned iPad (fix-verify run 47333848734's second reopen, a black home indicator
    /// beneath) keeps its shape: read blank at 400 pixels wide, and stretched by the indicator.
    @Test func thePictureSetIntoTheTurnedIPadKeepsItsShape() throws {
        let upright = try #require(try shot("reopen-upright"))
        let refit = try #require(try shot("reopen-refit-turned"))
        #expect(InkBlock.keepsShape(refit, of: upright))
    }

    /// A screenshot taken as iOS turns the window: the screen's rounded corners stand black around it, and are no
    /// words. Verify run 47470787721's first reopen at 0 ms, the picture in its shape, read as the whole screen, 1.76
    /// times as wide to tall.
    @Test func theScreensCornersAreNoWords() throws {
        let upright = try #require(try shot("reopen-upright"))
        let turning = try #require(try shot("reopen-turning-corners"))
        #expect(InkBlock.keepsShape(turning, of: upright))
    }

    /// A frame the app copied from the screen as the iPad turned (verify run 47346237893, its second reopen), grey.
    func frame(_ name: String) throws -> Double? {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "jpg", subdirectory: "Fixtures/InkBlock"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return InkBlock.lineShape(points: CGSize(width: image.width, height: image.height)) { ctx, rect in
            ctx.saveGState()
            ctx.translateBy(x: 0, y: rect.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: rect)
            ctx.restoreGState()
        }
    }

    /// Lines of words 4 points tall, one every 12 points, in a column 536 points wide.
    func lines(_ ctx: CGContext, _ rect: CGRect, from top: Int = 80, to bottom: Int = 896) {
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.setFillColor(gray: 0.25, alpha: 1)
        for y in stride(from: top, through: bottom, by: 12) { ctx.fill(CGRect(x: 420, y: y, width: 536, height: 4)) }
    }

    @Test func theLinesShapeIsTheColumnsWidthOverTheLinesPitch() throws {
        let shape = try #require(InkBlock.lineShape(points: CGSize(width: 1376, height: 1032)) { lines($0, $1) })
        #expect(abs(shape - 536.0 / 12.0) < 0.01)
    }

    /// The window turned before its frame was drawn again: the upright page cut off at the turned window's foot, and
    /// the window's new room not yet drawn, black. The lines keep their shape; the block's box doesn't.
    @Test func linesCutOffAndTheUndrawnRoomKeepTheShape() throws {
        let shape = try #require(InkBlock.lineShape(points: CGSize(width: 1376, height: 1032)) { ctx, rect in
            lines(ctx, rect, from: 500, to: 1030)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 1032, y: 0, width: 344, height: 1032))
        })
        #expect(abs(shape - 536.0 / 12.0) < 0.01)
    }

    @Test func aBlankFrameHasNoLines() {
        #expect(InkBlock.lineShape(points: CGSize(width: 100, height: 100)) { ctx, rect in
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(rect)
        } == nil)
    }

    /// The frames of the turn the app copied (verify run 47346237893): the upright page cut off by the turned window
    /// keeps its shape, the picture of the turned window drawn into the upright one's room is squeezed to 0.56 of its
    /// width, and the turned page keeps its shape. The block's box read the first 1.56 times as wide, stretched.
    @Test func theTurnsFramesAreJudgedByTheirLines() throws {
        let upright = try #require(try frame("reopen-upright"))
        let turning = try #require(try frame("reopen-frame-turning-upright"))
        let squeezed = try #require(try frame("reopen-frame-turning-squeezed"))
        let turned = try #require(try frame("reopen-frame-turned"))
        #expect(InkBlock.keepsShape(turning, of: upright))
        #expect(!InkBlock.keepsShape(squeezed, of: upright))
        #expect(abs(squeezed / upright - 0.56) < 0.02)
        #expect(InkBlock.keepsShape(turned, of: upright))
    }

    /// The lines still catch the stretch the block caught (probe run 47291203680): 1.79 times as wide over the pitch.
    @Test func thePictureStretchedIntoTheTurnedIPadIsOutOfShapeByItsLines() throws {
        let upright = try #require(try frame("reopen-upright"))
        let stretched = try #require(try frame("reopen-stretched-turned"))
        #expect(!InkBlock.keepsShape(stretched, of: upright))
        #expect(abs(stretched / upright - 1.79) < 0.03)
    }

    /// The window's room not yet drawn: the columns of solid ink, apart from any words.
    @Test func theUndrawnRoomIsItsSolidColumns() throws {
        let solid = InkBlock.solidColumns(points: CGSize(width: 1376, height: 1032)) { ctx, rect in
            lines(ctx, rect, from: 500, to: 1030)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 1032, y: 0, width: 344, height: 1032))
        }
        #expect(solid == 344)
        #expect(InkBlock.solidColumns(points: CGSize(width: 1376, height: 1032)) { lines($0, $1) } == 0)
        let turning = try #require(Bundle.module.url(forResource: "reopen-frame-turning-upright", withExtension: "jpg", subdirectory: "Fixtures/InkBlock"))
        let image = try #require(CGImageSourceCreateWithURL(turning as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let band = try #require(InkBlock.solidColumns(points: CGSize(width: image.width, height: image.height)) { ctx, rect in ctx.draw(image, in: rect) })
        #expect(band > 300 && band < 360)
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

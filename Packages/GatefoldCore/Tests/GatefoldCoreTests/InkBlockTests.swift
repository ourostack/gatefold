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

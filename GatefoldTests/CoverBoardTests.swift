import SwiftUI
import Testing
import UIKit
@testable import Gatefold

/// The paper board under a cover by day (`CoverBoard`) is drawn with Core Graphics, as the reopen picture is
/// (`ReopenSnapshot`), not with SwiftUI's `ImageRenderer`, whose first use made RenderBox's Metal device on main as the
/// shelf first drew: 34 to 46 ms of main's launch on CI's iPad, and 6 to 12 ms more for the board itself, against 3 to
/// 6 ms for the same board in Core Graphics (probe run 47790216475, gatefold#1131). It must look as it did: each pixel
/// is held against the board `ImageRenderer` drew, at each screen scale and in both layout directions.
@MainActor @Suite struct CoverBoardTests {
    /// The board as `ImageRenderer` drew it until gatefold#1131.
    private static func rendered(scale: CGFloat, direction: LayoutDirection) -> CGImage? {
        let side = CoverBoard.corner * 2 + 2
        let board = CoverShape().fill(Color.paper)
            .shadow(color: .black.opacity(0.10), radius: 1, x: 0, y: 1)
            .shadow(color: .black.opacity(0.12), radius: 12, x: 0, y: 8)
            .frame(width: side, height: side)
            .padding(CoverBoard.reach)
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, direction)
        let renderer = ImageRenderer(content: board)
        renderer.scale = scale
        return renderer.cgImage
    }

    /// RGBA, premultiplied, 8 bits a channel, in sRGB: both boards read the same way.
    private static func pixels(_ image: CGImage) -> [UInt8] {
        let (width, height) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    /// Every pixel within 4 levels of the rendered board's, save a few along the board's own antialiased edge, which the
    /// cover lies over: on the Mac, 56 of 85,264 pixels at 2x, all at the top corners' edge, differed by more.
    @Test(arguments: [CGFloat(2), 3], [LayoutDirection.leftToRight, .rightToLeft])
    func theBoardLooksAsImageRendererDrewIt(scale: CGFloat, direction: LayoutDirection) throws {
        let drawn = try #require(CoverBoard.drawn(scale: scale, direction: direction).cgImage, "the board was drawn")
        let reference = try #require(Self.rendered(scale: scale, direction: direction))
        #expect(drawn.width == reference.width && drawn.height == reference.height,
                "\(drawn.width)x\(drawn.height) against \(reference.width)x\(reference.height)")
        guard drawn.width == reference.width, drawn.height == reference.height else { return }
        let (a, b) = (Self.pixels(drawn), Self.pixels(reference))
        var off = 0, total = 0
        for pixel in 0..<(a.count / 4) {
            var most = 0
            for channel in 0..<4 { most = max(most, abs(Int(a[pixel * 4 + channel]) - Int(b[pixel * 4 + channel]))) }
            total += most
            if most > 4 { off += 1 }
        }
        let count = a.count / 4
        #expect(off * 1_000 <= count * 2, "\(off) of \(count) pixels more than 4 levels off the rendered board")
        #expect(Double(total) / Double(count) < 0.6, "mean difference \(Double(total) / Double(count)) levels a pixel")
    }
}

#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GatefoldCore

/// A cover read from disk comes back decoded and no larger than it is drawn (`CoverDecode`).
@Suite struct CoverDecodeTests {
    /// A synthetic cover, `width` by `height`, saved as a JPEG as the shelf saves its covers.
    private func jpeg(width: Int, height: Int) throws -> URL {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.9, green: 0.8, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 8))
        let image = try #require(context.makeImage())
        let url = URL.temporaryDirectory.appending(path: "cover-\(UUID().uuidString).jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test func aCoverReadFromDiskComesBackDecoded() throws {
        let url = try jpeg(width: 600, height: 900)
        let cover = try #require(CoverDecode.decoded(contentsOf: url, maxPixelSize: 900))
        #expect(CoverDecode.isDisplayReady(cover))
        #expect(cover.width == 600 && cover.height == 900, "a cover no larger than the cap keeps its size")
    }

    /// The red this guards: the way the shelf read its covers before, a JPEG straight from ImageIO, is not.
    @Test func aJPEGStraightFromImageIOIsNotDisplayReady() throws {
        let url = try jpeg(width: 600, height: 900)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let lazy = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(!CoverDecode.isDisplayReady(lazy))
    }

    @Test func aLargerCoverIsScaledDownToTheCapKeepingItsShape() throws {
        let url = try jpeg(width: 1200, height: 1800)
        let cover = try #require(CoverDecode.decoded(contentsOf: url, maxPixelSize: 900))
        #expect(cover.width == 600 && cover.height == 900)
        #expect(CoverDecode.isDisplayReady(cover))
    }

    @Test func aFileThatIsNoImageGivesNothing() throws {
        let url = URL.temporaryDirectory.appending(path: "cover-\(UUID().uuidString).jpg")
        try Data("not a cover".utf8).write(to: url)
        #expect(CoverDecode.decoded(contentsOf: url, maxPixelSize: 900) == nil)
        #expect(CoverDecode.decoded(contentsOf: url.appending(path: "missing"), maxPixelSize: 900) == nil)
    }
}
#endif

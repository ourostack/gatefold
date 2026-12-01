import GatefoldCore
import Metal
import SwiftUI
import Testing
import UIKit
@testable import Gatefold

/// The page curl's own Metal pipeline (`CurlRenderer`): built off main, and drawing the turn's pictures where they
/// belong at its two ends, the leaf still flat and the leaf gone.
@MainActor
struct CurlRendererTests {
    @Test func itsPipelineIsBuiltOffMain() async throws {
        CurlRenderer.shared.prepare()
        let built = try #require(CurlRenderer.shared.built(wait: 60), "the pipeline built")
        #expect(built.pipeline.label == "page curl")
    }

    @Test func aLeafNotYetLiftedIsThePageItself() throws {
        let size = CGSize(width: 120, height: 160)
        let top = Self.solid(size, .systemBlue), beneath = Self.solid(size, .systemRed)
        let frame = Self.frame(size: size, finger: CGPoint(x: size.width, y: size.height), top: top, beneath: beneath)
        let pixels = try #require(Self.draw(frame))
        #expect(Self.near(pixels.at(10, 10), Self.rgb(.systemBlue)), "the leaf, flat, is the page: \(pixels.at(10, 10))")
        #expect(Self.near(pixels.at(100, 140), Self.rgb(.systemBlue)))
    }

    @Test func aLeafTurnedAwayShowsThePageBeneath() throws {
        let size = CGSize(width: 120, height: 160)
        let top = Self.solid(size, .systemBlue), beneath = Self.solid(size, .systemRed)
        // Past the left edge by more than the roll: nothing of the leaf is left on the page.
        let frame = Self.frame(size: size, finger: CGPoint(x: -size.width - 200, y: size.height), top: top, beneath: beneath)
        let pixels = try #require(Self.draw(frame))
        #expect(Self.near(pixels.at(10, 10), Self.rgb(.systemRed)), "the page beneath: \(pixels.at(10, 10))")
        #expect(Self.near(pixels.at(100, 140), Self.rgb(.systemRed)))
    }

    @Test func midTurnTheLeafCoversPartOfThePageBeneath() throws {
        let size = CGSize(width: 120, height: 160)
        let top = Self.solid(size, .systemBlue), beneath = Self.solid(size, .systemRed)
        let frame = Self.frame(size: size, finger: CGPoint(x: 40, y: 140), top: top, beneath: beneath)
        let pixels = try #require(Self.draw(frame))
        // The far corner from the finger is still the flat leaf; the lifted corner shows the page beneath.
        #expect(Self.near(pixels.at(5, 5), Self.rgb(.systemBlue), tolerance: 40), "the flat leaf: \(pixels.at(5, 5))")
        #expect(Self.near(pixels.at(118, 158), Self.rgb(.systemRed), tolerance: 40), "under the lifted corner: \(pixels.at(118, 158))")
    }

    // MARK: Drawing offscreen

    struct Pixels {
        let bytes: [UInt8], width: Int, scale: Int
        /// The RGB at a point (in points).
        func at(_ x: Int, _ y: Int) -> [Int] {
            let i = ((y * scale) * width + x * scale) * 4
            return [Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i])] // BGRA
        }
    }

    static func frame(size: CGSize, finger: CGPoint, top: UIImage, beneath: UIImage) -> CurlFrame {
        CurlFrame(size: size, leaf: CGRect(origin: .zero, size: size), corner: CGPoint(x: size.width, y: size.height),
                  finger: finger, radius: 18, paper: .white, ink: .black, isDark: false, mirrored: false, backMode: false,
                  top: top, back: top, beneath: beneath)
    }

    static func draw(_ frame: CurlFrame, scale: Int = 2) -> Pixels? {
        guard let built = CurlRenderer.shared.built(wait: 60) else { return nil }
        let w = Int(frame.size.width) * scale, h = Int(frame.size.height) * scale
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: CurlRenderer.shared.pixelFormat, width: w, height: h,
                                                            mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let target = built.device.makeTexture(descriptor: desc), let buffer = built.queue.makeCommandBuffer(),
              CurlRenderer.shared.encode(frame, scale: CGFloat(scale), into: target, buffer: buffer, built: built,
                                                 textures: CurlTextures()) else { return nil }
        buffer.commit()
        buffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        target.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return Pixels(bytes: bytes, width: w, scale: scale)
    }

    static func solid(_ size: CGSize, _ color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    static func rgb(_ color: UIColor) -> [Int] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b].map { Int(($0 * 255).rounded()) }
    }

    static func near(_ a: [Int], _ b: [Int], tolerance: Int = 6) -> Bool {
        zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }
}

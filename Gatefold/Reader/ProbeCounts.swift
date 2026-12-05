import Foundation
import Metal
import ObjectiveC
import QuartzCore
import os

/// Probe (turn uploads; not for main). With `-GatefoldTurnPicturesArm count` in a UI test, counts each texture upload
/// the simulator's Metal makes (`-[MTLSimTexture replaceRegion:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:]`,
/// which the four-argument form calls too): how many, how many bytes, and the ms spent in them on main and off it. It
/// also times each `PageSignature`. The reader logs and resets the tally at each turn's start and end, so each turn's
/// line says what was uploaded inside its frames and what between turns. RenderBox uploads a picture this way when it
/// draws it into a texture (`TextureCache::prepare_cgimage`), the curl's pictures among them (run 47495440772).
enum ProbeCounts {
    struct Tally: Sendable {
        var uploads = 0
        var bytes = 0
        var mainMs = 0.0
        var offMs = 0.0
        var signatures = 0
        var signatureMainMs = 0.0
        var signatureOffMs = 0.0
    }

    private static let tally = OSAllocatedUnfairLock(initialState: Tally())
    nonisolated(unsafe) private(set) static var on = false

    /// The tally since the last take, and a fresh one.
    static func take() -> Tally {
        tally.withLock { t in
            let out = t
            t = Tally()
            return out
        }
    }

    static func signature(since start: CFTimeInterval) {
        guard on else { return }
        let ms = (CACurrentMediaTime() - start) * 1000
        let main = Thread.isMainThread
        tally.withLock { t in
            t.signatures += 1
            if main { t.signatureMainMs += ms } else { t.signatureOffMs += ms }
        }
    }

    /// The line a turn's start or end logs.
    static func line(_ t: Tally) -> String {
        "uploads \(t.uploads), \(t.bytes / 1_000_000) MB, \(Int(t.mainMs.rounded())) ms on main, \(Int(t.offMs.rounded())) ms off it; "
            + "signatures \(t.signatures), \(Int(t.signatureMainMs.rounded())) ms on main, \(Int(t.signatureOffMs.rounded())) ms off it"
    }

    /// Swaps in the counting upload, once, in the probe's arm only.
    static func installIfCounting() {
        guard LaunchOptions.turnPicturesArm == "count", !on else { return }
        let selector = NSSelectorFromString("replaceRegion:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:")
        guard let cls = NSClassFromString("MTLSimTexture"), let method = class_getInstanceMethod(cls, selector) else {
            readerLog.notice("probe: no MTLSimTexture upload to count")
            return
        }
        typealias Replace = @convention(c) (AnyObject, Selector, MTLRegion, Int, Int, UnsafeRawPointer, Int, Int) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Replace.self)
        let counted: @convention(block) (AnyObject, MTLRegion, Int, Int, UnsafeRawPointer, Int, Int) -> Void = {
            texture, region, level, slice, bytes, perRow, perImage in
            let start = CACurrentMediaTime()
            original(texture, selector, region, level, slice, bytes, perRow, perImage)
            let ms = (CACurrentMediaTime() - start) * 1000
            let main = Thread.isMainThread
            let size = perRow * region.size.height * max(1, region.size.depth)
            tally.withLock { t in
                t.uploads += 1
                t.bytes += size
                if main { t.mainMs += ms } else { t.offMs += ms }
            }
        }
        method_setImplementation(method, imp_implementationWithBlock(counted))
        on = true
        readerLog.notice("probe: counting MTLSimTexture uploads")
    }
}

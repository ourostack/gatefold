#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif

/// Which touches on the page were long presses, timed by the glass (not yet: every touch is a tap).
public struct HeldTouches {
    public static var pressSeconds: Double { 0.5 }
    public static var matchPoints: CGFloat { 24 }
    public static var keepSeconds: Double { 30 }
    public init() {}
    public mutating func began(at point: CGPoint, time: Double) -> Int { 0 }
    public mutating func lifted(_ id: Int, time: Double) {}
    public mutating func claim(at point: CGPoint, time: Double) -> Int? { nil }
    public func wasPress(_ id: Int?) -> Bool { false }
}

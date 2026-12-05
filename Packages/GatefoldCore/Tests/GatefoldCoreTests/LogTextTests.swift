#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif
import Testing
@testable import GatefoldCore

/// Rects as the reader's log writes them: the same text `"\(rect)"` gave, built from their numbers.
struct LogTextTests {
    @Test func aRectReadsAsItsFourNumbers() {
        let r = CGRect(x: 21, y: 215.66666666666666, width: 37, height: 57.99999999999997)
        #expect(LogText.rect(r) == "(21.0, 215.66666666666666, 37.0, 57.99999999999997)")
        #if canImport(CoreGraphics)
        // CoreGraphics' own description, which the log used before; Linux's Foundation describes a rect differently.
        #expect(LogText.rect(r) == "\(r)")
        #endif
    }

    @Test func rectsAreSpaceSeparated() {
        let a = CGRect(x: 0, y: 455.5, width: 669, height: 40), b = CGRect(x: 1, y: 2, width: 3, height: 4)
        #expect(LogText.rects([a, b]) == "(0.0, 455.5, 669.0, 40.0) (1.0, 2.0, 3.0, 4.0)")
        #expect(LogText.rects([]) == "")
    }

    /// The hinge and a reflow's reason read as they did through `String(describing:)`, which the log used before and
    /// which searched every loaded image's conformances on a process's first rotation (profile in probe run 47570050789).
    @Test func aHingeReadsAsItsCase() {
        let hinges: [HingeState] = [.none, .closed, .partiallyOpen(angleDegrees: 92.5), .fullyOpen]
        #expect(hinges.map(LogText.hinge) == ["none", "closed", "partiallyOpen(angleDegrees: 92.5)", "fullyOpen"])
        for hinge in hinges { #expect(LogText.hinge(hinge) == String(describing: hinge)) }
    }

    @Test func aReflowReasonReadsAsItsCase() {
        let reasons: [ReflowReason] = [.posture, .rotation, .resize, .typography]
        #expect(reasons.map(LogText.reason) == ["posture", "rotation", "resize", "typography"])
        for reason in reasons { #expect(LogText.reason(reason) == String(describing: reason)) }
    }
}

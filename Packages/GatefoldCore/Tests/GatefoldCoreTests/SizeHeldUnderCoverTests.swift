import Foundation
import Testing
@testable import GatefoldCore

/// The shelf's size while a book covers it and won't zoom back onto it: the size it had in view, however the window
/// changes under the book, and the window's own size again once it shows (gatefold#1018).
struct SizeHeldUnderCoverTests {
    private let upright = CGSize(width: 1032, height: 1376)
    private let turned = CGSize(width: 1376, height: 1032)

    @Test func inViewItTakesTheWindowsSize() {
        var size = SizeHeldUnderCover()
        size.room(upright, covered: false)
        size.room(turned, covered: false)
        #expect(size.held == nil)
    }

    @Test func coveredItKeepsTheSizeItHadInView() {
        var size = SizeHeldUnderCover()
        size.room(upright, covered: false)
        size.covered(true)
        size.room(turned, covered: true)
        #expect(size.held == upright)
    }

    /// Reopening, the book covers the shelf from the first layout.
    @Test func coveredFromTheStartItKeepsTheFirstSize() {
        var size = SizeHeldUnderCover()
        size.covered(true)
        size.room(upright, covered: true)
        size.room(turned, covered: true)
        #expect(size.held == upright)
    }

    @Test func shownAgainItTakesTheWindowsSizeAndHoldsThatNextTime() {
        var size = SizeHeldUnderCover()
        size.room(upright, covered: false)
        size.covered(true)
        size.room(turned, covered: true)
        size.covered(false)
        #expect(size.held == nil)
        size.covered(true)
        size.room(upright, covered: true)
        #expect(size.held == turned)
    }
}

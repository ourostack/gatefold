#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif
import Testing
@testable import GatefoldCore

/// The running head stands beside the camera only where there is room for it there; a band the system reports across
/// the whole top of the screen (the iPad's) leaves none, so the head stays in the page's own band (main runs
/// 47330320242, 47335719782: laid out 0 pt wide, with no ink).
@Suite("Camera band")
struct CameraBandTests {
    private func span(_ a: CGFloat, _ b: CGFloat) -> ClosedRange<CGFloat>? { a...b }

    /// A camera in the middle of the Duo's cover screen: the wider side, inside the page's side margins.
    @Test func besideACameraItTakesTheWiderSide() {
        let page = CGRect(x: 0, y: 0, width: 669, height: 951)
        let camera = CGRect(x: 200, y: 10, width: 80, height: 30)
        #expect(CameraBand.room(pageFrame: page, camera: camera) == span(280 + 14, 669 - 24))
    }

    /// The folded "read on" tab keeps the page's leading edge.
    @Test func theReadOnTabKeepsTheLeadingEdge() {
        let page = CGRect(x: 0, y: 0, width: 669, height: 951)
        let camera = CGRect(x: 520, y: 10, width: 80, height: 30)
        #expect(CameraBand.room(pageFrame: page, camera: camera, leadingClear: 128) == span(128, 520 - 14))
    }

    /// A band across the iPad's whole top leaves no room beside it on either side.
    @Test func aBandAcrossTheTopLeavesNoRoom() {
        let page = CGRect(x: 120, y: 0, width: 792, height: 1376)
        let band = CGRect(x: 0, y: 0, width: 1032, height: 32)
        #expect(CameraBand.room(pageFrame: page, camera: band) == nil)
    }

    /// A camera so wide that the wider side is under `leastRoom` leaves none either.
    @Test func lessThanTheLeastRoomIsNone() {
        let page = CGRect(x: 0, y: 0, width: 400, height: 800)
        let camera = CGRect(x: 24 + 50 + 14, y: 0, width: 400 - 2 * (24 + 50 + 14), height: 30)
        #expect(CameraBand.room(pageFrame: page, camera: camera) == nil)
        let roomier = CGRect(x: 24 + 60 + 14, y: 0, width: 400 - 2 * (24 + 60 + 14), height: 30)
        #expect(CameraBand.room(pageFrame: page, camera: roomier) == span(24, 24 + 60))
    }

    /// The camera is the topmost region at the screen's top no taller than a camera housing.
    @Test func theCameraIsTheTopmostShortRegionAtTheTop() {
        let island = CGRect(x: 140, y: 11, width: 125, height: 37)
        #expect(CameraBand.camera(in: [CGRect(x: 0, y: 300, width: 50, height: 50), island]) == island)
        #expect(CameraBand.camera(in: [CGRect(x: 0, y: 0, width: 144, height: 200)]) == nil)
        #expect(CameraBand.camera(in: []) == nil)
    }
}

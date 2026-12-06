import XCTest
@testable import Gatefold

/// QuickLook loads off the main thread before a book's first chapter needs it: WebKit's response policy loads it on main
/// otherwise, which held main 1.7 to 3.2 s on CI's first open of a launch with accessibility off (gatefold#1070).
@MainActor
final class QuickLookWarmupTests: XCTestCase {
    func testItLoadsQuickLookOffTheMainThread() async {
        let load = await QuickLookWarmup.load()
        XCTAssertFalse(load.onMain, "QuickLook loaded on the main thread")
        XCTAssertTrue(QuickLookWarmup.isLoaded, "QuickLook isn't loaded after the warm-up")
    }
}

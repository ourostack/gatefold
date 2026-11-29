import UIKit
import WebKit
import XCTest
@testable import Gatefold

/// The launch warm-up's web view starts WebKit's page process and its window-side services, then leaves the window.
/// Left in the key window, a 1x1 web view at its top-left corner re-insets its scroll view each time the status bar
/// shows or hides with the reader's controls, in UIKit's animation block; in a UI test shard one of those animations
/// never stopped, and every tap after it waited XCTest's 60 s for the app to settle (catch probe 46258478529).
@MainActor
final class WebWarmupTests: XCTestCase {
    func testTheWarmUpLeavesTheWindowOnceWebKitIsWarm() throws {
        WebWarmup.start()
        let web = try XCTUnwrap(WebWarmup.view, "the warm-up made its web view")
        let end = Date().addingTimeInterval(5)
        while web.window != nil, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertNil(web.window, "the warm-up's web view left the window")
        XCTAssertNotNil(WebWarmup.view, "and is kept, so WebKit's page process stays warm")
    }
}

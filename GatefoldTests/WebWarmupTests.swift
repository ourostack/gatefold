import ReadiumNavigator
import UIKit
import WebKit
import XCTest
@testable import Gatefold

/// The launch warm-up's web view starts WebKit, its network process and its window-side services, then leaves the window.
/// Left in the key window, a 1x1 web view at its top-left corner re-insets its scroll view each time the status bar
/// shows or hides with the reader's controls, in UIKit's animation block; in a UI test shard one of those animations
/// never stopped, and every tap after it waited XCTest's 60 s for the app to settle (catch probe 46258478529).
@MainActor
final class WebWarmupTests: XCTestCase {
    func testTheWarmUpLeavesTheWindowOnceWebKitIsWarm() async throws {
        await WebWarmup.start()
        let web = try XCTUnwrap(WebWarmup.view, "the warm-up made its web view")
        let end = Date().addingTimeInterval(5)
        while web.window != nil, Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(web.window, "the warm-up's web view left the window")
        XCTAssertNotNil(WebWarmup.view, "and is kept, so WebKit stays started")
    }

    /// The warm-up's web view is the one Readium keeps for the next navigator's first spread
    /// (`EPUBNavigatorViewController.prewarmWebView()`), so the book's first page loads in a page process that started
    /// while the shelf was quiet, not one started at the tap: 5.6 to 6.2 s from the tap to the first request on CI's
    /// Duo, most of it that new process starting (gatefold#1063).
    func testTheWarmUpsWebViewIsTheOneTheNextBookLoadsIn() async throws {
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        let web = try XCTUnwrap(WebWarmup.view, "the warm-up made its web view")
        XCTAssertTrue(EPUBNavigatorViewController.hasWarmWebView, "Readium keeps a web view for the next navigator")
        XCTAssertTrue(web === EPUBNavigatorViewController.prewarmWebView(), "the warm-up's web view is Readium's kept one")
        await WebWarmup.tripOutForTest?.value
    }

    /// A book opened inside the warm-up's 500 ms in the window takes its web view into the page: the trip out leaves it
    /// there.
    func testTheTripOutLeavesAWebViewABookTook() async throws {
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        let web = try XCTUnwrap(WebWarmup.view, "the warm-up made its web view")
        let page = UIView()
        page.addSubview(web)
        await WebWarmup.tripOutForTest?.value
        XCTAssertTrue(web.superview === page, "the trip out took the book's web view out of its page")
    }
}

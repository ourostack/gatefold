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
        // It waits for its page process's start-up as well (`testTheTripOutWaitsForTheWarmPage`).
        let end = Date().addingTimeInterval(120)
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

    /// The web view leaves the window only once its page is up (`prewarmWebView(up:)`): out of every window, its page
    /// process is suspended, and on CI one was suspended 0.9 s into its 3.4 to 4.2 s start-up, which the book then
    /// waited for (gatefold#1063, run 47582360936).
    func testTheTripOutWaitsForTheWarmPage() async throws {
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        let web = try XCTUnwrap(WebWarmup.view, "the warm-up made its web view")
        await WebWarmup.tripOutForTest?.value
        XCTAssertTrue(WebWarmup.pageIsUp, "the web view left the window before its page was up")
        XCTAssertNil(web.window, "the web view stayed in the window")
    }

    /// A warm-up forgotten while its trip out waits for the page ends that wait: no waiter outlives its run.
    func testAForgottenWarmUpsTripOutEnds() async throws {
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        let trip = try XCTUnwrap(WebWarmup.tripOutForTest, "the warm-up began its trip out")
        WebWarmup.forgetForTest()
        // Awaited directly: an expectation fulfilled from a task of its own crashed the test host in red run
        // 47586686415 ("freed pointer was not the last allocation").
        await trip.value
        XCTAssertFalse(WebWarmup.pageIsUp, "a forgotten run's page counts as up")
    }

    /// A memory warning lets the warm-up's web view go, and its page process with it: Readium drops the one it keeps,
    /// and the warm-up holds it only weakly. Going to the background does the same in Readium
    /// (`WarmWebViewTests.goingToTheBackgroundLetsItGo`); it isn't posted here, where the app's own background work
    /// (the index's writes, the launch watch) would run inside other tests.
    func testAMemoryWarningLetsTheWarmWebViewGo() async throws {
        try await letsTheWarmWebViewGo(on: UIApplication.didReceiveMemoryWarningNotification)
    }

    private func letsTheWarmWebViewGo(on name: Notification.Name) async throws {
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        await WebWarmup.tripOutForTest?.value
        XCTAssertNotNil(WebWarmup.view, "the warm-up made its web view")
        XCTAssertTrue(EPUBNavigatorViewController.hasWarmWebView)
        NotificationCenter.default.post(name: name, object: nil)
        XCTAssertFalse(EPUBNavigatorViewController.hasWarmWebView, "Readium still keeps the web view after \(name.rawValue)")
        // Freed once the current autorelease pool drains.
        let end = Date().addingTimeInterval(5)
        while WebWarmup.view != nil, Date() < end { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(WebWarmup.view, "something still holds the warm-up's web view after \(name.rawValue)")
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

    /// Once the spare is gone (a book's first spread took it, or a memory warning let it go), a refill keeps another,
    /// so the next book that isn't open behind the shelf also loads in a page process that started before the tap.
    func testARefillKeepsAnotherSpareOnceTheLastIsGone() async throws {
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        await WebWarmup.tripOutForTest?.value
        let first = try XCTUnwrap(WebWarmup.view, "the warm-up made its web view")
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertFalse(EPUBNavigatorViewController.hasWarmWebView)
        let refilled = await WebWarmup.refill { true }
        XCTAssertTrue(refilled, "the refill said it made none")
        XCTAssertTrue(EPUBNavigatorViewController.hasWarmWebView, "Readium keeps no spare after the refill")
        let spare = try XCTUnwrap(WebWarmup.view, "the refill made no web view")
        XCTAssertFalse(spare === first, "the refill kept the spare that was let go")
        await WebWarmup.tripOutForTest?.value
        XCTAssertNil(spare.window, "the refill's web view stayed in the window")
    }

    /// While a spare is kept, a refill makes none: one is enough, and each holds a page process.
    func testARefillMakesNoneWhileASpareIsKept() async throws {
        WebWarmup.forgetForTest()
        let opening = WebWarmup.bookIsOpening
        WebWarmup.bookIsOpening = false
        defer { WebWarmup.bookIsOpening = opening }
        await WebWarmup.start()
        await WebWarmup.tripOutForTest?.value
        let kept = try XCTUnwrap(WebWarmup.view, "the warm-up made its web view")
        let refilled = await WebWarmup.refill { true }
        XCTAssertFalse(refilled, "a refill made a second spare")
        XCTAssertTrue(WebWarmup.view === kept, "the refill replaced the kept spare")
    }

    /// A refill no longer wanted when its turn comes (a book began to open, or he left the shelf) makes none.
    func testARefillNoLongerWantedMakesNone() async throws {
        WebWarmup.forgetForTest()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertFalse(EPUBNavigatorViewController.hasWarmWebView)
        let refilled = await WebWarmup.refill { false }
        XCTAssertFalse(refilled, "a refill no longer wanted made a spare")
        XCTAssertFalse(EPUBNavigatorViewController.hasWarmWebView, "Readium keeps a spare no one wanted")
    }
}

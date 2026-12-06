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
    /// A book that opens with no warm web view kept starts one at once, in the window, and the open's wait ends once its
    /// warm page has loaded: the book's first request then goes to a page process through its start-up that has loaded
    /// QuickLook (gatefold#94).
    func testAnOpenWithNoWarmWebViewStartsOneAndWaitsForItsPage() async throws {
        WebWarmup.forgetForTest()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertFalse(EPUBNavigatorViewController.hasWarmWebView)
        WebWarmup.startForOpen()
        let web = try XCTUnwrap(WebWarmup.view, "the open started the warm-up")
        XCTAssertTrue(EPUBNavigatorViewController.hasWarmWebView)
        XCTAssertNotNil(web.window, "its web view is in the window, where its page process isn't suspended")
        _ = await WebWarmup.untilUpForOpen(limit: .seconds(120))
        XCTAssertTrue(WebWarmup.pageIsUp, "the open's wait ended before the warm page was up")
        XCTAssertEqual(WebWarmup.newestLoaded, true, "its warm page didn't load")
        XCTAssertTrue(WebWarmup.loadedItsPageFirst(web))
        let again = await WebWarmup.untilUpForOpen(limit: .seconds(120))
        XCTAssertEqual(again, 0, "a page that is up is waited for again")
    }

    /// A second open while the warm-up's web view is kept makes no other.
    func testAnOpenWithTheWarmUpsWebViewKeptMakesNoOther() async throws {
        WebWarmup.forgetForTest()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        WebWarmup.startForOpen()
        let web = try XCTUnwrap(WebWarmup.view)
        WebWarmup.startForOpen()
        XCTAssertTrue(WebWarmup.view === web, "a second open made another web view")
        _ = await WebWarmup.untilUpForOpen(limit: .seconds(120))
    }

    /// Let go before its warm page loaded, it isn't counted as loaded, and the open's wait ends then.
    func testLetGoBeforeItsPageLoadedItIsNotLoadedFirst() async throws {
        WebWarmup.forgetForTest()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        WebWarmup.startForOpen()
        let web = try XCTUnwrap(WebWarmup.view)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        let began = Date()
        _ = await WebWarmup.untilUpForOpen(limit: .seconds(30))
        XCTAssertLessThan(Date().timeIntervalSince(began), 5, "the wait outlived the web view")
        XCTAssertFalse(WebWarmup.loadedItsPageFirst(web))
    }

    /// A page that never comes up holds the open for the wait's limit only.
    func testTheOpensWaitEndsAtItsLimit() async throws {
        WebWarmup.forgetForTest()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        WebWarmup.startForOpen()
        let web = try XCTUnwrap(WebWarmup.view)
        // Out of every window its page process is suspended, so its page doesn't come up.
        web.removeFromSuperview()
        let began = Date()
        let waited = await WebWarmup.untilUpForOpen(limit: .milliseconds(300))
        if !WebWarmup.pageIsUp { XCTAssertGreaterThanOrEqual(waited, 290) }
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        WebWarmup.forgetForTest()
    }
}

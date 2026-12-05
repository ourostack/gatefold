import GatefoldCore
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// WebKit ends the page's web content process (under memory pressure on a device, or in a crash): the reader builds
/// its page again at once, at his place, rather than waiting on scripts the page will never answer (gatefold#1037). The
/// end is told as WebKit tells it, to the page's web view's navigation delegate (Readium's spread), which says so to the
/// reader (`SpreadLoadEvent.terminated`, ourostack/swift-toolkit#37).
@MainActor @Suite(.serialized) struct PageProcessEndedHostTests {
    /// The page's web view, where WebKit's navigation delegate is.
    private static func webView(in view: UIView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for sub in view.subviews { if let web = webView(in: sub) { return web } }
        return nil
    }

    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageWhoseProcessEndsIsBuiltAgainAtOnceAtHisPlace() async throws {
        let rig = try await LastResortHostTests.rig("process-ended")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        let web = try #require(Self.webView(in: old.view), "the page has a web view")
        let delegate = try #require(web.navigationDelegate, "the page's web view has a navigation delegate")

        // Every spread load has an id newer than the last (`SpreadLoad.id`): a reload of the old page would make one.
        let lastLoad = old.spreadLoads.map(\.id).max() ?? -1
        delegate.webViewWebContentProcessDidTerminate?(web)

        #expect(old.spreadLoads.filter { $0.id > lastLoad }.isEmpty, "Readium loaded the old page's spreads again as its process ended")
        // At once: the page is being built again at his place before anything else runs.
        let rebuilding = try #require(rig.host.rebuildingAt, "the page wasn't being built again at once when its process ended")
        #expect(rebuilding.href == place.href, "built again at \(rebuilding.href), not his \(place.href)")
        #expect(rebuilding.locations.progression == place.locations.progression,
                "built again at \(rebuilding.locations.progression ?? -1), not his \(place.locations.progression ?? -1)")

        // Swapped in once it has loaded. 60 s on the clock is a hang guard, not a bar.
        let guardEnds = ContinuousClock.now + .seconds(60)
        while rig.host.navigator === old, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        #expect(rig.host.navigator !== old, "the page built again was never swapped in")
        let shown = try #require(rig.host.navigator.currentLocation, "the page built again has a place")
        #expect(shown.href == place.href, "the page built again shows \(shown.href), not his \(place.href)")
        #expect(abs((shown.locations.progression ?? -1) - (place.locations.progression ?? -1)) < 0.05,
                "the page built again is at \(shown.locations.progression ?? -1) of its chapter, not his \(place.locations.progression ?? -1)")
        #expect(rig.host.rebuildingAt == nil, "the rebuild still says it is under way")
        // One reload, not two: the page built again, and no reload of the old page by Readium besides.
        #expect(rig.host.pageRebuilds == 1, "the page was built again \(rig.host.pageRebuilds) times")
        let reloads = old.spreadLoads.filter { $0.id > lastLoad }.count
        #expect(reloads == 0, "Readium loaded the old page's spreads again \(reloads) times, besides the page built again")
        rig.window.isHidden = true
    }

    /// The page's process ends while a recovery holds the standby slot: the rebuild doesn't take the slot from it, and
    /// is built once the recovery lets go with the dead page still in front (gatefold#829's slot, #1043).
    @Test(.timeLimit(.minutes(4)), .noPageCount) func aPageWhoseProcessEndsUnderARecoveryIsBuiltAgainOnceItLetsGo() async throws {
        let rig = try await LastResortHostTests.rig("process-ended-slot")
        let old = rig.host.navigator
        let place = try #require(rig.model.keeper.anchor.flatMap { rig.model.locator(for: $0) } ?? old.currentLocation, "he has a place")
        let web = try #require(Self.webView(in: old.view), "the page has a web view")
        let delegate = try #require(web.navigationDelegate, "the page's web view has a navigation delegate")

        rig.host.recoverySlotHeldForTest = true
        delegate.webViewWebContentProcessDidTerminate?(web)
        #expect(rig.host.rebuildingAt == nil, "the rebuild took the standby slot from a recovery holding it")
        #expect(rig.host.pageRebuilds == 0, "the page was built again under a recovery holding the slot")

        // The recovery lets go, its page never swapped in: the dead page is still in front, and is built again.
        rig.host.recoverySlotHeldForTest = false
        let guardEnds = ContinuousClock.now + .seconds(60)
        while rig.host.navigator === old, ContinuousClock.now < guardEnds { try await Task.sleep(for: .milliseconds(100)) }
        #expect(rig.host.navigator !== old, "the page whose process ended was never built again once the slot was free")
        let shown = try #require(rig.host.navigator.currentLocation, "the page built again has a place")
        #expect(shown.href == place.href, "the page built again shows \(shown.href), not his \(place.href)")
        #expect(abs((shown.locations.progression ?? -1) - (place.locations.progression ?? -1)) < 0.05,
                "the page built again is at \(shown.locations.progression ?? -1) of its chapter, not his \(place.locations.progression ?? -1)")
        #expect(rig.host.pageRebuilds == 1, "the page was built again \(rig.host.pageRebuilds) times")
        rig.window.isHidden = true
    }
}

import Foundation
import Testing
import UIKit
import WebKit
@testable import Gatefold

/// A script that waits on its page (a frame, a timer) is asked through the reader's `PageCalls`. A page out of every
/// window has its process suspended by WebKit: its frames and timers stop, and a call awaiting it never answers. A
/// reader's task that awaited the page's hit map that way, as its book closed, held the reader, its navigator and the
/// web view handed on to the next book for good (NavigatorReleaseTests, run 47645117846). A closing reader ends its
/// calls at once; a deadline of the app's own is only the backstop.
@MainActor
@Suite(.serialized)
struct PageCallTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var finished = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    }

    private func until(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func page() async throws -> (WKWebView, Loaded) {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let loaded = Loaded()
        web.navigationDelegate = loaded
        web.loadHTMLString("<html><body>page</body></html>", baseURL: nil)
        await until(10) { loaded.finished }
        try #require(loaded.finished, "the page loaded")
        return (web, loaded)
    }

    @Test func aCallGivesThePagesAnswer() async throws {
        let (web, loaded) = try await page()
        defer { withExtendedLifetime(loaded) {} }
        let answer = await PageCalls().ask("yes", web, "return 'yes';", within: .seconds(5)) { $0 as? String }
        #expect(answer == "yes")
    }

    /// A page that never answers: the call gives up at its deadline, and holds nothing of the page after.
    @Test func aCallThePageNeverAnswersEndsAtItsDeadlineHoldingNothing() async throws {
        weak var gone: WKWebView?
        var started = Date()
        var answer: String?
        do {
            let (web, loaded) = try await page()
            gone = web
            started = Date()
            answer = await PageCalls().ask("never", web, "await new Promise(() => {}); return 'never';", within: .milliseconds(300)) {
                $0 as? String
            }
            withExtendedLifetime(loaded) {}
        }
        let took = Date().timeIntervalSince(started)
        #expect(answer == nil)
        #expect(took < 3, "the call ended \(took) s after it was asked")
        await until(10) { gone == nil }
        #expect(gone == nil, "the web view outlived its unanswered call")
    }

    private static func webViews(in view: UIView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }

    /// Something a call's task holds while it waits, as a reader's task holds the reader.
    @MainActor private final class Owner {
        let calls = PageCalls()
    }

    /// The calls end as their reader closes, long before their deadline, and their tasks let go of what they hold.
    @Test func endingTheCallsFreesWhatTheirTaskHeldWithNoWait() async throws {
        let (web, loaded) = try await page()
        defer { withExtendedLifetime((web, loaded)) {} }
        weak var gone: Owner?
        var call: Task<String?, Never>?
        var calls: PageCalls?
        do {
            let owner = Owner()
            gone = owner
            calls = owner.calls
            call = Task { @MainActor in
                let answer = await owner.calls.ask("never", web, "await new Promise(() => {}); return 'never';",
                                                   within: .seconds(30)) { $0 as? String }
                withExtendedLifetime(owner) {}
                return answer
            }
        }
        await until(5) { calls?.pending == 1 }
        try #require(calls?.pending == 1, "the call was asked")
        let ended = Date()
        calls?.cancelAll()
        let answer = await call?.value
        let took = Date().timeIntervalSince(ended)
        #expect(answer == nil)
        #expect(took < 1, "the call ended \(took) s after its calls were ended")
        #expect(calls?.pending == 0)
        #expect(gone == nil, "its task still held what it held after the call ended")
        // And a call asked after the end isn't sent: it ends at once.
        let asked = Date()
        let late = await calls?.ask("late", web, "return 'late';", within: .seconds(30)) { $0 as? String }
        #expect(late == nil && Date().timeIntervalSince(asked) < 1, "a call asked after the end was sent")
    }

    /// A call whose task is cancelled ends at once, not at its deadline: a newer read of the hit map cancels the one
    /// before it, and in Real unfold at 0.12 (main run 47667449232) three reads asked while a chapter loaded each waited
    /// out its 5 s deadline, and each logged that its page never answered, two of them reads nobody wanted any more.
    @Test func aCallWhoseTaskIsCancelledEndsAtOnce() async throws {
        let (web, loaded) = try await page()
        defer { withExtendedLifetime((web, loaded)) {} }
        let calls = PageCalls()
        let call = Task { @MainActor in
            await calls.ask("never", web, "await new Promise(() => {}); return 'never';", within: .seconds(30)) { $0 as? String }
        }
        await until(5) { calls.pending == 1 }
        try #require(calls.pending == 1, "the call was asked")
        let cancelled = Date()
        call.cancel()
        let answer = await call.value
        let took = Date().timeIntervalSince(cancelled)
        #expect(answer == nil)
        #expect(took < 1, "the cancelled call ended \(took) s after its task was cancelled")
        #expect(calls.pending == 0)
        #expect(calls.deadlinesMissed == 0, "a cancelled call was counted as a page that never answered")
        // The calls go on: a call asked after another's task was cancelled is still answered.
        let answer2 = await calls.ask("yes", web, "return 'yes';", within: .seconds(5)) { $0 as? String }
        #expect(answer2 == "yes")
    }

    /// A page call pending on a reader as it closes ends at the close, not at its deadline, and frees the reader. Asked
    /// of a page of its own that never answers: the reader's page is handed on as it closes, and the warm page that
    /// replaces it ends the calls the reader asked of it (a suspended page's never end; WebKit suspends none in a test).
    @Test(.timeLimit(.minutes(5)), .noPageCount) func aCallPendingOnAClosedReaderFreesItWithNoWait() async throws {
        let (web, loaded) = try await page()
        defer { withExtendedLifetime((web, loaded)) {} }
        weak var gone: ReaderHostController?
        var call: Task<String?, Never>?
        var closed = Date()
        do {
            let rig = try await LastResortHostTests.rig("page-call-closed")
            let host = rig.host
            gone = host
            call = Task { @MainActor in
                let answer = await host.pageCalls.ask("never", web, "await new Promise(() => {}); return 'never';",
                                                      within: .seconds(30)) { $0 as? String }
                withExtendedLifetime(host) {}
                return answer
            }
            await until(5) { host.pageCalls.pending > 0 }
            try #require(host.pageCalls.pending > 0, "the call was asked")
            closed = Date()
            rig.model.close()
            rig.window.isHidden = true
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }
        let answer = await call?.value
        let took = Date().timeIntervalSince(closed)
        #expect(answer == nil)
        #expect(took < 1, "the call pending on the closed reader ended \(took) s after the close")
        call = nil
        await until(10) { gone == nil }
        #expect(gone == nil, "the closed reader outlived its call's end")
    }
}

import JavaScriptCore
import Testing
@testable import Gatefold

/// The UI tests' lost move report (`-GatefoldLoseMoveReport`, `ReaderJS.loseMoveReport`) must hold until the page is
/// asked again. It swapped only the page's first report past its start. Readium drops a report that comes before its
/// spread has loaded, and keeps only the last of the reports 0.3 s apart, so on a starved reopen a later real report got
/// through. Readium then named the page shown as the cover lifted, and #860's test had no stale place to catch (main's
/// App run 46751781391, job 143030101698: Readium @0.777778 at the lift, against @0.5 in run 46736408045).
///
/// The script runs here in JavaScriptCore against a stand-in for WebKit's `progressionChanged` handler, which records
/// what reaches Readium.
@MainActor
struct LoseMoveReportTests {
    /// A page whose `window.webkit.messageHandlers.progressionChanged` records each report, with the hook installed.
    private func page(stale: Double?, held: Bool = false) -> JSContext {
        let context = JSContext()!
        context.evaluateScript("""
        var window = this;
        var heard = [];
        function Handler() {}
        Handler.prototype.postMessage = function (body) { heard.push(body === null ? null : [body.first, body.last]); };
        window.webkit = { messageHandlers: { progressionChanged: new Handler() } };
        """)
        context.evaluateScript(ReaderJS.loseMoveReport(stale: stale, held: held))
        return context
    }

    private func report(_ page: JSContext, _ first: Double, _ last: Double) {
        page.evaluateScript("window.webkit.messageHandlers.progressionChanged.postMessage({ first: \(first), last: \(last) })")
    }

    private func heard(_ page: JSContext) -> [[Double]] {
        (page.evaluateScript("JSON.stringify(heard)")?.toString()).flatMap {
            try? JSONDecoder().decode([[Double]].self, from: Data($0.utf8))
        } ?? []
    }

    @Test func aStalePlaceHoldsForEveryReportPastTheStart() {
        let page = page(stale: 0.5)
        report(page, 0.777778, 0.814815)
        report(page, 0.777778, 0.814815)
        #expect(heard(page).map { $0[0] } == [0.5, 0.5], "Readium hears only the stale place, however many reports the move makes")
    }

    @Test func aLostReportStaysLostForEveryReportPastTheStart() {
        let page = page(stale: nil)
        report(page, 0.777778, 0.814815)
        report(page, 0.777778, 0.814815)
        #expect(heard(page).isEmpty, "Readium hears none of the move's reports")
    }

    @Test func onceThePageIsAskedAgainItsReportsGoThrough() {
        let page = page(stale: 0.5)
        report(page, 0.777778, 0.814815)
        page.evaluateScript(ReaderJS.moveReportHeard)
        report(page, 0.777778, 0.814815)
        #expect(heard(page).map { $0[0] } == [0.5, 0.777778], "asked again, the page names itself to Readium")
    }

    @Test func aReportAtTheStartGoesThrough() {
        let page = page(stale: 0.5)
        report(page, 0, 0.037037)
        #expect(heard(page).map { $0[0] } == [0], "the page's start is reported as it is")
    }

    @Test func aHeldStalePlaceReachesReadiumOnlyOnceLetGo() {
        let page = page(stale: 0.5, held: true)
        report(page, 0.777778, 0.814815)
        #expect(heard(page).isEmpty, "held, not even the stale place reaches Readium")
        page.evaluateScript(ReaderJS.staleReportLetGo)
        report(page, 0.777778, 0.814815)
        #expect(heard(page).map { $0[0] } == [0.5], "let go, Readium hears the stale place")
    }

    /// Readium's script reports a scroll only from its next frame (`requestAnimationFrame` in swift-toolkit's utils.js
    /// `onScroll`). On main run 47925560180 (ipad-place-rest) the page drew no frame through the hook's 3 s wait, so the
    /// stale place never reached Readium, the cover lifted on the file's start, and the test lost its premise. The ask
    /// must reach Readium on a page that draws no frame at all.
    @Test func theAskForTheStaleReportReachesReadiumWithoutAFrame() {
        let page = page(stale: 0.5)
        page.evaluateScript("""
        var listeners = {};
        window.addEventListener = function (type, f) { (listeners[type] = listeners[type] || []).push(f); };
        window.dispatchEvent = function (e) { (listeners[e.type] || []).forEach(function (f) { f(e); }); return true; };
        function Event(type) { this.type = type; }
        // A page that draws no frame: a frame's callbacks never run.
        window.requestAnimationFrame = function (f) { return 1; };
        window.innerWidth = 1376; window.scrollX = 28896;
        var document = { scrollingElement: { scrollWidth: 37152, scrollHeight: 1032 } };
        // Readium's own report of a scroll, from its next frame.
        window.addEventListener("scroll", function () {
          window.requestAnimationFrame(function () {
            window.webkit.messageHandlers.progressionChanged.postMessage({ first: window.scrollX / 37152, last: (window.scrollX + 1376) / 37152 });
          });
        });
        """)
        page.evaluateScript(ReaderJS.askForTheStaleReport(stale: 0.5))
        #expect(heard(page).map { $0[0] } == [0.5], "Readium heard the stale place with no frame drawn")
    }
}

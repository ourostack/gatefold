import Testing
@testable import GatefoldCore

/// gatefold#94: how far the navigator's server got with a chapter's document request, as the reader's "stood still"
/// line says it, so a request that reached the server and was never answered names its stage in the log.
struct RequestServeTests {
    @Test(arguments: [
        (RequestServe(stage: .started, cacheHit: nil, stopped: false), "the server stood at started, not yet looked in its cache, not stopped"),
        (RequestServe(stage: .started, cacheHit: false, stopped: true), "the server stood at started, a cache miss, stopped by WebKit"),
        (RequestServe(stage: .resourceReady, cacheHit: true, stopped: false), "the server stood at resource ready, a cache hit, not stopped"),
        (RequestServe(stage: .lengthRead, cacheHit: false, stopped: false), "the server stood at length read, a cache miss, not stopped"),
        (RequestServe(stage: .fileOpened, cacheHit: false, stopped: false), "the server stood at file opened, a cache miss, not stopped"),
        (RequestServe(stage: .bodyRead, cacheHit: false, stopped: true), "the server stood at body read, a cache miss, stopped by WebKit"),
        (RequestServe(stage: .readDone, cacheHit: false, stopped: true), "the server stood at read done, a cache miss, stopped by WebKit"),
        (RequestServe(stage: .responseSent, cacheHit: true, stopped: false), "the server stood at response sent, a cache hit, not stopped"),
    ])
    func theLogSaysTheStageTheCacheAndTheStop(serve: RequestServe, said: String) {
        #expect(serve.said == said)
    }

    /// A request not followed, or not yet at the server, says so.
    @Test func noServeSaysNotAtTheServer() {
        #expect(RequestServe.said(nil) == "the server has no serve of it")
    }

    /// Telemetry names each stage with a key of its own, stable for the summaries' readers. The read's own steps, the
    /// book's file opened and its bytes read, come between its length and its read done.
    @Test func eachStageHasAStableKey() {
        #expect(RequestServe.Stage.allCases.map(\.rawValue) == [
            "started", "resource_ready", "length_read", "file_opened", "body_read", "read_done", "response_sent",
        ])
    }

    /// The line says when the server reached each step, in milliseconds since the request reached it, in the steps'
    /// order, so a request that stood still says how long its read took to reach the step it stands at.
    @Test func theLogSaysWhenEachStepWasReached() {
        let serve = RequestServe(
            stage: .fileOpened, cacheHit: false, stopped: false,
            msSinceStart: [.fileOpened: 40, .started: 0, .lengthRead: 6, .resourceReady: 5]
        )
        #expect(serve.said == "the server stood at file opened, a cache miss, not stopped (started at 0 ms, resource ready at 5 ms, length read at 6 ms, file opened at 40 ms)")
    }
}

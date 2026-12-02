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

    /// Telemetry names each stage with a key of its own, stable for the summaries' readers.
    @Test func eachStageHasAStableKey() {
        #expect(RequestServe.Stage.allCases.map(\.rawValue) == ["started", "resource_ready", "length_read", "read_done", "response_sent"])
    }
}

import GatefoldCore
import ReadiumNavigator
import Testing
@testable import Gatefold

/// gatefold#94: the reader keeps how far the navigator's server got with a chapter's document request, each step as
/// the navigator tells it, with the time it reached each, so the "stood still" line and the unanswered counts name
/// the step inside the read too: the book's file opened, or its bytes read.
@MainActor struct ReaderRequestServeTests {
    @Test(arguments: [
        (DocumentServe.Stage.started, RequestServe.Stage.started),
        (.resourceReady, .resourceReady),
        (.lengthRead, .lengthRead),
        (.fileOpened, .fileOpened),
        (.bodyRead, .bodyRead),
        (.readDone, .readDone),
        (.responseSent, .responseSent),
    ])
    func eachStageIsKeptAsTheNavigatorTellsIt(navigator: DocumentServe.Stage, reader: RequestServe.Stage) {
        let serve = ReaderHostController.requestServe(DocumentServe(stage: navigator, cacheHit: false, stopped: true))
        #expect(serve.stage == reader)
        #expect(serve.cacheHit == false)
        #expect(serve.stopped)
    }

    /// Each step's time since the request reached the server is kept, step for step.
    @Test func eachStepsTimeIsKept() {
        let serve = ReaderHostController.requestServe(DocumentServe(
            stage: .bodyRead, cacheHit: false, stopped: false,
            msSinceStart: [.started: 0, .resourceReady: 5, .lengthRead: 6, .fileOpened: 40, .bodyRead: 1_200]
        ))
        #expect(serve.msSinceStart == [.started: 0, .resourceReady: 5, .lengthRead: 6, .fileOpened: 40, .bodyRead: 1_200])
    }
}

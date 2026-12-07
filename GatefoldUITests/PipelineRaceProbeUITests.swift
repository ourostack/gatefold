import XCTest

/// Probe only (gatefold#1048, PR 2): when the Metal curl's pipeline is made, against when his first page is ready, on a
/// cold shader cache (`-GatefoldClearMetalCache`, as an install leaves it) and a warm one (the cache the launch before
/// left), with the compile started at the first frame (PR 2) or once launch went quiet (before it,
/// `-GatefoldPipelineWhenQuiet`). Eight launches; no turns, so nothing but the open competes with the compile. Each
/// prints a `PIPELINE` line; it never fails on a figure.
@MainActor
final class PipelineRaceProbeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() { continueAfterFailure = true }
    override func tearDown() { app?.terminate() }

    func testWhenThePipelineIsMadeAgainstThePage() {
        // cold or warm, started at the first frame or once quiet
        let plan: [(cold: Bool, quiet: Bool)] = [(true, false), (false, false), (true, true), (false, true),
                                                 (true, false), (true, true), (true, false), (true, true)]
        for (i, launch) in plan.enumerated() {
            let n = i + 1, cold = launch.cold
            app?.terminate()
            app = XCUIApplication()
            app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                                   "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES",
                                   "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "vellum",
                                   "-GatefoldClearMetalCache", cold ? "YES" : "NO",
                                   "-GatefoldPipelineWhenQuiet", launch.quiet ? "YES" : "NO",
                                   "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
                                   "-GatefoldMetalCurl", "YES"]
            app.launch()
            guard ReaderReads.opened(app, "the book (launch \(n))", say: { print("PIPELINE \($0)") }) != nil else { continue }
            _ = ReaderReads.settle(app, "launch \(n)", say: { print("PIPELINE \($0)") })
            let readyAt = mark("reader.pageReadyAt")
            let atReady = mark("reader.metalPipeline")
            var made = atReady
            var read = 0
            while made == nil, read < 900, !AppGone.ended(app, "the curl's pipeline", read: read) {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                made = mark("reader.metalPipeline")
                read += 1
            }
            let line = "PIPELINE \(device) | launch \(n) \(cold ? "cold" : "warm") \(launch.quiet ? "quiet" : "first-frame") | page ready at \(readyAt ?? "unknown") s after launch | pipeline at the settled page \(atReady ?? "not made") | made \(made ?? "never, in 900 reads")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
        }
    }

    private func mark(_ id: String) -> String? {
        let mark = app.descendants(matching: .any)[id].firstMatch
        return mark.exists ? mark.value as? String : nil
    }

    private var device: String { ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.model }
}

import XCTest

/// Probe only (gatefold#970): what the screen shows when he turns the iPad while a reopen restores his kept place,
/// and where the page and the place end up. Each round opens Pride and Prejudice upright well into a file, leaves,
/// reopens upright and turns the iPad sideways at a different moment of the reopen. Screenshots go to the proof
/// folder; each sample's probes are printed as `ROTREST`.
@MainActor
final class RotateMidRestoreProbeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func value(_ id: String) -> String { let e = el(id); return e.exists ? (e.value as? String ?? "") : "-" }
    private var visibleText: String { let e = el("reader.visibleText"); return e.exists ? (e.value as? String ?? "") : "" }
    private var runningHead: String { let e = el("reader.runningHead"); return e.exists ? e.label : "-" }
    private func flat(_ t: String) -> String { t.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    private func middle(_ t: String) -> String {
        let c = Array(flat(t)); guard c.count > 80 else { return String(c) }
        return String(c[(c.count / 2 - 20)..<(c.count / 2 + 20)])
    }

    private func settledText(timeout: TimeInterval, quiet: TimeInterval) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var text = visibleText
        var still = Date()
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let now = visibleText
            if now != text { text = now; still = Date() }
            if !text.isEmpty, Date().timeIntervalSince(still) >= quiet { return text }
        }
        return text
    }

    func testTurningTheIPadWhileTheReopenRestoresHisPlace() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad turns")
        let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"]
        if let dir { try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        // Seconds after the relaunch at which he turns the iPad.
        for (round, turnAt) in [0.0, 0.5, 1.0, 1.5, 2.5, 4.0].enumerated() {
            XCUIDevice.shared.orientation = .portrait
            app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.74"]
            app.launch()
            let his = settledText(timeout: 90, quiet: 3)
            let mid = middle(his)
            let keptHead = runningHead
            let keptPlace = value("reader.savedPlace")
            print("ROTREST round \(round) turnAt \(turnAt) left: head [\(keptHead)] saved [\(keptPlace)] shown [\(value("reader.shownPlace"))]")
            XCUIDevice.shared.press(.home)
            if !app.wait(for: .runningBackground, timeout: 3) {
                XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
            }
            sleep(4)
            app.quit()
            app.launchArguments = common
            app.relaunch()
            let start = Date()
            var turned = false
            var shots = 0
            var lastShot = Date.distantPast
            var seenWrong: [String] = []
            while Date().timeIntervalSince(start) < 20 {
                let t = Date().timeIntervalSince(start)
                if !turned, t >= turnAt {
                    XCUIDevice.shared.orientation = .landscapeLeft
                    turned = true
                    print("ROTREST round \(round) turned at \(Int(t * 1000)) ms")
                }
                let text = visibleText
                let hasHis = !text.isEmpty && flat(text).contains(mid)
                let ready = value("reader.pageReady"), picture = el("reader.reopenPicture").exists
                let line = "t=\(Int(t * 1000)) turned=\(turned) ready=\(ready) picture=\(picture) reflow=[\(value("reader.reflow"))] "
                    + "shown=[\(value("reader.shownPlace"))] saved=[\(value("reader.savedPlace"))] head=[\(runningHead)] "
                    + "words=\(text.isEmpty ? "none" : hasHis ? "his" : "OTHER")"
                print("ROTREST round \(round) \(line)")
                if ready == "1", !picture, !text.isEmpty, !hasHis { seenWrong.append("t=\(Int(t * 1000))") }
                if Date().timeIntervalSince(lastShot) > 0.2, shots < 24 {
                    let shot = XCUIScreen.main.screenshot()
                    if let dir, let jpeg = shot.image.jpegData(compressionQuality: 0.5) {
                        let name = "rot-r\(round)-at\(Int(turnAt * 1000))-\(String(format: "%05d", Int(t * 1000)))ms-ready\(ready)-pic\(picture ? 1 : 0)-\(text.isEmpty ? "none" : hasHis ? "his" : "other").jpg"
                        try? jpeg.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
                    }
                    shots += 1
                    lastShot = Date()
                }
            }
            let back = settledText(timeout: 40, quiet: 3)
            let endHis = flat(back).contains(mid)
            print("ROTREST round \(round) settled: his words \(endHis), head [\(runningHead)] (left [\(keptHead)]), saved [\(value("reader.savedPlace"))] (left [\(keptPlace)]), shown [\(value("reader.shownPlace"))]; other words seen after the lift at \(seenWrong.prefix(8))")
            if let dir {
                let shot = XCUIScreen.main.screenshot()
                try? shot.image.jpegData(compressionQuality: 0.5)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("rot-r\(round)-at\(Int(turnAt * 1000))-settled-\(endHis ? "his" : "other").jpg"))
            }
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
}

import XCTest

/// Probe: the iPad's hold as he leaves, with the shelf beneath the book kept drawn (`keep`) or hidden while away
/// (`hide`), arms alternating on one runner. Read from the app's "leave watch" lines.
@MainActor
final class LeaveABUITests: XCTestCase {
    func testLeaveHoldKeepOrHide() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        let base = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                    "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldDownloadAll", "YES",
                    "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        for round in 0..<10 {
            let arm = round % 2 == 0 ? "keep" : "hide"
            app.launchArguments = base + (round == 0 ? ["-GatefoldReset", "YES"] : []) + ["-GatefoldLeaveArm", arm]
            app.launch()
            let page = app.descendants(matching: .any)["reader.page"].firstMatch
            XCTAssertTrue(page.waitForExistence(timeout: 120), "round \(round): the book opened")
            let ready = app.descendants(matching: .any)["reader.pageReady"].firstMatch
            let until = Date().addingTimeInterval(120)
            while Date() < until, (ready.exists ? ready.value as? String : nil) != "1" { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }
            RunLoop.current.run(until: Date().addingTimeInterval(4))
            print("LEAVEAB round \(round) arm \(arm) leaves at \(Date())")
            XCUIDevice.shared.press(.home)
            _ = app.wait(for: .runningBackground, timeout: 5)
            RunLoop.current.run(until: Date().addingTimeInterval(6))
            app.terminate()
        }
    }
}

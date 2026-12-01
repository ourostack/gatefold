import Foundation
import GatefoldCore
import XCTest

/// Every UI test fails if its app held XCTest's idle wait (`IdleHolds`): a UIKit animation open 10 s or more makes
/// each tap after it wait 60 s, and on main that went unseen until a shard ran out of time (the shelf's hidden
/// navigation bar, main run 46285674021). Each launch of the app in a test (`LogMirrorOff`'s launch swap) names a
/// file for the app's holds; as the test ends, before its own `tearDown`, the guard reads it, prints what it says and
/// fails the test on any hold the allowlist doesn't name.
final class IdleGuard: NSObject, XCTestObservation, @unchecked Sendable {
    static let shared = IdleGuard()

    /// The test running now, and its holds file once it has launched the app.
    private var test: XCTestCase?
    private var path: String?
    /// Set by a test that holds an animation on purpose and judges the file itself (`IdleGuardUITests`).
    nonisolated(unsafe) static var judgedByTheTest = false

    func testCaseWillStart(_ testCase: XCTestCase) {
        test = testCase
        path = nil
        Self.judgedByTheTest = false
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
        test = nil
        path = nil
    }

    /// Called as a test launches the app: names the file, once a test, and has the test judge it as it ends.
    func prepare(_ app: XCUIApplication) {
        guard let test, app.launchArguments.contains("-GatefoldUITest") else { return }
        if path == nil {
            let file = Self.directory.appendingPathComponent("gatefold-idle-holds-\(UUID().uuidString).txt").path
            path = file
            test.addTeardownBlock {
                guard !IdleGuard.judgedByTheTest else { return }
                let verdict = IdleGuard.verdict(of: file)
                print("IDLE GUARD: \(verdict.report)")
                XCTAssertTrue(verdict.passes, "the app held XCTest's idle wait: \(verdict.report)")
            }
        }
        app.launchEnvironment["GATEFOLD_IDLE_HOLDS"] = path
    }

    /// The test's holds file, judged now.
    func verdictNow() -> IdleHolds.Verdict { Self.verdict(of: path) }

    private static func verdict(of path: String?) -> IdleHolds.Verdict {
        IdleHolds.verdict(file: path.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) })
    }

    /// A folder the app can write and the test read: the simulator's shared resources, else the runner's own temp.
    private static let directory: URL = {
        let shared = ProcessInfo.processInfo.environment["SIMULATOR_SHARED_RESOURCES_DIRECTORY"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("tmp") }
        let url = shared ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}

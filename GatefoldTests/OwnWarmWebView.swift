import Foundation
import ReadiumNavigator
import Testing
@testable import Gatefold

/// A warm web view keep of each test's own (`ReaderHostController.warmWebViewInTests`): its hosts' navigators take a
/// web view from it and hand their closed book's on to it, never to the app's (`WarmWebView.shared`). A test that
/// asks whether a closed book's web view was kept, or which web view the next book took, would otherwise read another
/// test's: run beside each other, one test's next book took the web view the other's closed book handed on (probe run
/// 48077192077). On a suite, each test in it gets a keep of its own, let go when the test ends. It hears memory warnings
/// on a notification center of its own: posted to the app's, as WebWarmupTests posts them, they would empty it while
/// its test runs.
struct OwnWarmWebView: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let keep = await WarmWebView(notifications: NotificationCenter())
        do {
            try await ReaderHostController.$warmWebViewInTests.withValue(keep) { try await function() }
        } catch {
            await keep.release()
            throw error
        }
        await keep.release()
    }

    /// The running test's keep.
    @MainActor static var keep: WarmWebView {
        get throws { try #require(ReaderHostController.warmWebViewInTests, "the test has no keep of its own (`.ownWarmWebView`)") }
    }
}

extension Trait where Self == OwnWarmWebView {
    /// See `OwnWarmWebView`.
    static var ownWarmWebView: Self { Self() }
}

#if DEBUG
import UIKit

/// UI tests only (`LaunchOptions.endsAfterSeconds`): the app ends itself a set time after it first comes to the front,
/// so `DeadAppUITests` can find a wait on the reader stopping as the app dies under it, without a crash report that
/// would fail the run (scripts/ci-crashes.sh). Timed from the front, not the launch, so the test's `launch` has
/// returned and its wait has begun before the app goes, even on a starved runner.
enum EndItself {
    @MainActor private static var observer: NSObjectProtocol?

    @MainActor static func after(_ seconds: Double) {
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                guard let observer else { return }
                NotificationCenter.default.removeObserver(observer)
                Self.observer = nil
                readerLog.notice("launch: ending itself in \(seconds, privacy: .public) s (-GatefoldEndAfterSeconds)")
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
            }
        }
    }
}
#endif

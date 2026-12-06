import Foundation
import UIKit

/// Probe: how long main is held in the 4 s after he leaves the app. A thread pings main every 10 ms and adds up each
/// answer's wait past 50 ms; a wait past 2.5 s (the app suspended) ends the watch.
enum LeaveWatch {
    @MainActor private static var observer: NSObjectProtocol?
    @MainActor static func start() {
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            let arm = LaunchOptions.leaveArm
            Thread.detachNewThread { watch(arm: arm) }
        }
    }

    private static func watch(arm: String) {
        var longest = 0.0, blocked = 0.0, pings = 0
        var ended = "4 s"
        let start = CFAbsoluteTimeGetCurrent()
        while CFAbsoluteTimeGetCurrent() - start < 4 {
            let sent = CFAbsoluteTimeGetCurrent()
            let answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            if answered.wait(timeout: .now() + 2.5) == .timedOut { ended = "suspended"; break }
            let lag = (CFAbsoluteTimeGetCurrent() - sent) * 1000
            pings += 1
            longest = max(longest, lag)
            if lag > 50 { blocked += lag }
            Thread.sleep(forTimeInterval: 0.01)
        }
        readerLog.notice("leave watch: arm \(arm, privacy: .public) longest \(Int(longest), privacy: .public) ms, held \(Int(blocked), privacy: .public) ms in waits past 50 ms, \(pings, privacy: .public) pings, ended \(ended, privacy: .public)")
    }
}

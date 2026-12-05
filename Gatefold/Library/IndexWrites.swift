import Foundation
import Synchronization
import UIKit

/// Writes the shelf's index (`library.json`) off main. An atomic write ends in an fsync, and after a Cloud merge one
/// held main 1.0 and 1.3 s as books opened on CI (main run 47495340665; desk evidence jank-rank, top-2026-12-05.md),
/// the same as the page counts' writes before them (`ScreenPages.save`). The books are encoded on the caller, so each
/// write saves the shelf as it was when it was asked for. Every store's writes go in order on one queue, so a store
/// opened on the same folder reads what the last one saved once they are made (`waitForWrites`).
///
/// The index holds his reading place, so a write still on its way as he leaves must reach the disk before the app can
/// be ended. On CI one didn't: the leave wrote his turn's page, the app was quit about 3 s later with main held and the
/// process unscheduled, and the relaunch opened on the page he had turned from (main run 47534039965,
/// QuickLeaveUITests:130, gatefold#1050). So his place goes at `.userInitiated`, a background task covers the writes on
/// their way, and the leave waits a bounded time for the ones already asked for (`appLeft`). Nothing else waits: main
/// never blocks on a write while he reads.
final class IndexWrites: Sendable {
    private static let queue = DispatchQueue(label: "bot.ouro.gatefold.library-index", qos: .utility)

    /// The longest the leave waits for the writes on their way. iOS gives a leaving app about 5 s.
    static let leaveWait: DispatchTimeInterval = .seconds(2)

    /// Tests only: for each write, whether it ran on the main thread, and at what quality of service.
    private let made = Mutex<[(onMain: Bool, qos: DispatchQoS.QoSClass)]>([])
    var wroteOnMain: [Bool] { made.withLock { $0.map(\.onMain) } }
    var wroteAt: [DispatchQoS.QoSClass] { made.withLock { $0.map(\.qos) } }

    /// Tests only (`hold`): each holding store's writes, asked for but not yet on the queue, as a queue the system
    /// gives no time leaves them.
    private static let held = Mutex<[ObjectIdentifier: [@Sendable () -> Void]]>([:])

    /// `place`: the write carries his reading place, and goes at `.userInitiated`.
    @MainActor func write(_ books: [LibraryBook], to url: URL, place: Bool = false) {
        guard let data = try? JSONEncoder().encode(books) else { return }
        Self.watchLeaving()
        OnTheirWay.began()
        let work: @Sendable () -> Void = { [self] in
            made.withLock { $0.append((Thread.isMainThread, DispatchQoS.QoSClass(rawValue: qos_class_self()) ?? .unspecified)) }
            try? data.write(to: url, options: .atomic)
            DispatchQueue.main.async { MainActor.assumeIsolated { OnTheirWay.ended() } }
        }
        let id = ObjectIdentifier(self)
        if Self.held.withLock({ held in held[id]?.append(work); return held[id] != nil }) { return }
        Self.queue.async(qos: place ? .userInitiated : .utility, flags: .enforceQoS, execute: work)
    }

    /// Returns once every write asked for so far has been made. A store waits for them before it reads the index, and
    /// before it clears its folder, so no write lands late on top of either.
    static func waitForWrites() {
        releaseHeld()
        queue.sync {}
    }

    /// He left the app (`didEnterBackground`) or it is ending (`willTerminate`). Waits for the writes already asked
    /// for, at most `leaveWait`, at `.userInitiated`, so the writes ahead of it are raised to that too. Writes asked for
    /// after it aren't waited for; the background task still covers them.
    @MainActor static func appLeft() {
        releaseHeld()
        let waiting = OnTheirWay.count
        guard waiting > 0 else { return }
        let started = ContinuousClock.now
        let done = DispatchSemaphore(value: 0)
        queue.async(qos: .userInitiated, flags: .enforceQoS) { done.signal() }
        let made = done.wait(timeout: .now() + leaveWait) == .success
        let ms = (ContinuousClock.now - started) / .milliseconds(1)
        readerLog.notice("index: \(made ? "made" : "still not made", privacy: .public) the \(waiting, privacy: .public) writes on their way as he left, after \(Int(ms), privacy: .public) ms")
    }

    /// Once, at the first write: `appLeft` as he leaves and as the app ends.
    @MainActor private static func watchLeaving() {
        guard !watching else { return }
        watching = true
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { appLeft() } }
        }
    }
    @MainActor private static var watching = false

    /// The index writes asked for and not yet made, and one background task over them. It begins with the first and
    /// ends when the last has returned, so a write on its way as he leaves is made even when iOS would suspend the app.
    @MainActor private enum OnTheirWay {
        static var count = 0
        static var task: UIBackgroundTaskIdentifier = .invalid

        static func began() {
            count += 1
            guard task == .invalid else { return }
            task = UIApplication.shared.beginBackgroundTask(withName: "Save the shelf's index") {
                // iOS ended the time: the writes still on their way are made when the app next runs.
                MainActor.assumeIsolated { end() }
            }
        }

        static func ended() {
            count = max(0, count - 1)
            if count == 0 { end() }
        }

        private static func end() {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
    }

    // MARK: Tests

    /// Holds this store's writes off the queue: each waits, as on a loaded system that gives a `.utility` queue no
    /// time before the app is ended (main run 47534039965, gatefold#1050). A wait for the writes (`appLeft`,
    /// `waitForWrites`) puts them on the queue, as being waited for gets a queue its time.
    func hold() {
        let id = ObjectIdentifier(self)
        Self.held.withLock { if $0[id] == nil { $0[id] = [] } }
    }

    /// The app is ended: the writes still held are never made. Ends the hold.
    @MainActor func dropHeld() {
        let dropped = Self.held.withLock { $0.removeValue(forKey: ObjectIdentifier(self)) } ?? []
        for _ in dropped { OnTheirWay.ended() }
    }

    private static func releaseHeld() {
        let works = held.withLock { held in
            let works = held.values.flatMap { $0 }
            for id in held.keys { held[id] = [] }
            return works
        }
        for work in works { queue.async(qos: .userInitiated, flags: .enforceQoS, execute: work) }
    }
}

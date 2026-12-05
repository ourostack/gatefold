import Foundation
import Synchronization

/// Writes the shelf's index (`library.json`) off main. An atomic write ends in an fsync, and after a Cloud merge one
/// held main 1.0 and 1.3 s as books opened on CI (main run 47495340665; desk evidence jank-rank, top-2026-12-05.md),
/// the same as the page counts' writes before them (`ScreenPages.save`). The books are encoded on the caller, so each
/// write saves the shelf as it was when it was asked for. Every store's writes go in order on one queue, so a store
/// opened on the same folder reads what the last one saved once they are made (`waitForWrites`).
final class IndexWrites: Sendable {
    private static let queue = DispatchQueue(label: "bot.ouro.gatefold.library-index", qos: .utility)

    /// Tests only: for each write, whether it ran on the main thread, and at what quality of service.
    private let made = Mutex<[(onMain: Bool, qos: DispatchQoS.QoSClass)]>([])
    var wroteOnMain: [Bool] { made.withLock { $0.map(\.onMain) } }
    var wroteAt: [DispatchQoS.QoSClass] { made.withLock { $0.map(\.qos) } }

    /// Tests only (`hold`): each holding store's writes, asked for but not yet on the queue, as a queue the system
    /// gives no time leaves them.
    private static let held = Mutex<[ObjectIdentifier: [@Sendable () -> Void]]>([:])

    /// `place`: the write carries his reading place.
    func write(_ books: [LibraryBook], to url: URL, place: Bool = false) {
        guard let data = try? JSONEncoder().encode(books) else { return }
        let work: @Sendable () -> Void = { [self] in
            made.withLock { $0.append((Thread.isMainThread, DispatchQoS.QoSClass(rawValue: qos_class_self()) ?? .unspecified)) }
            try? data.write(to: url, options: .atomic)
        }
        let id = ObjectIdentifier(self)
        if Self.held.withLock({ held in held[id]?.append(work); return held[id] != nil }) { return }
        Self.queue.async(execute: work)
    }

    /// Returns once every write asked for so far has been made. A store waits for them before it reads the index, and
    /// before it clears its folder, so no write lands late on top of either.
    static func waitForWrites() { queue.sync {} }

    /// He left the app (the `.background` phase) or it is ending: what the index's writes do then. Nothing yet
    /// (gatefold#1050).
    @MainActor static func appLeft() {}

    // MARK: Tests

    /// Holds this store's writes off the queue: each waits, as on a loaded system that gives a `.utility` queue no
    /// time before the app is ended (main run 47534039965, gatefold#1050).
    func hold() {
        let id = ObjectIdentifier(self)
        Self.held.withLock { if $0[id] == nil { $0[id] = [] } }
    }

    /// The app is ended: the writes still held are never made. Ends the hold.
    func dropHeld() { _ = Self.held.withLock { $0.removeValue(forKey: ObjectIdentifier(self)) } }
}

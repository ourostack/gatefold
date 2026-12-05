import Foundation
import Synchronization

/// Writes the shelf's index (`library.json`) off main. An atomic write ends in an fsync, and after a Cloud merge one
/// held main 1.0 and 1.3 s as books opened on CI (main run 47495340665; desk evidence jank-rank, top-2026-12-05.md),
/// the same as the page counts' writes before them (`ScreenPages.save`). The books are encoded on the caller, so each
/// write saves the shelf as it was when it was asked for. Every store's writes go in order on one queue, so a store
/// opened on the same folder reads what the last one saved once they are made (`waitForWrites`).
final class IndexWrites: Sendable {
    private static let queue = DispatchQueue(label: "bot.ouro.gatefold.library-index", qos: .utility)

    /// Tests only: for each write, whether it ran on the main thread.
    private let onMain = Mutex<[Bool]>([])
    var wroteOnMain: [Bool] { onMain.withLock { $0 } }

    func write(_ books: [LibraryBook], to url: URL) {
        guard let data = try? JSONEncoder().encode(books) else { return }
        Self.queue.async { [onMain] in
            onMain.withLock { $0.append(Thread.isMainThread) }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Returns once every write asked for so far has been made. A store waits for them before it reads the index, and
    /// before it clears its folder, so no write lands late on top of either.
    static func waitForWrites() { queue.sync {} }
}

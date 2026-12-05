import Foundation
import Synchronization

/// Writes the shelf's index (`library.json`).
final class IndexWrites: Sendable {
    /// Tests only: for each write, whether it ran on the main thread.
    private let onMain = Mutex<[Bool]>([])
    var wroteOnMain: [Bool] { onMain.withLock { $0 } }

    func write(_ books: [LibraryBook], to url: URL) {
        onMain.withLock { $0.append(Thread.isMainThread) }
        if let data = try? JSONEncoder().encode(books) { try? data.write(to: url, options: .atomic) }
    }

    /// Returns once every write asked for has been made.
    static func waitForWrites() {}
}

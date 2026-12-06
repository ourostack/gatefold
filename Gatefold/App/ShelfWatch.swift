#if DEBUG
import Foundation
import Observation

/// Probe only: logs each change to what the shelf observes, and each build of the shelf's content, so a run's log
/// says which change built the shelf beneath a reopened book as the iPad turned.
@MainActor
enum ShelfWatch {
    private static var started = false

    static func start(_ app: AppModel) {
        guard LaunchOptions.isUITest, !started else { return }
        started = true
        let lib = app.library
        books(lib, last: lib.books)
        watch("library.downloads") { _ = lib.downloads }
        watch("library.downloadProgress") { _ = lib.downloadProgress }
        watch("library.covers") { _ = lib.covers }
        watch("library.isRefreshing") { _ = lib.isRefreshing }
        watch("library.hasRefreshed") { _ = lib.hasRefreshed }
        watch("library.syncProblem") { _ = lib.syncProblem }
        watch("library.lastSynced") { _ = lib.lastSynced }
        watch("library.lastError") { _ = lib.lastError }
        watch("library.openRequest") { _ = lib.openRequest }
        watch("app.account") { _ = app.account }
        watch("app.accountInitial") { _ = app.accountInitial }
        watch("app.hasStarted") { _ = app.hasStarted }
        watch("app.needsReconnect") { _ = app.needsReconnect }
        watch("app.readerShowing") { _ = app.readerShowing }
        watch("app.lastArrival") { _ = app.lastArrival }
        watch("app.hasOnboarded") { _ = app.hasOnboarded }
        watch("app.folder.name") { _ = app.folder.name }
    }

    private static func watch(_ name: String, _ read: @escaping @MainActor () -> Void) {
        withObservationTracking { read() } onChange: {
            Task { @MainActor in
                readerLog.notice("shelf watch: \(name, privacy: .public) changed")
                watch(name, read)
            }
        }
    }

    /// The books, with which book changed and in which of its fields.
    private static func books(_ lib: LibraryStore, last: [LibraryBook]) {
        withObservationTracking { _ = lib.books } onChange: {
            Task { @MainActor in
                let now = lib.books
                let before = Dictionary(last.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                var changes: [String] = []
                for book in now {
                    guard let old = before[book.id] else { changes.append("\(book.id) added"); continue }
                    guard old != book else { continue }
                    let a = Mirror(reflecting: old).children, b = Mirror(reflecting: book).children
                    let fields = zip(a, b).compactMap { x, y in String(describing: x.value) == String(describing: y.value) ? nil : x.label }
                    changes.append("\(book.id) \(fields.joined(separator: ","))")
                }
                if now.count != last.count { changes.append("count \(last.count) -> \(now.count)") }
                readerLog.notice("shelf watch: library.books changed: \(changes.isEmpty ? "nothing differs" : changes.joined(separator: "; "), privacy: .public)")
                books(lib, last: now)
            }
        }
    }
}
#endif

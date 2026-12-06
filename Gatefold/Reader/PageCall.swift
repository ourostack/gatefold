import WebKit

/// Asks a page a script that waits on the page (its frames, its timers), with a deadline of the app's own. WebKit
/// suspends the process of a page out of every window: its frames and timers stop, so the page's own deadline never
/// comes, and a call awaiting it never answers. An `await` on WebKit's own async call then holds its task, and all the
/// task holds, until the page runs again; a closed reader's page may never. A reader's hit-map read, asked as its book
/// closed, held the reader, its navigator and the web view handed on to the next book for good (NavigatorReleaseTests,
/// run 47645117846). Asked here with a completion handler, the page holds only the call's wait, and the caller goes on
/// at the deadline.
@MainActor
enum PageCall {
    /// `body` run as an async function in `web`'s page world, its answer read by `read`; nil when the script fails, or
    /// when it hasn't answered within `limit`.
    static func ask<T: Sendable>(_ web: WKWebView, _ body: String, arguments: [String: Any] = [:], within limit: Duration,
                       _ read: @escaping @MainActor (Any?) -> T?) async -> T? {
        let wait = PageCallWait<T>()
        web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            wait.end(read(try? result.get()))
        }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { wait.end(nil) }
        }
        let answer = await withCheckedContinuation { (done: CheckedContinuation<T?, Never>) in wait.wait(done) }
        timer.cancel()
        return answer
    }
}

/// One answer, the page's or the deadline's, whichever comes first.
@MainActor
private final class PageCallWait<T: Sendable> {
    private var done: CheckedContinuation<T?, Never>?
    private var answer: T??

    func wait(_ continuation: CheckedContinuation<T?, Never>) {
        if let answer { continuation.resume(returning: answer) } else { done = continuation }
    }

    func end(_ value: T?) {
        guard answer == nil else { return }
        answer = .some(value)
        done?.resume(returning: value)
        done = nil
    }
}

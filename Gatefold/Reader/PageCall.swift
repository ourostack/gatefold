import WebKit

/// A reader's calls to its page that wait on the page (its frames, its timers). WebKit suspends the process of a page
/// out of every window: its frames and timers stop, so the page's own deadline never comes, and a call awaiting it
/// never answers. An `await` on WebKit's own async call then holds its task, and all the task holds, until the page runs
/// again; a closed reader's page may never. A reader's hit-map read, asked as its book closed, held the reader, its
/// navigator and the web view handed on to the next book for good (NavigatorReleaseTests, run 47645117846).
///
/// Asked here with a completion handler, the page holds only the call's wait. The reader ends its calls when it closes
/// (`cancelAll`), so a closed reader is let go at once. Each call also has a deadline of the app's own, as a backstop:
/// on a live page one that comes means something is wrong, so it is logged with the call's name and how long it waited.
@MainActor
final class PageCalls {
    private var waits: [Int: (Any?) -> Void] = [:]
    private var next = 0
    private(set) var closed = false

    /// Calls under way, for tests.
    var pending: Int { waits.count }
    /// Calls whose page hadn't answered by their deadline, for tests.
    private(set) var deadlinesMissed = 0

    /// `body` run as an async function in `web`'s page world, its answer read by `read`; nil when the script fails,
    /// when it hasn't answered within `limit`, or when the calls end first (`cancelAll`) or its task is cancelled. `name`
    /// says which call it was in the log, when its deadline comes.
    func ask<T: Sendable>(_ name: String, _ web: WKWebView, _ body: String, arguments: [String: Any] = [:],
                          within limit: Duration, _ read: @escaping @MainActor (Any?) -> T?) async -> T? {
        if closed || Task.isCancelled { return nil }
        let wait = PageCallWait<T>()
        let id = next
        next += 1
        waits[id] = { _ in wait.end(nil) }
        let asked = ContinuousClock.now
        web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            wait.end(read(try? result.get()))
        }
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, wait.end(nil) else { return }
            self?.deadlinesMissed += 1
            let waited = (ContinuousClock.now - asked).milliseconds
            readerLog.error("page call: \(name, privacy: .public) had no answer at its deadline, after \(waited, privacy: .public) ms")
        }
        // A call whose task is cancelled ends then, unlogged: a newer hit-map read cancels the one before it. Three reads
        // asked as a chapter loaded each waited out their 5 s and logged it, two of them already cancelled (Real unfold at
        // 0.12, main run 47667449232).
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<T?, Never>) in wait.wait(done) }
        } onCancel: {
            Task { @MainActor in wait.end(nil) }
        }
        timer.cancel()
        waits[id] = nil
        return answer
    }

    /// Ends every call under way with no answer, at once, and every later call before it is asked: the reader closed,
    /// or its page was handed on.
    func cancelAll() {
        closed = true
        let ending = waits.values
        waits.removeAll()
        ending.forEach { $0(nil) }
    }
}

/// One answer, the page's, the deadline's or the close's, whichever comes first.
@MainActor
private final class PageCallWait<T: Sendable> {
    private var done: CheckedContinuation<T?, Never>?
    private var answer: T??

    func wait(_ continuation: CheckedContinuation<T?, Never>) {
        if let answer { continuation.resume(returning: answer) } else { done = continuation }
    }

    /// True when this was the call's answer, false when it had one already.
    @discardableResult
    func end(_ value: T?) -> Bool {
        guard answer == nil else { return false }
        answer = .some(value)
        done?.resume(returning: value)
        done = nil
        return true
    }
}

private extension Duration {
    var milliseconds: Int { Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000) }
}

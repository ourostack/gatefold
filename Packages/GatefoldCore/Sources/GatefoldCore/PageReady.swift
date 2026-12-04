/// Whether the page in view is ready to be shown, from the page itself rather than from pictures of it (gatefold#850).
/// Every visible web view is asked at once (`ReaderJS.pageReady`): its fonts are ready, the images in view are
/// decoded, and two frames have passed with no resize of the page. The wait is one: ready only when every page says
/// so, and stale if any page was replaced while it was asked (its document gone, or another one answering). With no
/// answer by the deadline, or a page still resizing at the script's cap, the caller falls back to one picture.
public enum PageReady {
    /// One page's answer: the document that answered, the frames it waited, and whether it stopped resizing.
    public struct Answer: Equatable, Sendable {
        public var href: String
        public var frames: Int
        public var settled: Bool
        public init(href: String, frames: Int, settled: Bool) {
            self.href = href
            self.frames = frames
            self.settled = settled
        }
    }

    public enum Outcome: Equatable, Sendable {
        case ready
        /// Why the page's word can't be taken: the caller takes one picture instead.
        case fallback(String)
    }

    /// `asked`: each visible web view's document when it was asked; `answers`: theirs, in the same order, nil for
    /// none (its call failed, or the deadline came first).
    public static func judge(asked: [String], answers: [Answer?], timedOut: Bool) -> Outcome {
        guard !asked.isEmpty else { return .fallback("no page in view") }
        if timedOut, answers.contains(where: { $0 == nil }) || answers.count < asked.count { return .fallback("no answer in time") }
        for (i, href) in asked.enumerated() {
            guard i < answers.count, let answer = answers[i] else { return .fallback("stale: page \(i + 1) gave no answer") }
            guard answer.href == href else { return .fallback("stale: page \(i + 1) is \(answer.href), asked of \(href)") }
            guard answer.settled else { return .fallback("page \(i + 1) still resizing at the cap") }
        }
        return .ready
    }
}

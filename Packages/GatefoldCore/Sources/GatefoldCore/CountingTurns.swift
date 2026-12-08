/// One book counts its pages at a time, and only a book he has opened: a book opened ahead of his tap, behind the
/// shelf, waits for the tap.
///
/// A count lays every chapter out in several web views behind the page. Three books opened ahead of a
/// tap counted at once on CI's iPad (13, 17 and 32 chapters, 168 to 219 s each, all overlapping), and the
/// app stopped answering until a UI query timed out (gatefold#113). One at a time, a fresh launch's counts behind
/// the shelf still held the shelf's frames for up to 1.4 s while he flicked it (probe run 47941870937).
@MainActor
public final class CountingTurns {
    private struct Ask {
        weak var owner: AnyObject?
        let id: ObjectIdentifier
        var opened: Bool
        /// Order of the first ask, so books opened one after another count in that order.
        let order: Int
        var start: @MainActor () -> Void
    }

    private var holder: Ask?
    private var waiting: [Ask] = []
    private var asked = 0

    public init() {}

    /// The book counting now, if any.
    public var counting: ObjectIdentifier? { holder?.id }

    /// `start` runs now when the book is on screen (`opened`) and no other book is counting, or once its turn comes.
    /// A book behind the shelf waits until it is opened (`opened(_:)`). A second ask by the same book replaces its
    /// first; the book counting now starts again at once.
    public func ask(_ owner: AnyObject, opened: Bool, start: @escaping @MainActor () -> Void) {
        let id = ObjectIdentifier(owner)
        if var current = holder, current.id == id {
            current.start = start
            holder = current
            start()
            return
        }
        var order: Int
        var wasOpened = false
        if let i = waiting.firstIndex(where: { $0.id == id }) {
            order = waiting[i].order
            wasOpened = waiting[i].opened
            waiting.remove(at: i)
        } else {
            asked += 1
            order = asked
        }
        waiting.append(Ask(owner: owner, id: id, opened: opened || wasOpened, order: order, start: start))
        next()
    }

    /// Whether `owner` is counting or has a count waiting.
    public func holds(_ owner: AnyObject) -> Bool {
        let id = ObjectIdentifier(owner)
        return holder?.id == id || waiting.contains { $0.id == id }
    }

    /// `owner` became the book on screen (he tapped a book opened ahead of the tap): its count may start.
    public func opened(_ owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting[i].opened = true
        next()
    }

    /// `owner`'s count ended or stopped, or the book went: the next one waiting starts.
    public func done(_ owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        waiting.removeAll { $0.id == id }
        if holder?.id == id {
            holder = nil
            next()
        }
    }

    private func next() {
        waiting.removeAll { $0.owner == nil }
        if let current = holder, current.owner == nil { holder = nil }
        guard holder == nil,
              let pick = waiting.indices.filter({ waiting[$0].opened }).min(by: { waiting[$0].order < waiting[$1].order })
        else { return }
        let chosen = waiting.remove(at: pick)
        holder = chosen
        chosen.start()
    }
}

/// Where a place's first words sit in the spread on screen.
public enum WordsSide: Int, Sendable {
    case before = -1
    case left = 0
    case right = 1
    case after = 2
}

/// The page the spread is laid out on, as the settler sees it. The reader's web view answers these
/// from the page; a test answers them from a model of columns.
@MainActor
public protocol SpreadSurface: AnyObject {
    /// Which page of the spread the place's words start on; nil when they are not in this chapter.
    func wordsSide() async -> WordsSide?
    /// Starts a new column at the words when they sit well down their column; true when a break went in.
    func pinWords() async -> Bool
    /// Puts the blank verso in or takes it out: every page moves one side over.
    func toggleVerso() async
    /// Navigates to the progression the place was saved with, which is the old layout's.
    func goToSavedPlace() async
    /// Navigates to the spread that holds the words, by where they are in this layout.
    func goToWords() async
    func stepSpread(forward: Bool) async
    /// A value that changes while the layout or the page is still moving.
    func stillness() async -> String?
    /// One short wait.
    func beat() async
    /// True while something stands over the page (a reflow's cover, the reopen picture, a jump's veil),
    /// so a move is not seen. False on a spread the reader is reading. Asked before
    /// every move, since a cover can lift while the settle runs.
    var isCovered: Bool { get }
    /// Puts a picture of the page as it is over it, so the moves that follow are not seen one by one;
    /// false when no picture could be taken.
    func hold() async -> Bool
    /// Takes the picture away. `landed`: onto the page as the moves left it, as one change; otherwise
    /// (the settle was overtaken) at once, so the reader's own move is never hidden under it. `current`: the settle
    /// is still wanted, asked again while the page beneath paints (`SettlePicture.letGo`).
    func release(landed: Bool, current: () -> Bool) async
}

public extension SpreadSurface {
    var isCovered: Bool { true }
    func hold() async -> Bool { true }
    func release(landed: Bool, current: () -> Bool) async {}
}

/// Brings a spread opened on a place so the place's words start its left page. Every move is judged by
/// measuring the page again once it has stopped moving, because the navigator's own relayout and the
/// restore's edits to the page land in any order.
public enum SpreadSettler {
    /// Why the spread is being settled.
    public enum Purpose: Sendable {
        /// A reflow or an open placing his place in a layout: may put a column break in at his words.
        case restore
        /// Another look at a spread he is already reading: never re-paginates it.
        case recheck
    }

    /// How many reads of `stillness` one settle may make, across all its passes. Counted in reads, not
    /// seconds: each read is a script on the page, and on a busy device eight passes of twelve reads ran
    /// past the reflow's 12 s watchdog, which started the restore (and this) again, three times an open.
    public static let readBudget = 32

    /// How many reads a landing may spend waiting for a spread still loading to answer (`settleOnLeft`'s `loadReads`),
    /// on top of `readBudget`. On CI a Cloud place's page took 4.7 s and 18.8 s to load (#660's run 46131982061);
    /// the app's beat is 120 ms, so 100 reads wait 12 s or more. A landing that judged the page before it loaded
    /// left it wherever Readium's load put it, a spread from the one the same place lands on otherwise (gatefold#29).
    public static let landingLoadReads = 100

    /// Reads the page until it answers, up to `reads` reads. Returns how many went unanswered.
    @MainActor
    private static func waitForAnswer(_ s: SpreadSurface, current: () -> Bool, reads: Int) async -> Int {
        var unanswered = 0
        while unanswered < reads, current() {
            if await s.stillness() != nil { return unanswered }
            unanswered += 1
            await s.beat()
        }
        return unanswered
    }

    /// Waits until two reads of `stillness` agree, up to `reads` reads. Returns how many reads it made.
    @MainActor
    @discardableResult
    static func waitStill(_ s: SpreadSurface, current: () -> Bool, reads: Int = 12) async -> Int {
        await wait(s, current: current, reads: reads).reads
    }

    /// Waits until the page stands still, as every settle here judges it: two reads of `stillness` in a row agree, a
    /// read with no answer (a page still loading) never counting as still. At most `reads` reads, the hard limit: true
    /// when the page stood still within them, false when it ran out of reads or `current` went false.
    @MainActor
    public static func waitUntilStill(stillness: @MainActor () async -> String?, beat: @MainActor () async -> Void,
                                      current: () -> Bool, reads: Int) async -> Bool {
        guard reads > 1, current() else { return false }
        var last = await stillness()
        for _ in 1..<reads {
            await beat()
            guard current() else { return false }
            let now = await stillness()
            if let now, now == last { return true }
            last = now
        }
        return false
    }

    /// The wait, and whether the page answered its last two reads. A read with no answer (a spread still
    /// loading, where a script never runs) never agrees with another: two of them are not a still page, and a
    /// wait that ends on one, or on a first answer after them, has not seen the page loaded (gatefold#29).
    @MainActor
    private static func wait(_ s: SpreadSurface, current: () -> Bool, reads: Int) async -> (reads: Int, answered: Bool) {
        guard reads > 0 else { return (0, false) }
        var last = await s.stillness()
        var before: String?
        var made = 1
        while made < reads {
            await s.beat()
            guard current() else { return (made, last != nil && before != nil) }
            let now = await s.stillness()
            made += 1
            if let now, now == last { return (made, true) }
            before = last
            last = now
        }
        return (made, last != nil && before != nil)
    }

    /// How a settle ended: `moved` as `keepOnLeft` returns it, and whether it ended on a measurement of the page,
    /// as it answered, that found the words starting the left page. False when it ran out of reads or passes, the
    /// words were not found, or the page never answered: a landing then says nothing about the words on top.
    public struct Settled: Sendable, Equatable {
        public let moved: Bool?
        public let wordsOnLeft: Bool
    }

    /// True when the page was moved, nil when the words were already right or are not here.
    ///
    /// Each pass waits for the page to stand still, then measures where the words are and makes one
    /// move. It ends only on a measurement taken after a still page finds the words on the left, and a
    /// move is always followed by one more such measurement. A move is never judged from the page as it
    /// was before the move, or from the progression the place was saved with (that is the old
    /// layout's, and means another page once a verso or a column break has gone in).
    ///
    /// Whether a column break goes in at his words depends only on `purpose`, never on whether a cover
    /// happens to still be up: a `.restore` (a reflow or an open placing his place in a layout) may put
    /// one in, a `.recheck` of a spread he is already reading never does, so his words already on the
    /// left page stay where he is reading them (gatefold#108: the break went in only while covered, so
    /// one place at one size paginated two ways, and a reopen came back part of a page past his spread).
    /// Any moves made on a page he can see are held behind a picture of it and shown as one change
    /// (build 20: a late look for his words moved the spread under his eyes, the verso's in-between
    /// spread and then his own).
    @MainActor
    public static func keepOnLeft(_ s: SpreadSurface, current: () -> Bool, maxPasses: Int = 8,
                                  purpose: Purpose) async -> Bool? {
        await settleOnLeft(s, current: current, maxPasses: maxPasses, purpose: purpose).moved
    }

    /// `keepOnLeft`, and whether it ended with the words judged on the left page (`Settled`). `loadReads`: reads it may
    /// also spend, before a pass, waiting for a page that doesn't answer (a spread still loading) to answer
    /// (`landingLoadReads`); none by default, since a reflow's restore has its own 12 s watchdog.
    @MainActor
    public static func settleOnLeft(_ s: SpreadSurface, current: () -> Bool, maxPasses: Int = 8,
                                    purpose: Purpose, loadReads: Int = 0) async -> Settled {
        var held = false
        let result = await settle(s, current: current, maxPasses: maxPasses, breaksColumns: purpose == .restore,
                                  loadReads: loadReads) {
            // Before every move: a cover that was up when the settle began may have lifted since.
            guard !held, !s.isCovered else { return }
            held = await s.hold()
        }
        if held { await s.release(landed: current(), current: current) }
        return result
    }

    @MainActor
    private static func settle(_ s: SpreadSurface, current: () -> Bool, maxPasses: Int, breaksColumns: Bool,
                               loadReads: Int, beforeMove: () async -> Void) async -> Settled {
        var moved = false
        var pinTried = false
        var confirmed = false
        var readsLeft = readBudget
        var loadLeft = loadReads
        for _ in 0..<maxPasses {
            guard current(), readsLeft > 0 else { return Settled(moved: current() && moved ? true : nil, wordsOnLeft: false) }
            // A spread still loading answers no script, the words' side's included: waited for first, from its own reads.
            if loadLeft > 0 { loadLeft -= await waitForAnswer(s, current: current, reads: loadLeft) }
            guard current() else { return Settled(moved: nil, wordsOnLeft: false) }
            let waited = await wait(s, current: current, reads: min(12, readsLeft))
            readsLeft -= waited.reads
            guard current(), let side = await s.wordsSide() else { return Settled(moved: moved ? true : nil, wordsOnLeft: false) }
            switch side {
            case .before, .after:
                await beforeMove()
                await s.goToWords()
            case .left, .right:
                // Words read on a page that never answered may be a spread still loading, which Readium then
                // puts back where the jump sent it (gatefold#29), and a column break tried there fails and is
                // never tried again: look again.
                guard waited.answered else { continue }
                if !pinTried {
                    pinTried = true
                    if breaksColumns {
                        // A break moves the page: on one he can see, it is held behind a picture first.
                        await beforeMove()
                        if await s.pinWords() {
                            await s.goToWords()
                            moved = true
                            confirmed = false
                            continue
                        }
                    }
                }
                if side == .left {
                    if !moved || confirmed { return Settled(moved: moved ? true : nil, wordsOnLeft: true) }
                    confirmed = true
                    continue
                }
                await beforeMove()
                await s.toggleVerso()
                await beforeMove()
                await s.goToWords()
            }
            moved = true
            confirmed = false
        }
        return Settled(moved: moved ? true : nil, wordsOnLeft: false)
    }
}

/// The picture a settle holds over a spread he is reading (`SpreadSurface.hold`), let go once the page beneath it has
/// painted as the moves left it.
public enum SettlePicture {
    public enum LetGo: Equatable {
        /// Faded onto the page beneath: one change.
        case fade
        /// Taken away at once: a move of his came while the page painted, and nothing may stand over his page.
        case drop
        /// Already taken by something else (a reflow made it its cover, or a newer settle's replaced it).
        case gone
    }

    /// How the picture is let go. `painted` waits for the page beneath to paint, ending early once `current` is
    /// false; `current` says the settle is still wanted (no move or touch of his, no reflow, no close); `held` says
    /// the picture is still the one up.
    @MainActor
    public static func letGo(painted: () async -> Void, current: () -> Bool, held: () -> Bool) async -> LetGo {
        await painted()
        guard held() else { return .gone }
        return current() ? .fade : .drop
    }
}

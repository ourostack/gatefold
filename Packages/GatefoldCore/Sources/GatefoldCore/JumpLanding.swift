import Foundation
/// A jump to a place, sent until the page says it is there.
///
/// A web view still loading takes a jump, opens the jump's file at its first page and drops the place
/// inside it (CI's Duo: a jump to 0.993 opened at 0.938, its file's start, and stayed there while the
/// web view took 27 s to load). Waiting longer never brings it; sending the jump again does.
@MainActor
public enum JumpLanding {
    /// How many reads of the page's place one landing may make. Counted in reads, not seconds.
    public static let reads = 150
    /// While the page is short, the jump is sent again once every this many reads.
    public static let resendEvery = 10
    /// A page already on screen whose report still names another (Readium placed a fragment itself as its file
    /// loaded, and reports it a beat later): how many reads its report is waited for before the jump is sent
    /// there, so Readium names it (main run 46178410452: the report came 270 ms after the page).
    public static let reportReads = 10
    /// Reads more a landing may make while the page says its chapter is still loading: a slow load is
    /// waited for, not given up on (gatefold#170: CI's iPad gave Back up after 150 reads with the chapter
    /// still on its way). Past them the load has died.
    public static let loadingReads = 450
    /// How long a veil may hold the screen over a jump still on its way: on the clock, not in beats. A
    /// beat is a 200 ms sleep that stretches under load (CI's iPad at load 360: 150 beats took 31.9 s),
    /// and a veil held past this is a frozen screen however slow the device. 5 s, from evidence:
    /// - CI's healthy jump veils (189 that lifted with no let-go, in four green main runs on 2026-11-28)
    ///   lifted by 32.0 s at the 95th percentile, and CI opens a book about 6 times slower than a device
    ///   does (a tap's first page: CI's median 9.6 s, the device's 1 to 2 s), so a device's 95th is about 5 s.
    /// - On a device, PostHog's counts hold 1 jump (lifted in under 1 s) and 4 opens (1 to 2 s): too few to
    ///   set the number alone, but none near it.
    /// 30 s held his screen like a panel he couldn't dismiss (Ari); a tap on the veil lets it go sooner.
    public static let veilLimit: Duration = .seconds(5)

    /// Whether a jump puts up the veil: the old page pictured and held, dimmed, until the new one is pictured under it.
    /// `shown` is the document on screen, as Readium last named it; `target` the jump's. A jump within the document on
    /// screen is a scroll of a page already laid out: ten search jumps inside the chapter he read never laid it out
    /// again (probe run 46685892098), yet the veil held each for 1.0 to 1.5 s, most of it picturing the old page and the
    /// new. Into another document, or with none named yet, the page loads and lays out, so the veil stays.
    public static func veils(from shown: String?, to target: String) -> Bool {
        guard let shown else { return true }
        return !ContentsIndex.sameResource(shown, target)
    }

    /// One veil's limit, from the moment its watch began: reached once `limit` (`veilLimit`) has passed on
    /// the clock, once he has tapped the veil, or after `reads` beats where beats take no time (tests'
    /// yields), whichever comes first. A beat is never shorter than 200 ms on a device, so there the clock
    /// or his tap always comes first. A main thread held between two looks makes the let-go late by as much
    /// (CI's iPad: held up to 10 s in the undo shards), so the look before the one that reached the limit is
    /// kept too: under the limit, the veil let go at its first look past it.
    @MainActor public final class VeilLimit {
        private let start: ContinuousClock.Instant
        private let now: () -> ContinuousClock.Instant
        private let limit: Duration
        private let tapped: () -> Bool
        private let reads: Int
        private var lastLook: Duration?
        private var lookBefore: Duration?
        /// `reads`: the beats after which it is reached however little time they took (a UI test that sets its own
        /// limit takes them away, so only the clock or a tap lets go).
        public init(now: @escaping () -> ContinuousClock.Instant = { .now }, limit: Duration = JumpLanding.veilLimit,
                    reads: Int = JumpLanding.reads, tapped: @escaping () -> Bool = { false }) {
            self.now = now
            self.limit = limit
            self.reads = reads
            self.tapped = tapped
            start = now()
        }
        /// How long the veil has been up.
        public var held: Duration { now() - start }
        public func reached(beats: Int) -> Bool {
            let at = held
            lookBefore = lastLook
            lastLook = at
            return beats >= reads || at >= limit || tapped()
        }
        /// He tapped the veil since its watch began.
        public var byTap: Bool { tapped() }
        /// For a log line or a test's marker: the seconds held and, after them, where the look before was
        /// ("tap" first when his tap let it go).
        public var letGo: String {
            if byTap { return "tap after \(heldSeconds)" }
            return beforeSeconds.map { "\(heldSeconds) after \($0)" } ?? heldSeconds
        }
        /// `held` in seconds, for a log line or a test's marker.
        public var heldSeconds: String { Self.seconds(held) }
        /// The time held at the look before the last one, in seconds, rounded down (4.96 s is "4.9", under a 5 s
        /// limit); nil before two looks.
        public var beforeSeconds: String? {
            lookBefore.map { String(format: "%.1f", (Self.value($0) * 10 + 1e-9).rounded(.down) / 10) }
        }
        private static func seconds(_ d: Duration) -> String { String(format: "%.1f", value(d)) }
        private static func value(_ d: Duration) -> Double {
            let c = d.components
            return Double(c.seconds) + Double(c.attoseconds) / 1e18
        }
    }

    /// What one landing may still spend: a read while the chapter is loading comes from `loadingReads`
    /// until those run out, any other read from `reads`.
    @MainActor public struct Budget {
        public private(set) var spent = 0, waited = 0
        public init() {}
        /// Takes one read; false once the landing has none left.
        public mutating func take(loading: Bool) -> Bool {
            if loading, waited < JumpLanding.loadingReads { waited += 1; return true }
            guard spent < JumpLanding.reads else { return false }
            spent += 1
            return true
        }
    }

    /// Sends the jump (again while the page refuses it or shows somewhere else) until a read of the page
    /// on screen shows `target`. True once landed; false when the reads run out.
    ///
    /// Judged by the page, not by a slice of the book: landed means the screen is in the target's file and
    /// its range there, from where the page starts to where it ends, holds the target's place
    /// (`VisibleRange.contains`, half-open). A margin in book progression can't tell a file's start from a
    /// place a few pages in (run 42418233954 took 0.3003, its file's start, for a jump to 0.31). A target
    /// on its file's first page is on screen at the file's start, so it still lands at once.
    ///
    /// With `reported` (where the navigator says it is), that place must be on the same page too: the page
    /// can show the target before Readium's own report has caught up, and a landing taken then is kept at
    /// the report's place, the file start the jump passed through (gatefold#83).
    ///
    /// `stillWanted`: false once the landing has been overtaken (he moved meanwhile): it stops at once,
    /// with no beat after the jump that came back, and sends nothing more, so his newer page is never
    /// pulled back.
    public static func land(target: ReadingAnchor, go: () async -> Bool, visible: () async -> VisibleRange?,
                            reported: (() -> ReadingAnchor?)? = nil, stillWanted: () -> Bool = { true },
                            loading: () -> Bool = { false }, beat: () async -> Void) async -> Bool {
        let place = ReadingAnchor(href: target.href, progression: target.progression, text: nil)
        // A move of his before the first send: the jump is never sent over his new page.
        guard stillWanted() else { return false }
        var taken = await go()
        var budget = Budget(), read = 0
        while budget.take(loading: loading()) {
            read += 1
            // Asked the moment each jump comes back, before any beat: a beat lets the late jump's own report
            // run before the caller settles an overtaken trip (a freed Back's place was kept as his swipe).
            guard stillWanted() else { return false }
            await beat()
            guard stillWanted() else { return false }
            if taken, let range = await visible(), range.contains(place),
               reported.map({ $0().map(range.contains) ?? false }) ?? true { return true }
            // Asked again after the read: a read of a loading page can take long enough for him to move.
            if !taken || read % resendEvery == 0 { guard stillWanted() else { return false }; taken = await go() }
        }
        return false
    }
}

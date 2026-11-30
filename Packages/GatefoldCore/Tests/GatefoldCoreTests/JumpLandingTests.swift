import Testing
@testable import GatefoldCore

/// A web view that accepts a jump before it has loaded: it opens the jump's file at its first page and
/// drops the place inside it, as Readium did on CI's Duo (a jump to 0.993 opened its file's first page,
/// 0.938, while the web view took 27 s to load). Places are within the file; each page spans `span`.
@MainActor
private final class ColdPage {
    let href = "chapter.xhtml"
    let span = 0.05
    let loadsAfterReads: Int?
    var reads = 0
    var start: Double? = nil
    var jumps = 0

    init(loadsAfterReads: Int?) {
        self.loadsAfterReads = loadsAfterReads
    }

    var loaded: Bool { loadsAfterReads.map { reads >= $0 } ?? false }

    /// The start of the page that holds `progression`.
    func pageStart(_ progression: Double) -> Double { (progression / span).rounded(.down) * span }

    func go(_ target: Double) -> Bool {
        jumps += 1
        start = loaded ? pageStart(target) : 0
        return true
    }

    func visible() -> VisibleRange? {
        reads += 1
        return start.map { VisibleRange(href: href, start: $0, end: $0 + span) }
    }

    func place(_ progression: Double) -> ReadingAnchor { ReadingAnchor(href: href, progression: progression, text: nil) }
}

@MainActor
@Suite struct JumpLandingTests {
    @Test func aJumpTakenBeforeThePageLoadedIsSentAgainAndLandsExactly() async {
        let page = ColdPage(loadsAfterReads: 60)
        let landed = await JumpLanding.land(target: page.place(0.62), go: { page.go(0.62) }, visible: { page.visible() }, beat: {})
        #expect(landed)
        #expect(page.start == page.pageStart(0.62))
    }

    @Test func aJumpThatLandsAtOnceIsSentOnce() async {
        let page = ColdPage(loadsAfterReads: 0)
        let landed = await JumpLanding.land(target: page.place(0.62), go: { page.go(0.62) }, visible: { page.visible() }, beat: {})
        #expect(landed)
        #expect(page.jumps == 1)
    }

    @Test func aPageThatNeverLandsEndsWithinItsReads() async {
        let page = ColdPage(loadsAfterReads: nil)
        let landed = await JumpLanding.land(target: page.place(0.62), go: { page.go(0.62) }, visible: { page.visible() }, beat: {})
        #expect(!landed)
        #expect(page.reads <= JumpLanding.reads)
    }

    /// A page still loading past the plain reads is waited for, and lands once its load comes in
    /// (gatefold#170: a slow chapter gave Back up after 150 reads).
    @Test func aSlowLoadIsWaitedForPastThePlainReads() async {
        let page = ColdPage(loadsAfterReads: JumpLanding.reads + 100)
        let landed = await JumpLanding.land(target: page.place(0.62), go: { page.go(0.62) }, visible: { page.visible() },
                                            loading: { !page.loaded }, beat: {})
        #expect(landed)
        #expect(page.start == page.pageStart(0.62))
    }

    /// A load that never ends still ends the landing: the reads it may wait are counted too.
    @Test func aLoadThatNeverEndsEndsWithinItsReads() async {
        let page = ColdPage(loadsAfterReads: nil)
        let landed = await JumpLanding.land(target: page.place(0.62), go: { page.go(0.62) }, visible: { page.visible() },
                                            loading: { true }, beat: {})
        #expect(!landed)
        #expect(page.reads <= JumpLanding.reads + JumpLanding.loadingReads)
    }

    /// A move of his before the first send (Back's trip, while the old page is still being pictured)
    /// means the jump is no longer wanted: it is never sent, so it can't take him off his new page.
    @Test func aLandingNoLongerWantedAtItsStartSendsNothing() async {
        let page = ColdPage(loadsAfterReads: nil)
        let landed = await JumpLanding.land(target: page.place(0.62), go: { page.go(0.62) }, visible: { page.visible() },
                                            stillWanted: { false }, beat: {})
        #expect(!landed)
        #expect(page.jumps == 0, "sent \(page.jumps) jumps nobody wanted")
    }

    /// Run 42418233954: a jump to 0.31 counted the chapter's file start, 0.3003, as landed, within the
    /// old 0.015 of the book. Here the target is just past the file's first page, so the file start is
    /// the page right before it, and it is sent again until its own page is up.
    @Test func aFileStartJustShortOfTheTargetIsSentAgain() async {
        let page = ColdPage(loadsAfterReads: 60)
        let landed = await JumpLanding.land(target: page.place(0.051), go: { page.go(0.051) }, visible: { page.visible() }, beat: {})
        #expect(landed)
        #expect(page.start == page.pageStart(0.051))
        #expect(page.jumps > 1)
    }

    /// A target at exactly the file start page's end is the next page's, not the file start's.
    @Test func aTargetAtAPagesEndIsTheNextPages() async {
        let page = ColdPage(loadsAfterReads: nil)
        let landed = await JumpLanding.land(target: page.place(0.05), go: { page.go(0.05) }, visible: { page.visible() }, beat: {})
        #expect(!landed)
    }

    /// A page that can't say where it is (still loading) is never a landing.
    @Test func aPageWithNoRangeIsNotALanding() async {
        let page = ColdPage(loadsAfterReads: 0)
        let landed = await JumpLanding.land(target: page.place(0.02), go: { page.go(0.02) }, visible: { page.reads += 1; return nil }, beat: {})
        #expect(!landed)
        #expect(page.reads == JumpLanding.reads)
    }

    /// A target on its file's first page is on screen at the file's start: it lands at once, even on a
    /// page that never loads further.
    @Test func aTargetOnTheFilesFirstPageLandsAtOnce() async {
        let page = ColdPage(loadsAfterReads: nil)
        let landed = await JumpLanding.land(target: page.place(0.02), go: { page.go(0.02) }, visible: { page.visible() }, beat: {})
        #expect(landed)
        #expect(page.jumps == 1)
        #expect(page.reads == 1)
    }

    /// The right place in another file (the neighbouring chapter) is not a landing.
    @Test func theSamePlaceInAnotherFileIsNotALanding() async {
        let page = ColdPage(loadsAfterReads: 0)
        let elsewhere = ReadingAnchor(href: "other.xhtml", progression: 0.02, text: nil)
        let landed = await JumpLanding.land(target: elsewhere, go: { page.go(0.02) }, visible: { page.visible() }, beat: {})
        #expect(!landed)
    }

    /// The page shows the target before Readium's report has caught up (gatefold#83): not landed until
    /// the report names the same page, counted in reads.
    @Test func aLandingWaitsForTheReportToNameThePage() async {
        let page = ColdPage(loadsAfterReads: 0)
        var reportReads = 0
        let landed = await JumpLanding.land(target: page.place(0.31), go: { page.go(0.31) }, visible: { page.visible() },
                                            reported: { reportReads += 1; return reportReads < 5 ? page.place(0) : page.place(page.pageStart(0.31)) },
                                            beat: {})
        #expect(landed)
        #expect(reportReads == 5)
    }

    /// A landing no longer wanted (he moved, or the trip was given up) stops at once: no jump is sent
    /// again, so his newer page is never pulled back to it.
    @Test func aLandingNoLongerWantedSendsNoMore() async {
        let page = ColdPage(loadsAfterReads: nil)
        var wanted = true
        let landed = await JumpLanding.land(target: page.place(0.62), go: { page.go(0.62) }, visible: { page.visible() },
                                            stillWanted: { wanted }, beat: { if page.reads >= 3 { wanted = false } })
        #expect(!landed)
        #expect(page.jumps == 1, "sent \(page.jumps) times after it was no longer wanted")
        #expect(page.reads <= 4)
    }

    /// A landing overtaken while its jump was out (a Back freed by its count, then a turn of his) returns
    /// the moment the jump comes back, with no beat first: a beat lets the late jump's own report run while
    /// the caller has not yet settled the trip, and it was kept as a swipe of his (CI run 42614139141,
    /// PlaceInvariantTests, "turn, then a swallowed tap").
    @Test func aLandingOvertakenWhileItsJumpWasOutReturnsWithoutABeat() async {
        let page = ColdPage(loadsAfterReads: 0)
        var wanted = true, beats = 0
        let landed = await JumpLanding.land(target: page.place(0.62), go: { wanted = false; return page.go(0.62) },
                                            visible: { page.visible() }, stillWanted: { wanted }, beat: { beats += 1 })
        #expect(!landed)
        #expect(beats == 0, "beat \(beats) times after the jump came back no longer wanted")
        #expect(page.jumps == 1)
    }

    /// A navigator that reports nothing is not landed.
    @Test func noReportIsNotALanding() async {
        let page = ColdPage(loadsAfterReads: 0)
        let landed = await JumpLanding.land(target: page.place(0.31), go: { page.go(0.31) }, visible: { page.visible() },
                                            reported: { nil }, beat: {})
        #expect(!landed)
    }

    /// A veil's limit is a few seconds on the clock, never the half-minute "panel I can't dismiss" (Ari): 5 s,
    /// from CI's healthy jump veils scaled to a device (see `JumpLanding.veilLimit`).
    @Test func aVeilsLimitIsAFewSeconds() {
        #expect(JumpLanding.veilLimit == .seconds(5))
    }

    /// A veil's limit is on the clock: beats a second long (a device under load stretches a 200 ms beat)
    /// reach it at 5 s, not at 150 beats.
    @Test func aVeilsLimitIsReachedOnTheClockWhenBeatsStretch() {
        let start = ContinuousClock.now
        var beats = 0
        let limit = JumpLanding.VeilLimit(now: { start + .seconds(beats) })
        while !limit.reached(beats: beats) { beats += 1 }
        #expect(beats == 5, "reached after \(beats) beats of a second each")
        #expect(limit.heldSeconds == "5.0")
    }

    /// Beats that take no time (tests' yields) still reach it, at `reads` of them.
    @Test func aVeilsLimitIsReachedAtItsReadsWhenBeatsTakeNoTime() {
        let start = ContinuousClock.now
        let limit = JumpLanding.VeilLimit(now: { start })
        #expect(!limit.reached(beats: JumpLanding.reads - 1))
        #expect(limit.reached(beats: JumpLanding.reads))
    }

    /// 200 ms beats, a device's quickest: the clock comes first, at 25 beats, long before the 150 reads.
    @Test func aVeilsLimitInDeviceBeatsComesOnTheClock() {
        let start = ContinuousClock.now
        var beats = 0
        let limit = JumpLanding.VeilLimit(now: { start + .milliseconds(200 * beats) })
        while !limit.reached(beats: beats) { beats += 1 }
        #expect(beats == 25)
    }

    /// A main thread held for 9 s between two looks lets the veil go 9 s late. The look before the one
    /// that reached the limit says whether the veil let go at its first look past the limit (a test's
    /// witness), however late that look came.
    @Test func aVeilSaysWhereItsLookBeforeTheLimitWas() {
        let start = ContinuousClock.now
        var at: Duration = .zero
        let limit = JumpLanding.VeilLimit(now: { start + at })
        for step in [Duration.milliseconds(200), .seconds(1), .seconds(9)] {
            at += step
            if limit.reached(beats: 1) { break }
        }
        #expect(limit.heldSeconds == "10.2")
        #expect(limit.beforeSeconds == "1.2")
        #expect(limit.letGo == "10.2 after 1.2")
    }

    /// The look before is rounded down, so one just under the limit never reads as the limit.
    @Test func aVeilsLookBeforeTheLimitIsRoundedDown() {
        let start = ContinuousClock.now
        var at: Duration = .zero
        let limit = JumpLanding.VeilLimit(now: { start + at })
        at = .milliseconds(4960)
        #expect(!limit.reached(beats: 1))
        at = .milliseconds(5170)
        #expect(limit.reached(beats: 2))
        #expect(limit.letGo == "5.2 after 4.9")
    }

    /// His tap reaches the limit at once, says so, and a tap from before the veil's watch began doesn't count.
    @Test func aTapOnAVeilReachesItsLimitAtOnce() {
        let start = ContinuousClock.now
        var taps = 1
        let atStart = taps
        var at: Duration = .zero
        let limit = JumpLanding.VeilLimit(now: { start + at }, tapped: { taps > atStart })
        at = .milliseconds(1300)
        #expect(!limit.reached(beats: 1), "a tap from before the watch began let the veil go")
        taps += 1
        #expect(limit.reached(beats: 2))
        #expect(limit.byTap)
        #expect(limit.letGo == "tap after 1.3")
    }

    /// A limit with its reads taken away (a UI test's own limit) is reached on the clock or by a tap only.
    @Test func aVeilWithNoReadsLimitIsReachedOnlyOnTheClock() {
        let start = ContinuousClock.now
        let limit = JumpLanding.VeilLimit(now: { start }, limit: .seconds(600), reads: .max)
        #expect(!limit.reached(beats: JumpLanding.reads * 10))
    }
}

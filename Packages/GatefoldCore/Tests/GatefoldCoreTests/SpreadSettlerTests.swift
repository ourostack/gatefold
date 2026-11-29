import Testing
@testable import GatefoldCore

/// The chapter's columns as the web view lays them out, with the navigator's habits that decide where
/// a reopened spread lands:
/// - it goes to a saved *progression* and snaps down to the spread that contains it, so a progression
///   saved in one layout names another page once a verso or a column break has added a column;
/// - after a rotation it applies its stored location again some time later, wherever the restore has
///   got to by then (`relayoutAt`, in surface calls).
/// Spreads are numbered from 0 and hold columns 2s and 2s+1. A verso adds a column before everything
/// and a column break at the words adds one at them (`pinnable` words sit well down their column).
@MainActor
private final class FakeSpreads: SpreadSurface {
    let naturalColumns: Int
    let wordsColumn: Int
    let pinnable: Bool
    let savedProgression: Double
    let relayoutAt: Int?
    var verso = false
    var pinned = false
    var spread: Int
    var ticks = 0
    var versoToggles = 0

    init(columns: Int, wordsColumn: Int, pinnable: Bool, startSpread: Int, relayoutAt: Int?) {
        naturalColumns = columns
        self.wordsColumn = wordsColumn
        self.pinnable = pinnable
        self.relayoutAt = relayoutAt
        // The place was saved as the words' own spread in this very layout.
        savedProgression = Double(wordsColumn / 2) / Double((columns + 1) / 2)
        spread = startSpread
    }

    var columns: Int { naturalColumns + (verso ? 1 : 0) + (pinned ? 1 : 0) }
    var spreadCount: Int { (columns + 1) / 2 }
    var column: Int { wordsColumn + (verso ? 1 : 0) + (pinned ? 1 : 0) }

    private func clamp() { spread = max(0, min(spreadCount - 1, spread)) }

    private func tick() {
        ticks += 1
        if ticks == relayoutAt { snapToSaved() }
    }

    private func snapToSaved() {
        spread = Int((savedProgression * Double(spreadCount) + 0.0007).rounded(.down))
        clamp()
    }

    func finish() { if let r = relayoutAt, ticks < r { snapToSaved() } }

    /// The navigator, once the spread it was sent to has loaded, puts the page at that progression.
    private(set) var sentProgression: Double?
    func reapplyNavigation() {
        guard let p = sentProgression else { return }
        spread = Int((p * Double(spreadCount) + 0.0007).rounded(.down))
        clamp()
    }

    /// What a reader sees when the restore has ended: the words open the left page.
    var landed: Bool { column % 2 == 0 && spread == column / 2 }

    func wordsSide() async -> WordsSide? {
        tick()
        let c = column
        if c < 2 * spread { return .before }
        if c > 2 * spread + 1 { return .after }
        return c == 2 * spread ? .left : .right
    }

    func pinWords() async -> Bool {
        tick()
        guard pinnable, !pinned else { return false }
        pinned = true
        return true
    }

    func toggleVerso() async {
        tick()
        verso.toggle()
        versoToggles += 1
        clamp()
    }

    func goToSavedPlace() async { tick(); sentProgression = savedProgression; snapToSaved() }

    func goToWords() async { tick(); spread = column / 2; clamp() }

    func stepSpread(forward: Bool) async { tick(); spread += forward ? 1 : -1; clamp() }

    func stillness() async -> String? { tick(); return "\(spread)|\(columns)" }

    func beat() async { tick() }
}

/// The procedure before the converging one: each move judged from the page before it, and the saved
/// progression used to navigate. Kept to show the model reproduces the miss it left.
@MainActor
private func legacyKeepOnLeft(_ s: SpreadSurface) async -> Bool? {
    var now = await s.wordsSide()
    var stepped = false
    if now == .before || now == .after {
        await s.stepSpread(forward: now == .after)
        await s.beat()
        stepped = true
        now = await s.wordsSide()
    }
    var pinned = false
    if now == .left || now == .right, await s.pinWords() {
        pinned = true
        await s.beat()
        await s.goToSavedPlace()
        await s.beat()
        for _ in 0..<2 {
            switch await s.wordsSide() {
            case .after: await s.stepSpread(forward: true)
            case .before: await s.stepSpread(forward: false)
            default: break
            }
            await s.beat()
        }
        now = await s.wordsSide()
    }
    guard now == .right else { return stepped || pinned ? true : nil }
    await s.toggleVerso()
    await s.beat()
    await s.goToSavedPlace()
    await s.beat()
    for _ in 0..<2 {
        switch await s.wordsSide() {
        case .after: await s.stepSpread(forward: true)
        case .before: await s.stepSpread(forward: false)
        default: break
        }
        await s.beat()
    }
    return true
}

private struct Case: CustomStringConvertible {
    var columns: Int, wordsColumn: Int, pinnable: Bool, startSpread: Int, relayoutAt: Int?
    var description: String {
        "columns \(columns) words in column \(wordsColumn) pinnable \(pinnable) opened on spread \(startSpread) relayout at \(relayoutAt.map(String.init) ?? "never")"
    }
}

/// Every layout the reopen can meet: an even or odd column count, the words on either page of their
/// spread, near the top of their column or well down it, the navigator landing up to two spreads off,
/// and its relayout arriving at any point of the restore or not at all.
private let cases: [Case] = {
    var all: [Case] = []
    for columns in [50, 51, 52, 53] {
        for wordsColumn in 40...47 {
            for pinnable in [false, true] {
                for offset in -2...2 {
                    for relayout in [nil] + (1...6).map { Optional($0) } {
                        all.append(Case(columns: columns, wordsColumn: wordsColumn, pinnable: pinnable,
                                        startSpread: wordsColumn / 2 + offset, relayoutAt: relayout))
                    }
                }
            }
        }
    }
    return all
}()

@MainActor
struct SpreadSettlerTests {
    private func fake(_ c: Case) -> FakeSpreads {
        FakeSpreads(columns: c.columns, wordsColumn: c.wordsColumn, pinnable: c.pinnable,
                    startSpread: c.startSpread, relayoutAt: c.relayoutAt)
    }

    /// The navigator opened a spread or two past the words (it took the saved progression in a layout that
    /// was still changing), and the first step back left them one spread short: the reopen landed a
    /// page beside him.
    @Test func wordsTwoSpreadsBackAreWalkedBackToTheLeftPage() async {
        let early = FakeSpreads(columns: 52, wordsColumn: 44, pinnable: false, startSpread: 24, relayoutAt: nil)
        _ = await legacyKeepOnLeft(early)
        #expect(!early.landed, "the earlier procedure stopped one spread past the words")
        #expect(early.spread == 23)

        let page = FakeSpreads(columns: 52, wordsColumn: 44, pinnable: false, startSpread: 24, relayoutAt: nil)
        _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
        #expect(page.landed)
    }

    @Test func aLateRelayoutDoesNotLeaveTheWordsBeside() async {
        let page = FakeSpreads(columns: 52, wordsColumn: 45, pinnable: false, startSpread: 22, relayoutAt: 8)
        _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
        page.finish()
        #expect(page.landed)
    }

    @Test func theConvergingSettlerLandsTheWordsOnTheLeftInEveryLayout() async {
        var missed: [Case] = []
        for c in cases {
            let page = fake(c)
            _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
            page.finish()
            if !page.landed { missed.append(c) }
        }
        print("SETTLER converging: missed \(missed.count) of \(cases.count)")
        #expect(missed.isEmpty, "first miss: \(missed.first.map(String.init(describing:)) ?? "")")
    }

    @Test func theEarlierProcedureLeftTheWordsBesideInSomeLayouts() async {
        var missed = 0
        var missedWithoutRelayout = 0
        for c in cases {
            let page = fake(c)
            _ = await legacyKeepOnLeft(page)
            page.finish()
            if !page.landed {
                missed += 1
                if c.relayoutAt == nil { missedWithoutRelayout += 1 }
            }
        }
        print("SETTLER earlier procedure: missed \(missed) of \(cases.count), \(missedWithoutRelayout) with no relayout")
        #expect(missed > 0)
    }

    @Test func theVersoGoesInOnceForWordsOnTheRightPage() async {
        let page = FakeSpreads(columns: 52, wordsColumn: 45, pinnable: false, startSpread: 22, relayoutAt: nil)
        _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
        #expect(page.landed)
        #expect(page.versoToggles == 1)
    }

    @Test func wordsAlreadyOnTheLeftAreLeftAlone() async {
        let page = FakeSpreads(columns: 52, wordsColumn: 44, pinnable: false, startSpread: 22, relayoutAt: nil)
        let moved = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
        #expect(moved == nil)
        #expect(page.versoToggles == 0 && !page.pinned)
    }

    @Test func aRestoreThatHasBeenReplacedStopsTouchingThePage() async {
        let page = FakeSpreads(columns: 52, wordsColumn: 45, pinnable: false, startSpread: 22, relayoutAt: nil)
        _ = await SpreadSettler.keepOnLeft(page, current: { false }, purpose: .restore)
        #expect(page.versoToggles == 0)
    }
    /// A page that never stands still (a busy device, a layout that keeps shifting): the settler ends
    /// after its read budget, counted in reads, not seconds. CI's cold iPad ran it past the reflow's
    /// 12 s watchdog, which started the restore again, and the settler again, three times an open.
    @Test func aPageThatNeverStandsStillEndsTheSettlerWithinItsReads() async {
        let page = RestlessPage()
        _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
        #expect(page.stillnessReads <= SpreadSettler.readBudget)
    }
}

/// A jump he chose (Contents, a link, Back, the Cloud's offer) lands where the navigator puts the place's
/// progression, and the place written is the words it shows. Every reopen of that place at the same size
/// settles it (`keepOnLeft`, a restore). Build 21 (#46): the jump's spread was left as it landed, so with his
/// words on its right page the reopen came back one side over, on a spread he never saw.
@MainActor
struct LandingSettleTests {
    /// The spread a reopen of `wordsColumn` at this size lands on: a fresh layout, a restore.
    private func reopened(columns: Int, wordsColumn: Int, pinnable: Bool) async -> String {
        let page = FakeSpreads(columns: columns, wordsColumn: wordsColumn, pinnable: pinnable, startSpread: 0, relayoutAt: nil)
        await page.goToSavedPlace()
        _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
        return "\(page.spread)|\(page.columns)"
    }

    @Test func aJumpSettledLikeARestoreIsTheSpreadEveryReopenShows() async {
        var differ: [String] = []
        var rawDiffer = 0
        for wordsColumn in 40...47 {
            for pinnable in [false, true] {
                let landing = FakeSpreads(columns: 52, wordsColumn: wordsColumn, pinnable: pinnable, startSpread: 0, relayoutAt: nil)
                await landing.goToSavedPlace()
                let raw = "\(landing.spread)|\(landing.columns)"
                // Behind the jump's veil, the landing is settled the way a restore is.
                _ = await SpreadSettler.keepOnLeft(landing, current: { true }, purpose: .restore)
                let settled = "\(landing.spread)|\(landing.columns)"
                let back = await reopened(columns: 52, wordsColumn: wordsColumn, pinnable: pinnable)
                if raw != back { rawDiffer += 1 }
                if settled != back { differ.append("words \(wordsColumn) pinnable \(pinnable): saw \(settled), reopened \(back)") }
            }
        }
        #expect(rawDiffer > 0, "an unsettled landing would already match every reopen")
        #expect(differ.isEmpty, "\(differ.count) jumps reopened on another spread; first: \(differ.first ?? "")")
    }

    /// A Contents entry, a link or Back keeps the words that open the left page it landed on (the place
    /// `captureAnchor` takes), not a target's words: settled or not, it reopens on the spread it settled to.
    @Test func aJumpThatKeepsTheLeftPagesFirstWordsReopensOnItsLanding() async {
        var differ: [String] = []
        for landingSpread in 15...25 {
            for pinnable in [false, true] {
                let wordsColumn = 2 * landingSpread
                let landing = FakeSpreads(columns: 52, wordsColumn: wordsColumn, pinnable: pinnable, startSpread: landingSpread, relayoutAt: nil)
                let raw = "\(landing.spread)|\(landing.columns)"
                _ = await SpreadSettler.keepOnLeft(landing, current: { true }, purpose: .restore)
                let settled = "\(landing.spread)|\(landing.columns)"
                let back = await reopened(columns: 52, wordsColumn: wordsColumn, pinnable: pinnable)
                // The fake pins words already at a column's top (the page's `pinToTop` leaves those, within
                // 2.2 lines): only an unpinnable page shows the landing needs no move at all.
                if settled != back || (!pinnable && raw != settled) { differ.append("spread \(landingSpread) pinnable \(pinnable): landed \(raw), settled \(settled), reopened \(back)") }
            }
        }
        #expect(differ.isEmpty, "\(differ.count) left-page landings moved or reopened elsewhere; first: \(differ.first ?? "")")
    }
}

@MainActor
private final class RestlessPage: SpreadSurface {
    var stillnessReads = 0
    var side = WordsSide.right
    func wordsSide() async -> WordsSide? { side }
    func pinWords() async -> Bool { false }
    func toggleVerso() async { side = side == .right ? .left : .right }
    func goToSavedPlace() async {}
    func goToWords() async { side = side == .left ? .right : .left }
    func stepSpread(forward: Bool) async {}
    func stillness() async -> String? { stillnessReads += 1; return "\(stillnessReads)" }
    func beat() async {}
}

/// A spread the reader is looking at: no reflow cover, no reopen picture, no veil. Every move the
/// settler makes while it is not held behind a picture is a frame he sees. `shown` is the sequence
/// of spreads he saw, as (spread, columns), starting with the one he was reading.
@MainActor
private final class VisibleSpreads: SpreadSurface {
    let page: FakeSpreads
    private(set) var shown: [String] = []
    private(set) var held = false
    private(set) var moves = 0
    private(set) var releases: [Bool] = []
    /// Covered until this many moves have been made (a reopen picture or a veil lifting mid-settle).
    var coveredForMoves = 0
    var isCovered: Bool { moves < coveredForMoves }

    init(_ page: FakeSpreads) {
        self.page = page
        shown = [state]
    }

    private var state: String { "\(page.spread)|\(page.columns)" }
    private func drew() { if !held, !isCovered, shown.last != state { shown.append(state) } }

    func hold() async -> Bool { held = true; return true }
    func release(landed: Bool, current: () -> Bool) async { held = false; releases.append(landed); drew() }

    func wordsSide() async -> WordsSide? { await page.wordsSide() }
    func pinWords() async -> Bool { let p = await page.pinWords(); if p { moves += 1 }; drew(); return p }
    func toggleVerso() async { moves += 1; await page.toggleVerso(); drew() }
    func goToSavedPlace() async { moves += 1; await page.goToSavedPlace(); drew() }
    func goToWords() async { moves += 1; await page.goToWords(); drew() }
    func stepSpread(forward: Bool) async { moves += 1; await page.stepSpread(forward: forward); drew() }
    func stillness() async -> String? { await page.stillness() }
    func beat() async { await page.beat() }
}

/// Build 20 "spazzed": after the page had landed, a layout-only report had the reader look for his
/// words on the left page again (`recheckLanding` → `keepWordsOnLeft`), and every move that made was
/// on the spread he was reading.
@MainActor
struct VisibleSettleTests {
    /// His words already sit on the left page of the spread he is reading: nothing moves. A
    /// column break put in at his words, on a page he's reading, pushes the rest of the left page
    /// across and the spread jumps under his eyes.
    @Test func aLandedSpreadIsNeverMovedUnderHisEyes() async {
        for pinnable in [false, true] {
            let fake = FakeSpreads(columns: 52, wordsColumn: 44, pinnable: pinnable, startSpread: 22, relayoutAt: nil)
            let page = VisibleSpreads(fake)
            _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .recheck)
            #expect(page.moves == 0, "pinnable \(pinnable): \(page.moves) moves on a landed spread he is reading")
            #expect(page.shown.count == 1, "pinnable \(pinnable): he saw \(page.shown)")
        }
    }

    /// Words a late layout moved to the right page, or off this spread: the correction is one change
    /// on screen, from the spread he saw to the one with his words on the left. Never the verso's
    /// in-between spread, never a spread in the wrong place on the way there.
    @Test func aCorrectionOnASpreadHeIsReadingIsOneChange() async {
        var spazzes: [String] = []
        for wordsColumn in 40...47 {
            for offset in -1...1 {
                let fake = FakeSpreads(columns: 52, wordsColumn: wordsColumn, pinnable: false,
                                       startSpread: wordsColumn / 2 + offset, relayoutAt: nil)
                let start = fake.spread
                let page = VisibleSpreads(fake)
                _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .recheck)
                let landed = fake.landed
                if !landed || page.shown.count > 2 {
                    spazzes.append("words \(wordsColumn) from spread \(start): saw \(page.shown.joined(separator: " → ")) landed \(landed)")
                }
            }
        }
        #expect(spazzes.isEmpty, "\(spazzes.count) corrections showed in-between spreads; first: \(spazzes.first ?? "")")
    }

    /// A cover that lifts while the settle is still moving (the reopen picture, a jump's veil): the
    /// moves left are held behind a picture taken then, not played on screen one by one.
    @Test func aCoverLiftingMidSettleStillShowsOneChange() async {
        let fake = FakeSpreads(columns: 52, wordsColumn: 45, pinnable: false, startSpread: 21, relayoutAt: nil)
        let page = VisibleSpreads(fake)
        page.coveredForMoves = 1
        _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
        #expect(fake.landed)
        // The spread he had, the one the cover lifted onto, then his words: never the verso's
        // in-between spread as well.
        #expect(page.shown.count <= 3, "he saw \(page.shown)")
        #expect(page.releases == [true])
    }

    /// gatefold#108: a restore (a rotation's reflow, a reopen) paginated two ways at the same place and
    /// size. Its column break at his words went in only while a cover happened to be up, so a slow
    /// rotation (its 12 s watchdog had shown the page) kept the natural columns and a quick reopen put the
    /// break in: the reopened spread started part of a page past the one he left. Covered or not, a
    /// restore lands on one spread, and an uncovered one shows it as one change.
    @Test func aRestorePaginatesTheSameWhetherOrNotACoverIsStillUp() async {
        var differ: [String] = []
        for wordsColumn in 40...47 {
            var landings: [String] = []
            for covered in [true, false] {
                let fake = FakeSpreads(columns: 52, wordsColumn: wordsColumn, pinnable: true,
                                       startSpread: wordsColumn / 2, relayoutAt: nil)
                let page = VisibleSpreads(fake)
                page.coveredForMoves = covered ? 99 : 0
                _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
                #expect(fake.landed, "words \(wordsColumn) covered \(covered): not on the left page")
                if !covered { #expect(page.shown.count <= 2, "words \(wordsColumn): he saw \(page.shown)") }
                landings.append("\(fake.spread)|\(fake.columns)")
            }
            if landings[0] != landings[1] { differ.append("words \(wordsColumn): covered \(landings[0]), uncovered \(landings[1])") }
        }
        #expect(differ.isEmpty, "\(differ.count) places paginated two ways; first: \(differ.first ?? "")")
    }

    /// Overtaken (he turned, the book closed, a reflow began): the picture goes at once, never faded
    /// onto a page he has moved on from.
    @Test func anOvertakenCorrectionDropsItsPictureAtOnce() async {
        let fake = FakeSpreads(columns: 52, wordsColumn: 45, pinnable: false, startSpread: 22, relayoutAt: nil)
        let page = VisibleSpreads(fake)
        _ = await SpreadSettler.keepOnLeft(page, current: { page.moves == 0 }, purpose: .restore)
        #expect(page.releases == [false])
    }
}

/// A landing's spread Readium is still loading (gatefold#29): a script on it never runs (`spreadNotLoaded`), so
/// the geometry read that tells a still page from a moving one has no answer for `loadReads` reads. Moves made
/// meanwhile show at once, but once the spread has loaded Readium puts the page back at the progression the jump
/// sent it to, as `FakeSpreads` does after a rotation.
@MainActor
private final class LoadingSpreads: SpreadSurface {
    let page: FakeSpreads
    let loadReads: Int
    /// The words' side answers while the spread loads. In the app it doesn't: its script, like the geometry's,
    /// never runs on a spread not loaded (`spreadNotLoaded`).
    let sideWhileLoading: Bool
    private var loading: Int
    private(set) var unanswered = 0

    init(_ page: FakeSpreads, loadReads: Int, sideWhileLoading: Bool = true) {
        self.page = page
        self.loadReads = loadReads
        self.sideWhileLoading = sideWhileLoading
        loading = loadReads
    }

    /// The rest of the load, as it goes on after a settle that has stopped reading.
    func finishLoading() { if loading > 0 { loading = 0; page.reapplyNavigation() } }

    func wordsSide() async -> WordsSide? {
        guard sideWhileLoading || loading == 0 else { return nil }
        return await page.wordsSide()
    }
    func pinWords() async -> Bool { await page.pinWords() }
    func toggleVerso() async { await page.toggleVerso() }
    func goToSavedPlace() async { await page.goToSavedPlace() }
    func goToWords() async { await page.goToWords() }
    func stepSpread(forward: Bool) async { await page.stepSpread(forward: forward) }
    func stillness() async -> String? {
        guard loading > 0 else { return await page.stillness() }
        loading -= 1
        unanswered += 1
        if loading == 0 { page.reapplyNavigation() }
        return nil
    }
    func beat() async { await page.beat() }
}

/// gatefold#29: the Cloud's landing in Pride and Prejudice reopened one spread on from the one it showed. Its
/// settle read the page while Readium was still loading the spread ("script: no spread answered" six times):
/// two reads with no answer were taken for a still page, the words were judged on top of the left page, and
/// Readium's load then put the spread back where it had been sent. Main run 46122901989 wrote the same
/// wrong place (@0.16667 for @0.19355) after the same unanswered reads, in a test that doesn't judge it.
@MainActor
struct LoadingSettleTests {
    /// A read with no answer says nothing about whether the page has stopped moving.
    @Test func readsWithNoAnswerAreNeverAStillPage() async {
        let page = LoadingSpreads(FakeSpreads(columns: 52, wordsColumn: 44, pinnable: false, startSpread: 22, relayoutAt: nil),
                                  loadReads: 4)
        let reads = await SpreadSettler.waitStill(page, current: { true })
        #expect(reads >= page.loadReads + 2, "judged still after \(reads) reads, \(page.unanswered) of them unanswered")
    }

    /// Every landing whose spread is still loading ends with his words opening the left page once it has
    /// loaded: the settle judges the page only as it is once loaded.
    @Test func aLandingOnASpreadStillLoadingEndsWithHisWordsOnTheLeft() async {
        var missed: [String] = []
        // 8: the CI miss's six unanswered reads and more; 11 and 23: the first answer is a wait's last read.
        for loadReads in [8, 11, 23] {
            for wordsColumn in 40...47 {
                for pinnable in [false, true] {
                    let fake = FakeSpreads(columns: 52, wordsColumn: wordsColumn, pinnable: pinnable, startSpread: 0, relayoutAt: nil)
                    await fake.goToSavedPlace()
                    let page = LoadingSpreads(fake, loadReads: loadReads)
                    _ = await SpreadSettler.keepOnLeft(page, current: { true }, purpose: .restore)
                    page.finishLoading()
                    if !fake.landed { missed.append("load \(loadReads) words \(wordsColumn) pinnable \(pinnable): spread \(fake.spread) of \(fake.columns) columns") }
                }
            }
        }
        #expect(missed.isEmpty, "\(missed.count) landings left his words off the left page; first: \(missed.first ?? "")")
    }

    /// The landing's verdict (`ReaderHostController.settleLanding`: are his words on top of the left page?) is
    /// the page's own answer. A spread that never loads within the settle's reads gets no "on top", whatever the
    /// words' side read there; one that loads gets it only once its words do open the left page.
    @Test func aLandingSaysItsWordsAreOnTopOnlyFromAPageThatAnswered() async {
        var wrong: [String] = []
        for loadReads in [8, 11, 23, SpreadSettler.readBudget + 1] {
            for wordsColumn in 40...47 {
                for pinnable in [false, true] {
                    let fake = FakeSpreads(columns: 52, wordsColumn: wordsColumn, pinnable: pinnable, startSpread: 0, relayoutAt: nil)
                    await fake.goToSavedPlace()
                    let page = LoadingSpreads(fake, loadReads: loadReads)
                    let settled = await SpreadSettler.settleOnLeft(page, current: { true }, purpose: .restore)
                    page.finishLoading()
                    if settled.wordsOnLeft, !fake.landed || loadReads > SpreadSettler.readBudget {
                        wrong.append("load \(loadReads) words \(wordsColumn) pinnable \(pinnable): on top, spread \(fake.spread) of \(fake.columns) columns")
                    }
                }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) landings said their words were on top of a page that never answered or wasn't; first: \(wrong.first ?? "")")
    }

    /// gatefold#29's other half: the same Cloud place lands on the same spread however long its spread takes to load.
    /// A spread that loads after the settle's own reads have run out (more than 12 unanswered: on CI a Cloud place's
    /// page has taken 4.7 s and 18.8 s to load, #660's run 46131982061) still ends with his words opening the left
    /// page, as one that loads at once does, and the landing says so. Scripts on a spread still loading never run,
    /// the words' side's included.
    @Test func aLandingWaitsForASpreadThatLoadsLateAndEndsWithHisWordsOnTheLeft() async {
        var missed: [String] = []
        for loadReads in [13, SpreadSettler.readBudget + 1, 60, SpreadSettler.landingLoadReads - 1] {
            for wordsColumn in 40...47 {
                for pinnable in [false, true] {
                    let fake = FakeSpreads(columns: 52, wordsColumn: wordsColumn, pinnable: pinnable, startSpread: 0, relayoutAt: nil)
                    await fake.goToSavedPlace()
                    let page = LoadingSpreads(fake, loadReads: loadReads, sideWhileLoading: false)
                    let settled = await SpreadSettler.settleOnLeft(page, current: { true }, purpose: .restore,
                                                                   loadReads: SpreadSettler.landingLoadReads)
                    page.finishLoading()
                    if !fake.landed || !settled.wordsOnLeft {
                        missed.append("load \(loadReads) words \(wordsColumn) pinnable \(pinnable): on top \(settled.wordsOnLeft), spread \(fake.spread) of \(fake.columns) columns")
                    }
                }
            }
        }
        #expect(missed.isEmpty, "\(missed.count) late-loading landings left his words off the left page or said so; first: \(missed.first ?? "")")
    }

    /// The wait for a spread to load has an end: one that never loads costs `landingLoadReads` reads and more of
    /// the settle's own, never more, and says nothing about the words on top.
    @Test func aLandingOnASpreadThatNeverLoadsEndsWithinItsReads() async {
        let fake = FakeSpreads(columns: 52, wordsColumn: 44, pinnable: true, startSpread: 0, relayoutAt: nil)
        await fake.goToSavedPlace()
        let page = LoadingSpreads(fake, loadReads: .max, sideWhileLoading: false)
        let settled = await SpreadSettler.settleOnLeft(page, current: { true }, purpose: .restore,
                                                       loadReads: SpreadSettler.landingLoadReads)
        #expect(!settled.wordsOnLeft)
        #expect(page.unanswered <= SpreadSettler.landingLoadReads + SpreadSettler.readBudget)
    }
}

/// A search's page that slipped after its jump came back is looked at again only once it stands still: the wait
/// ends on two reads that agree, never on reads with no answer, and never past its hard limit.
@MainActor
struct StillPageTests {
    @Test func aPageStandsStillOnlyOnceTwoReadsAgree() async {
        var reads = 0
        // Moves for its first five reads (the chapter finishing its layout, the page slipping on), then holds.
        let still = await SpreadSettler.waitUntilStill(stillness: {
            reads += 1
            return reads <= 5 ? "moving \(reads)" : "still"
        }, beat: {}, current: { true }, reads: 25)
        #expect(still, "a page that stopped moving wasn't seen to")
        #expect(reads == 7, "judged after \(reads) reads, not on the first two that agree")
    }

    @Test func readsWithNoAnswerNeverStandStill() async {
        var reads = 0
        let still = await SpreadSettler.waitUntilStill(stillness: { reads += 1; return nil }, beat: {}, current: { true }, reads: 10)
        #expect(!still, "a page still loading was taken for one standing still")
        #expect(reads == 10, "the wait read \(reads) times, past or short of its limit of 10")
    }

    @Test func aPageThatNeverHoldsEndsAtTheLimit() async {
        var reads = 0
        let still = await SpreadSettler.waitUntilStill(stillness: { reads += 1; return "\(reads)" }, beat: {}, current: { true }, reads: 12)
        #expect(!still)
        #expect(reads == 12, "the wait read \(reads) times, past or short of its limit of 12")
    }

    @Test func aWaitNoLongerWantedEndsAtOnce() async {
        var reads = 0, wanted = true
        let still = await SpreadSettler.waitUntilStill(stillness: { reads += 1; if reads == 3 { wanted = false }; return "\(reads)" },
                                                       beat: {}, current: { wanted }, reads: 25)
        #expect(!still)
        #expect(reads == 3, "the wait read on \(reads - 3) times after it was no longer wanted")
    }
}

/// The settle's picture over a spread he is reading is let go once the page beneath has painted. A move of his while
/// it paints is his own page: the picture of the spread before it never fades in over it.
@MainActor
struct SettlePictureTests {
    @Test func aPagePaintedWithNoMoveOfHisFadesIn() async {
        let how = await SettlePicture.letGo(painted: {}, current: { true }, held: { true })
        #expect(how == .fade)
    }

    @Test func aMoveOfHisWhileThePagePaintsDropsThePictureAtOnce() async {
        var wanted = true
        let how = await SettlePicture.letGo(painted: { wanted = false }, current: { wanted }, held: { true })
        #expect(how == .drop, "the picture of the spread before his move faded in over his page: \(how)")
    }

    @Test func aPictureTakenMeanwhileIsLeftToWhatTookIt() async {
        let how = await SettlePicture.letGo(painted: {}, current: { false }, held: { false })
        #expect(how == .gone)
    }
}

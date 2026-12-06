import Foundation
import Testing
@testable import GatefoldCore

/// Page numbers are the pages he sees, as in Apple Books: every turn moves on, a spread shows two
/// numbers in a row, and the same layout always numbers the same page the same way. Build 16 took
/// them from Readium's positions (about 1,024 characters each), so one number covered three or four
/// turns on the folded Duo and two spreads on the iPad.
struct ScreenPagesTests {
    private let order = ["ch1.xhtml", "ch2.xhtml", "ch3.xhtml"]
    /// Columns each chapter lays out to (a chapter's last column can be short).
    private let columns = ["ch1.xhtml": 5, "ch2.xhtml": 3, "ch3.xhtml": 8]

    private func layout(columns perScreen: Int, width: Double = 466, fontScale: Double = 1.3) -> ScreenPageLayout {
        ScreenPageLayout(width: width, height: 631.67, columnsPerScreen: perScreen, fontScale: fontScale,
                         lineHeight: 1.5, margins: 0.06, font: "original", justify: true)
    }

    private func counted(_ layout: ScreenPageLayout) -> ScreenPageMap {
        var map = ScreenPageMap(book: "alice", layout: layout, readingOrder: order)
        for (href, n) in columns { map.record(href: href, columns: n) }
        return map
    }

    /// Every screen of the book in reading order, as (href, first column shown), the way turns walk it.
    private func screens(_ map: ScreenPageMap) -> [(String, Int)] {
        let step = map.layout.columnsPerScreen
        return order.flatMap { href in stride(from: 0, to: map.pages(of: href)!, by: step).map { (href, $0) } }
    }

    @Test func everyTurnOnASinglePageMovesOnOnePage() throws {
        let map = counted(layout(columns: 1))
        let shown = try screens(map).map { try #require(map.numbers(href: $0.0, column: $0.1)) }
        #expect(shown.first == [1])
        for (a, b) in zip(shown, shown.dropFirst()) { #expect(b[0] == a[0] + 1, "\(a) then \(b)") }
        #expect(shown.last == [16])
        #expect(map.total == 16)
    }

    @Test func everyTurnOnASpreadMovesOnTwoAndItsNumbersAreConsecutive() throws {
        let map = counted(layout(columns: 2, width: 1376))
        let shown = try screens(map).map { try #require(map.numbers(href: $0.0, column: $0.1)) }
        #expect(shown.first == [1, 2])
        for spread in shown { #expect(spread.count == 2 && spread[1] == spread[0] + 1, "\(spread)") }
        for (a, b) in zip(shown, shown.dropFirst()) { #expect(b[0] == a[0] + 2, "\(a) then \(b)") }
        // A chapter of 5 columns ends on a spread whose right page is blank; it still counts, so the
        // next chapter opens on a left page with the next odd number.
        #expect(map.numbers(href: "ch2.xhtml", column: 0) == [7, 8])
        #expect(map.isBlank(href: "ch1.xhtml", column: 5))
        #expect(!map.isBlank(href: "ch1.xhtml", column: 4))
    }

    @Test func nothingIsShownUntilEveryEarlierChapterIsCounted() {
        var map = ScreenPageMap(book: "alice", layout: layout(columns: 1), readingOrder: order)
        map.record(href: "ch3.xhtml", columns: 8)
        #expect(map.numbers(href: "ch3.xhtml", column: 2) == nil, "ch1 and ch2 not counted yet")
        map.record(href: "ch1.xhtml", columns: 5)
        #expect(map.numbers(href: "ch1.xhtml", column: 2) == [3], "the first chapter needs nothing before it")
        #expect(map.numbers(href: "ch3.xhtml", column: 2) == nil)
        #expect(!map.isComplete)
        map.record(href: "ch2.xhtml", columns: 3)
        #expect(map.numbers(href: "ch3.xhtml", column: 2) == [11])
        #expect(map.isComplete)
    }

    @Test func aColumnPastTheChapterOrAnUnknownChapterShowsNothing() {
        let map = counted(layout(columns: 1))
        #expect(map.numbers(href: "ch2.xhtml", column: 3) == nil)
        #expect(map.numbers(href: "appendix.xhtml", column: 0) == nil)
        #expect(map.numbers(href: "ch2.xhtml", column: -1) == nil)
    }

    @Test func aReopenAtTheSameLayoutShowsTheSameNumbers() throws {
        let map = counted(layout(columns: 2, width: 1376))
        let saved = try JSONEncoder().encode(map)
        let reopened = try JSONDecoder().decode(ScreenPageMap.self, from: saved)
        #expect(reopened == map)
        #expect(reopened.numbers(href: "ch3.xhtml", column: 4) == map.numbers(href: "ch3.xhtml", column: 4))
        #expect(reopened.numbers(href: "ch3.xhtml", column: 4) == [15, 16])
        #expect(reopened.fits(layout(columns: 2, width: 1376)))
    }

    @Test func anotherLayoutOrTypeSizeNeedsItsOwnCount() {
        let map = counted(layout(columns: 1))
        #expect(map.fits(layout(columns: 1)))
        #expect(!map.fits(layout(columns: 2, width: 466)), "a spread")
        #expect(!map.fits(layout(columns: 1, width: 500)), "another width")
        #expect(!map.fits(layout(columns: 1, fontScale: 1.4)), "a larger type size")
        // Sub-point noise in a measured frame is the same layout.
        #expect(map.fits(ScreenPageLayout(width: 466.04, height: 631.6666, columnsPerScreen: 1, fontScale: 1.3,
                                          lineHeight: 1.5, margins: 0.06, font: "original", justify: true)))
        #expect(layout(columns: 1).key != layout(columns: 1, fontScale: 1.4).key)
    }

    @Test func aRecountOfAChapterReplacesItsCount() {
        var map = counted(layout(columns: 1))
        map.record(href: "ch1.xhtml", columns: 6)
        #expect(map.numbers(href: "ch2.xhtml", column: 0) == [7])
        // A count of nothing (a web view not laid out yet) is not a count.
        map.record(href: "ch2.xhtml", columns: 0)
        #expect(map.pages(of: "ch2.xhtml") == 3)
    }

    /// The live page's geometry, read from the web view: the chapter's width in columns and the
    /// column at the left edge of the screen.
    @Test func theWebViewsGeometryNamesColumns() {
        // A folded Duo page 466 pt wide, scrolled to its fourth column of seven.
        let single = ScreenPageGeometry(scrollWidth: 3262, scrollLeft: 1398, viewportWidth: 466, columnsPerScreen: 1)
        #expect(single.columns == 7 && single.column == 3)
        // An iPad spread: two columns a screen, the chapter 5 columns wide padded to 6.
        let spread = ScreenPageGeometry(scrollWidth: 4128, scrollLeft: 2752, viewportWidth: 1376, columnsPerScreen: 2)
        #expect(spread.columns == 6 && spread.column == 4)
        // Sub-pixel scroll offsets round to the column.
        let near = ScreenPageGeometry(scrollWidth: 3262, scrollLeft: 1397.6, viewportWidth: 466, columnsPerScreen: 1)
        #expect(near.column == 3)
    }

    /// A place elsewhere in the book (a contents entry, a bookmark, the scrubber) gets the number of
    /// the page it falls on, so every label agrees with the page numbers.
    @Test func aPlaceInAChapterHasThePageItFallsOn() {
        let single = counted(layout(columns: 1))
        #expect(single.number(href: "ch2.xhtml", progression: 0) == 6)
        #expect(single.number(href: "ch2.xhtml", progression: 0.5) == 7)
        #expect(single.number(href: "ch2.xhtml", progression: 1) == 8, "the end is the last page, not past it")
        let spread = counted(layout(columns: 2, width: 1376))
        #expect(spread.number(href: "ch3.xhtml", progression: 0.3) == 13)
        var partial = ScreenPageMap(book: "alice", layout: layout(columns: 1), readingOrder: order)
        partial.record(href: "ch2.xhtml", columns: 3)
        #expect(partial.number(href: "ch2.xhtml", progression: 0.5) == nil)
    }

    @Test func pagesLeftInTheChapterCountScreenPages() {
        let single = counted(layout(columns: 1))
        #expect(single.pagesLeft(href: "ch1.xhtml", column: 2) == 2)
        #expect(single.pagesLeft(href: "ch1.xhtml", column: 4) == 0)
        let spread = counted(layout(columns: 2, width: 1376))
        // Spread at ch3 columns 4-5 of 8: columns 6 and 7 are left.
        #expect(spread.pagesLeft(href: "ch3.xhtml", column: 4) == 2)
        #expect(spread.pagesLeft(href: "ch1.xhtml", column: 4) == 0, "only the blank page is left")
        #expect(counted(layout(columns: 1)).pagesLeft(href: "nowhere.xhtml", column: 0) == nil)
    }

    /// After an unfold Gatefold slips a blank verso before the chapter (or starts a column at his
    /// sentence) so his words open the left page. Those columns aren't the chapter's: the chapter's
    /// count comes only from a clean layout, and the verso page has no number.
    @Test func theUnfoldsBlankVersoHasNoNumberAndTheRestStayConsecutive() throws {
        let map = counted(layout(columns: 2, width: 1376))
        // ch3 (8 columns) with the verso in: 9 columns, the spread at columns 0-1 is verso + page 1.
        let open = ScreenPageGeometry(scrollWidth: 6880, scrollLeft: 0, viewportWidth: 1376, columnsPerScreen: 2, verso: true)
        #expect(!open.isClean)
        #expect(map.screen(href: "ch3.xhtml", geometry: open) == [nil, 11])
        let next = ScreenPageGeometry(scrollWidth: 6880, scrollLeft: 1376, viewportWidth: 1376, columnsPerScreen: 2, verso: true)
        #expect(map.screen(href: "ch3.xhtml", geometry: next) == [12, 13])
        // The live chapter is counted only when it is clean.
        var fresh = ScreenPageMap(book: "alice", layout: layout(columns: 2, width: 1376), readingOrder: order)
        fresh.record(href: "ch1.xhtml", geometry: open)
        #expect(fresh.pages(of: "ch1.xhtml") == nil)
        fresh.record(href: "ch1.xhtml", geometry: ScreenPageGeometry(scrollWidth: 3440, scrollLeft: 0, viewportWidth: 1376, columnsPerScreen: 2))
        #expect(fresh.pages(of: "ch1.xhtml") == 6)
    }

    @Test func aCleanScreenMatchesItsColumnsAndATrailingBlankHasNoNumber() {
        let map = counted(layout(columns: 2, width: 1376))
        let end = ScreenPageGeometry(scrollWidth: 4128, scrollLeft: 2752, viewportWidth: 1376, columnsPerScreen: 2)
        #expect(map.screen(href: "ch1.xhtml", geometry: end) == [5, nil])
        let single = counted(layout(columns: 1))
        let mid = ScreenPageGeometry(scrollWidth: 1398, scrollLeft: 466, viewportWidth: 466, columnsPerScreen: 1)
        #expect(single.screen(href: "ch2.xhtml", geometry: mid) == [7])
        var partial = ScreenPageMap(book: "alice", layout: layout(columns: 1), readingOrder: order)
        partial.record(href: "ch2.xhtml", columns: 3)
        #expect(partial.screen(href: "ch2.xhtml", geometry: mid) == nil)
    }

    /// Counts are kept per book and layout, so a reopen numbers his page at once, the same as before.
    @Test func countsAreKeptPerBookAndLayout() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "screen-pages-\(UUID().uuidString)")
        let store = ScreenPageStore(directory: dir)
        let single = layout(columns: 1)
        store.save(counted(single))
        let reopened = store.load(book: "alice", layout: single, readingOrder: order)
        #expect(reopened == counted(single))
        #expect(reopened.numbers(href: "ch3.xhtml", column: 4) == [13])
        #expect(store.load(book: "alice", layout: layout(columns: 1, fontScale: 1.4), readingOrder: order).columns.isEmpty)
        #expect(store.load(book: "bob", layout: single, readingOrder: order).columns.isEmpty)
        #expect(store.load(book: "alice", layout: single, readingOrder: ["ch1.xhtml"]).columns.isEmpty, "another edition")
    }

    /// A save leaves the caller at once and writes on the store's own queue: a counter finishing a chapter
    /// saves from main, and one write with its fsync held main 1818 ms on CI. A load that
    /// follows still reads it.
    @Test func aSaveWritesOffTheCallersThread() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "screen-pages-\(UUID().uuidString)")
        let store = ScreenPageStore(directory: dir)
        let single = layout(columns: 1)
        store.writes.suspend()
        store.save(counted(single))
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects ?? []
        #expect(files.isEmpty, "the save wrote on the caller's thread")
        // A rotation loads while a write is still queued: it gets the save without waiting for the disk.
        #expect(store.load(book: "alice", layout: single, readingOrder: order) == counted(single))
        store.writes.resume()
        store.writes.sync {}
        #expect(ScreenPageStore(directory: dir).load(book: "alice", layout: single, readingOrder: order) == counted(single), "the save reached the disk")
    }

    /// Counts kept before build 18 could hold a chapter measured in the previous chapter's web view:
    /// they are counted again, not trusted.
    @Test func countsKeptBeforeBuild18AreCountedAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let single = layout(columns: 1)
        let old = dir.appending(path: "alice", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try JSONEncoder().encode(counted(single)).write(to: old.appending(path: "\(single.key).json"))
        #expect(ScreenPageStore(directory: dir).load(book: "alice", layout: single, readingOrder: order).columns.isEmpty)
    }

    /// A look counts only in the chapter it names: the whole path, encoded or not.
    @Test func aLookMatchesOnlyItsOwnChapter() {
        #expect(ScreenPageGeometry.document("/OEBPS/ch1.xhtml", isChapter: "OEBPS/ch1.xhtml"))
        #expect(ScreenPageGeometry.document("/OEBPS/Chapter%201.xhtml", isChapter: "OEBPS/Chapter 1.xhtml"))
        #expect(ScreenPageGeometry.document("/OEBPS/Chapter%201.xhtml", isChapter: "OEBPS/Chapter%201.xhtml"))
        #expect(!ScreenPageGeometry.document("/OEBPS/sub/ch1.xhtml", isChapter: "OEBPS/ch1.xhtml"))
        #expect(!ScreenPageGeometry.document("/OEBPS/ch1.xhtml", isChapter: "OEBPS/sub/ch1.xhtml"))
        #expect(!ScreenPageGeometry.document("/OEBPS/ch2.xhtml", isChapter: "OEBPS/ch1.xhtml"))
    }

    /// A turn forward from the screen showing a chapter's last columns opens the next chapter at its start, a place
    /// no layout moves: it is known before the turn moves, and a turn of the iPad straight after the tap puts it back
    /// even when the page beneath is still loading and no words could be read (build 47's review, 0.47 and 0.73).
    @Test func aTurnFromAChaptersLastScreenOpensTheNextChapter() {
        // Five columns of 466, two a screen: the last screen shows columns 4 and 5 (the right one blank).
        #expect(ScreenPageGeometry.chapterOpened(after: "ch1.xhtml", scrollWidth: 2796, scrollLeft: 1864,
                                                 viewportWidth: 932, readingOrder: order) == "ch2.xhtml")
        // One column a screen, a sub-point short of the end: still the last screen.
        #expect(ScreenPageGeometry.chapterOpened(after: "ch2.xhtml", scrollWidth: 1398, scrollLeft: 931.6,
                                                 viewportWidth: 466, readingOrder: order) == "ch3.xhtml")
    }

    @Test func aTurnWithinTheChapterOrPastTheBooksEndOpensNoChapter() {
        // A screen before the last: the turn stays in the chapter.
        #expect(ScreenPageGeometry.chapterOpened(after: "ch1.xhtml", scrollWidth: 2796, scrollLeft: 932,
                                                 viewportWidth: 932, readingOrder: order) == nil)
        // The book's last chapter: the end leaf, not a chapter.
        #expect(ScreenPageGeometry.chapterOpened(after: "ch3.xhtml", scrollWidth: 932, scrollLeft: 0,
                                                 viewportWidth: 932, readingOrder: order) == nil)
        // A chapter not in the reading order, or a page not laid out yet.
        #expect(ScreenPageGeometry.chapterOpened(after: "notes.xhtml", scrollWidth: 932, scrollLeft: 0,
                                                 viewportWidth: 932, readingOrder: order) == nil)
        #expect(ScreenPageGeometry.chapterOpened(after: "ch1.xhtml", scrollWidth: 0, scrollLeft: 0,
                                                 viewportWidth: 0, readingOrder: order) == nil)
    }

    /// A brush lifts the leaf, the page beneath moves on under it, and the leaf lays back: the page shown is the one
    /// from before, whatever Readium last said. Its report of the page put back can be lost on a starved main thread,
    /// leaving the place a page ahead of the words (run 46302878010: shown 0.111 of the chapter, place 0.222). A
    /// place is on the screen when its progression starts within half a screen of the screen's left edge.
    @Test func aPlaceIsOnTheScreenOnlyWhenItStartsThere() {
        // Nine columns of 900, one a screen; the screen shows the second (0.111 of the chapter).
        #expect(ScreenPageGeometry.shows(progression: 1.0 / 9, scrollWidth: 8100, scrollLeft: 900, viewportWidth: 900))
        // The page beneath, a column on: not this screen.
        #expect(!ScreenPageGeometry.shows(progression: 2.0 / 9, scrollWidth: 8100, scrollLeft: 900, viewportWidth: 900))
        #expect(!ScreenPageGeometry.shows(progression: 0, scrollWidth: 8100, scrollLeft: 900, viewportWidth: 900))
        // A spread scrolls two columns a screen: its right column's start is still this screen.
        #expect(ScreenPageGeometry.shows(progression: 0.125, scrollWidth: 6400, scrollLeft: 800, viewportWidth: 1600))
        #expect(!ScreenPageGeometry.shows(progression: 0.375, scrollWidth: 6400, scrollLeft: 800, viewportWidth: 1600))
        // Not laid out: no screen to be on.
        #expect(!ScreenPageGeometry.shows(progression: 0, scrollWidth: 0, scrollLeft: 0, viewportWidth: 0))
        // Right to left, Readium counts from the right: WebKit's scrollLeft is negative there.
        #expect(ScreenPageGeometry.shows(progression: 1.0 / 9, scrollWidth: 8100, scrollLeft: -900, viewportWidth: 900))
    }

    /// Where his words start is a point in the chapter, not a screen's left edge: they are on the screen that holds that
    /// point, on its left page or its right. Real unfold at 0.83 (main run 47661572439): his words at 0.329428 of 33285 pt
    /// (10965 pt) were on the right page of the spread at 10461, 951 wide. Judged as a left edge, that spread was "off his
    /// words", and the spread after it (11412), where they are not, was "on" them.
    @Test func wordsAreOnTheScreenThatHoldsThem() {
        #expect(ScreenPageGeometry.holds(progression: 0.329428, scrollWidth: 33285, scrollLeft: 10461, viewportWidth: 951))
        #expect(!ScreenPageGeometry.holds(progression: 0.329428, scrollWidth: 33285, scrollLeft: 11412, viewportWidth: 951))
        #expect(ScreenPageGeometry.screenHolding(progression: 0.329428, scrollWidth: 33285, viewportWidth: 951) == 10461)
        // On the left page, a margin in: that spread.
        #expect(ScreenPageGeometry.holds(progression: 5788.0 / 39942, scrollWidth: 39942, scrollLeft: 5706, viewportWidth: 951))
        #expect(!ScreenPageGeometry.holds(progression: 5788.0 / 39942, scrollWidth: 39942, scrollLeft: 4755, viewportWidth: 951))
        #expect(ScreenPageGeometry.screenHolding(progression: 5788.0 / 39942, scrollWidth: 39942, viewportWidth: 951) == 5706)
        // Words a hair short of a screen's edge by rounding are on the screen that starts there.
        #expect(ScreenPageGeometry.screenHolding(progression: 5705.6 / 39942, scrollWidth: 39942, viewportWidth: 951) == 5706)
        #expect(ScreenPageGeometry.holds(progression: 5705.6 / 39942, scrollWidth: 39942, scrollLeft: 5706, viewportWidth: 951))
        // The chapter's last screen holds its last words, never a screen past its end.
        #expect(ScreenPageGeometry.screenHolding(progression: 1, scrollWidth: 3804, viewportWidth: 951) == 2853)
        // Not laid out: no screen holds anything.
        #expect(!ScreenPageGeometry.holds(progression: 0, scrollWidth: 0, scrollLeft: 0, viewportWidth: 0))
    }
}

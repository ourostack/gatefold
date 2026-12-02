import Foundation
import Testing
@testable import Gatefold

/// A page is laid out in the reader's columns when its paragraphs sit in those columns, not when its style names the
/// count. ReopenAfterControls round 5 (main 25d95938, job 142352910909): the style already read 2 columns on the
/// iPad's 1376 pt spread, but a paragraph of the page ran 1100 pt wide, one column across both pages (the rounds before
/// it measured 555). The restore found his words at the top of that page and lifted its cover; laid out again in its
/// two columns, the page showed other words.
///
/// An answer is `ReaderJS.columnsLaidOut`'s: [the style's count, the widest paragraph piece, whether a piece starts in a
/// page's right half, the page's width].
@Suite struct ColumnsLandedTests {
    private let spread = 1376.0, upright = 1032.0

    @Test func aSpreadWhoseParagraphsStillCrossBothPagesHasNotLanded() {
        #expect(ColumnsLanded.landed([2, 1100.0, 0, spread], wanted: 2, width: spread) == false,
                "a paragraph 1100 pt wide on a 1376 pt spread is in one column, whatever the style says")
    }

    @Test func aSpreadInItsTwoColumnsHasLanded() {
        #expect(ColumnsLanded.landed([2, 555.0, 1, spread], wanted: 2, width: spread) == true)
    }

    @Test func anUprightPageInOneColumnHasLanded() {
        #expect(ColumnsLanded.landed([1, 832.0, 0, upright], wanted: 1, width: upright) == true)
    }

    @Test func anUprightPageStillInTwoColumnsHasNotLanded() {
        #expect(ColumnsLanded.landed([1, 420.0, 1, upright], wanted: 1, width: upright) == false,
                "a paragraph starting in the page's right half is in the second of two columns, whatever the style says")
    }

    /// Readium caps a line's length; in one column on a 1032 pt page with wide margins, a capped line can be 441 pt,
    /// under half the page, and still in one column.
    @Test func oneColumnOfCappedLinesHasLanded() {
        #expect(ColumnsLanded.landed([1, 441.0, 0, upright], wanted: 1, width: upright) == true)
    }

    @Test func aPageMeasuredAtAnotherWidthHasNotLanded() {
        #expect(ColumnsLanded.landed([2, 500.0, 1, upright], wanted: 2, width: spread) == false,
                "a page whose script still sees the old width is laid out at that width")
    }

    @Test func aStyleStillNamingTheOldCountHasNotLanded() {
        #expect(ColumnsLanded.landed([1, 555.0, 1, spread], wanted: 2, width: spread) == false)
    }

    @Test func aPageWithNoLongParagraphIsJudgedByItsStyle() {
        #expect(ColumnsLanded.landed([2, 0.0, 0, spread], wanted: 2, width: spread) == true)
        #expect(ColumnsLanded.landed([1, 0.0, 0, spread], wanted: 2, width: spread) == false)
    }

    /// WebKit answers with an array of numbers.
    @Test func aWebKitAnswerIsRead() {
        let answer: NSArray = [NSNumber(value: 2), NSNumber(value: 1100.5), NSNumber(value: 0), NSNumber(value: spread)]
        #expect(ColumnsLanded.landed(answer, wanted: 2, width: spread) == false)
        #expect(ColumnsLanded.describe(answer) == "style 2 columns, paragraphs up to 1101 pt wide, on a page 1376 pt wide")
    }

    @Test func noAnswerIsNoJudgement() {
        #expect(ColumnsLanded.landed(nil, wanted: 2, width: spread) == nil)
        #expect(ColumnsLanded.landed([2, 555.0], wanted: 2, width: spread) == nil)
    }
}

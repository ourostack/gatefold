import Testing
@testable import GatefoldCore

/// What is on his page, for the bookmark ribbon (gatefold#1177), runs from the start of the page shown. Readium can
/// keep naming the chapter's start while the page shows his place, until his next move, and a range from Readium's
/// start took in every bookmark earlier in the chapter: the ribbon showed his page marked, and a tap removed them.
struct RangeShownTests {
    /// Chapter XL's file on main's iPad (App run 46643836298, the stale-report UI tests): 37152 pt wide, 1376 pt a
    /// screen, his page at 28896 pt (0.77778).
    private let width = 37152.0, screen = 1376.0, his = 28896.0

    @Test func readiumOnTheScreenStands() {
        let start = his / width
        #expect(ScreenPageGeometry.rangeShown(named: start, end: 0.81481, inShownFile: true, scrollWidth: width,
                                              scrollLeft: his, viewportWidth: screen) == start ... 0.81481)
    }

    @Test func readiumOnTheFileStartUnderHisPageGivesHisPage() {
        let range = ScreenPageGeometry.rangeShown(named: 0, end: 0.81481, inShownFile: true, scrollWidth: width,
                                                  scrollLeft: his, viewportWidth: screen)
        #expect(range == his / width ... 0.81481)
        #expect(range?.contains(0.3) == false, "a bookmark earlier in the chapter is not on his page")
    }

    /// The page's end, from its script, can lag the screen: the range is never upside down.
    @Test func anEndBehindTheScreenEndsWhereItStarts() {
        #expect(ScreenPageGeometry.rangeShown(named: 0, end: 0.5, inShownFile: true, scrollWidth: width, scrollLeft: his,
                                              viewportWidth: screen) == his / width ... his / width)
    }

    /// The screen in another file than Readium names: no range rather than one from a page he isn't on.
    @Test func anotherFileGivesNoRange() {
        #expect(ScreenPageGeometry.rangeShown(named: 0, end: 0.81481, inShownFile: false, scrollWidth: width,
                                              scrollLeft: his, viewportWidth: screen) == nil)
    }

    /// A screen not laid out can't be read: Readium's range stands, as before.
    @Test func aScreenNotLaidOutLeavesReadiumsRange() {
        #expect(ScreenPageGeometry.rangeShown(named: 0.3, end: 0.33, inShownFile: true, scrollWidth: 0, scrollLeft: 0,
                                              viewportWidth: screen) == 0.3 ... 0.33)
    }
}

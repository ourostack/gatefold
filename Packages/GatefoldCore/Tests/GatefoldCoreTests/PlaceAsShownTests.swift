import Testing
@testable import GatefoldCore

/// What is saved or remembered for the page on screen is that page (gatefold#866, #867): Readium's named place when it
/// is the screen's, else the screen's own place. Numbers from the CI logs that found each case.
struct PlaceAsShownTests {
    /// Single posture, h-5: 35100 pt wide, 900 pt a page.
    private let width = 35100.0, page = 900.0

    @Test func readiumOnTheScreenStands() {
        #expect(ScreenPageGeometry.placeAsShown(named: 7200 / width, inShownFile: true, scrollWidth: width, scrollLeft: 7200,
                                                viewportWidth: page) == nil)
        // A hair off the screen's edge is still that screen.
        #expect(ScreenPageGeometry.placeAsShown(named: 7200 / width + 0.0001, inShownFile: true, scrollWidth: width,
                                                scrollLeft: 7200, viewportWidth: page) == nil)
    }

    /// #866 (App run 46635087840): the leave saved Readium's 0.17949, the page before the 7200 pt one shown.
    @Test func aPageBehindTheScreenGivesTheScreen() {
        let at = ScreenPageGeometry.placeAsShown(named: 0.17949, inShownFile: true, scrollWidth: width, scrollLeft: 7200,
                                                 viewportWidth: page)
        #expect(at == 7200 / width)
    }

    /// #867 (App run 46612571034): Readium still named the file's start with the page at 4500 pt.
    @Test func theFileStartUnderAMovedPageGivesTheScreen() {
        let at = ScreenPageGeometry.placeAsShown(named: 0, inShownFile: true, scrollWidth: width, scrollLeft: 4500,
                                                 viewportWidth: page)
        #expect(at == 4500 / width)
    }

    @Test func anotherFileOrNoNameGivesTheScreen() {
        #expect(ScreenPageGeometry.placeAsShown(named: 7200 / width, inShownFile: false, scrollWidth: width, scrollLeft: 7200,
                                                viewportWidth: page) == 7200 / width)
        #expect(ScreenPageGeometry.placeAsShown(named: nil, inShownFile: true, scrollWidth: width, scrollLeft: 0,
                                                viewportWidth: page) == 0)
    }

    @Test func aScreenNotLaidOutLeavesReadiumsPlace() {
        #expect(ScreenPageGeometry.placeAsShown(named: 0.3, inShownFile: true, scrollWidth: 0, scrollLeft: 0, viewportWidth: page) == nil)
        #expect(ScreenPageGeometry.placeAsShown(named: 0.3, inShownFile: true, scrollWidth: width, scrollLeft: 0, viewportWidth: 0) == nil)
    }

    /// A spread: two columns in one 1800 pt screen.
    @Test func aSpreadsSecondColumnIsTheSameScreen() {
        #expect(ScreenPageGeometry.placeAsShown(named: 9000 / 36000, inShownFile: true, scrollWidth: 36000, scrollLeft: 9000,
                                                viewportWidth: 1800) == nil)
        #expect(ScreenPageGeometry.placeAsShown(named: 7200 / 36000, inShownFile: true, scrollWidth: 36000, scrollLeft: 9000,
                                                viewportWidth: 1800) == 9000.0 / 36000)
    }
}

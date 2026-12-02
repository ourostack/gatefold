import Testing
@testable import Gatefold

/// `-GatefoldLoseMoveReport 0.5` gives the stale-place reopen test its premise: Readium names 0.5 as the restore's
/// cover lifts. On main's starved iPad the swapped report reached Readium 236 ms after the lift (App run 46868503190,
/// ipad-place-rest, NavigationPlaceUITests.swift:535), so the restore's first lift waits for it, in UI tests only.
struct StaleReportHookTests {
    @Test func theFirstLiftWaitsWhileReadiumStillNamesTheFilesStart() {
        #expect(ReaderJS.staleReportStillOnItsWay(stale: 0.5, named: 0, firstLift: true))
    }

    @Test func theFirstLiftWaitsWhileReadiumNamesNothing() {
        #expect(ReaderJS.staleReportStillOnItsWay(stale: 0.5, named: nil, firstLift: true))
    }

    @Test func theLiftGoesOnceReadiumNamesTheStalePlace() {
        #expect(!ReaderJS.staleReportStillOnItsWay(stale: 0.5, named: 0.500000, firstLift: true))
    }

    @Test func aLostReportNeverHoldsTheLift() {
        #expect(!ReaderJS.staleReportStillOnItsWay(stale: nil, named: 0, firstLift: true))
    }

    @Test func onlyTheFirstLiftWaits() {
        #expect(!ReaderJS.staleReportStillOnItsWay(stale: 0.5, named: 0, firstLift: false))
    }
}

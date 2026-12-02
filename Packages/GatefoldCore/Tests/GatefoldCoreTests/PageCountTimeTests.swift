import Testing
@testable import GatefoldCore

/// Counts-only telemetry for the page count behind an open book (gatefold#832): how long it took, per chapter and in
/// all, in wide steps, so a device's cores show against the bench's. On a quiet simulator 3 counters counted 16
/// chapters in 6.7 to 7.3 s (8 runs): about 430 ms a chapter.
struct PageCountTimeTests {
    @Test func theWholeCountsTimeIsInWideSteps() {
        #expect(PageCountTime.bucket(ms: 4_999) == .lt5)
        #expect(PageCountTime.bucket(ms: 5_000) == .to10)
        #expect(PageCountTime.bucket(ms: 7_000) == .to10)
        #expect(PageCountTime.bucket(ms: 10_000) == .to20)
        #expect(PageCountTime.bucket(ms: 20_000) == .to40)
        #expect(PageCountTime.bucket(ms: 40_000) == .to80)
        #expect(PageCountTime.bucket(ms: 80_000) == .over80)
    }

    /// The time a chapter took, the count's time over its chapters: what the device's cores decide, whatever the book.
    @Test func eachChaptersTimeIsTheCountsOverItsChapters() {
        #expect(PageCountTime.perChapter(ms: 6_800, chapters: 16) == .to500)
        #expect(PageCountTime.perChapter(ms: 3_200, chapters: 16) == .lt250)
        #expect(PageCountTime.perChapter(ms: 16_000, chapters: 16) == .to2000)
        #expect(PageCountTime.perChapter(ms: 64_000, chapters: 16) == .over2000)
        #expect(PageCountTime.perChapter(ms: 6_800, chapters: 0) == nil)
    }

    /// A book's chapters, in wide steps: enough to read a count's time against, nothing that names the book.
    @Test func theChaptersAreInWideSteps() {
        #expect(PageCountTime.chapters(9) == .lt10)
        #expect(PageCountTime.chapters(10) == .to20)
        #expect(PageCountTime.chapters(16) == .to20)
        #expect(PageCountTime.chapters(20) == .to40)
        #expect(PageCountTime.chapters(40) == .to80)
        #expect(PageCountTime.chapters(80) == .over80)
    }
}

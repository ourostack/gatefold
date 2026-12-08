import XCTest

/// Nothing keeps animating where nobody sees it: under the reader, in the pages counted or warmed out of sight, or on
/// the shelf at rest. An animation nobody sees still draws and spends the battery. Suspected, not shown, in shards
/// whose taps each waited 60 s for the app's animations to end (#667's run 46221294840; #682's runs 46207990515 and
/// 46214445306); probe run 46233327396 timed a 2.7 s tap with the sync line's arrows still turning under the reader.
///
/// The app lists every animation in its windows and its own repeating SwiftUI ones (`app.animations`,
/// `-GatefoldAnimationCensus`), each with whose page it is in and whether it moves. One still moving on every one of a
/// dozen reads, 3 s apart in all, is one that doesn't end. Paused ones (a layer at speed 0) and ended ones kept on
/// their layer draw nothing and are listed for the log only. Judged in reads, never seconds, except the tap's wait,
/// which is XCTest's own: it gives up at 60 s, so a tap under 45 s did not wait on an animation that never ends.
@MainActor
final class NothingAnimatesUnseenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
        "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldNoLatency", "YES", "-GatefoldAnimationCensus", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private var census: String { (el("app.animations").value as? String) ?? "" }

    /// The animations on every one of `reads` reads of the census.
    private func lasting(reads: Int = 12, _ what: String) -> [String] {
        var common: [String]?
        for read in 1...reads {
            let now = census
            let running = now.components(separatedBy: " running: ").dropFirst().first?.components(separatedBy: "; ") ?? []
            print("ANIMATIONS \(what) read \(read): \(now)")
            common = common.map { $0.filter(running.contains) } ?? running
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return common ?? []
    }

    /// Those of `entries` that move: the shelf's own repeating ones, and any layer's not paused or ended.
    private func moving(_ entries: [String]) -> [String] {
        entries.filter { $0.hasPrefix("SwiftUI ") || $0.hasSuffix(" moving") }
    }

    /// Waits up to `reads` reads, 0.25 s apart, for the census to say the open book's pages are counted.
    private func awaitCount(reads limit: Int = 1200) {
        var reads = 0
        while reads < limit, !census.hasPrefix("counted 1") {
            if AppGone.ended(app, "the animation census", read: reads) { break }
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertTrue(census.hasPrefix("counted 1"), "the book's pages were counted within \(reads) reads (\(census))")
    }

    /// Once a book's pages are counted, nothing keeps moving: not the spinner of a page loading out of sight (the
    /// next page waiting under this one, a counter off to the side), and a tap waits on no animation.
    func testNothingAnimatesOnceABooksPagesAreCounted() {
        app.launchArguments = common + ["-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 60), "the book opened")
        awaitCount()
        let left = lasting("after the count")
        print("ANIMATIONS after the count, on every read: \(left)")
        XCTAssertEqual(moving(left), [], "nothing keeps moving once the pages are counted")
        XCTAssertLessThan(tapWait(at: CGVector(dx: 0.5, dy: 0.5), "after the count"), 45,
                          "a tap after the count waited on no animation (\(census))")
    }

    /// The chapter kept loaded beside the page (`prepareNextChapter`) turns no spinner out of sight while it loads, nor
    /// after. Its Readium spinner turned unseen for the whole of its load, 7.5 s in main run 47898273044
    /// (ipad-place-shelf), where the chapter's document request took 6.7 s to reach the server: a spinner nobody sees
    /// still draws and spends the battery for as long as the load takes. It is asked for as the cover lifts, or as the
    /// count ends when a count began first (dispatch 47945029770 asked it as the cover lifted and it loaded during the
    /// count), so the census is read from the open. Chapters are served 5 s late once the page shows
    /// (`-GatefoldSlowChapterSeconds`), so the kept chapter's load lasts long enough to read however fast the runner.
    /// Read on every census from the ask until the kept chapter is shown (`reader.keptChapter`), then a dozen more once
    /// the pages are counted. While it loads only what moves unseen counts: a counter's web view fades in once, in
    /// sight, as a count begins (dispatch 47954095292).
    func testTheChapterKeptBesideThePageTurnsNoSpinnerWhileItLoads() {
        app.launchArguments = common + ["-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
                                        "-GatefoldSlowChapterSeconds", "5"]
        app.launch()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 60), "the book opened")
        let kept = el("reader.keptChapter")
        XCTAssertTrue(kept.waitForExistence(timeout: 180), "a chapter was asked for beside the page")
        var reads = 0, whileLoading = 0, spinning: [String] = []
        var state = (kept.value as? String) ?? ""
        while reads < 480, state == "loading" {
            if AppGone.ended(app, "the kept chapter's load", read: reads) { break }
            let now = census
            let running = now.components(separatedBy: " running: ").dropFirst().first?.components(separatedBy: "; ") ?? []
            let readiums = running.filter { $0.contains("(Readium's)") && $0.hasSuffix(" unseen moving") }
            print("ANIMATIONS while the kept chapter loads, read \(reads + 1): \(now)")
            spinning += readiums.filter { !spinning.contains($0) }
            whileLoading += 1
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            state = (kept.value as? String) ?? ""
        }
        print("ANIMATIONS the kept chapter \(state) after \(whileLoading) reads while it loaded")
        XCTAssertEqual(state, "shown", "the kept chapter was shown within \(reads) reads")
        XCTAssertGreaterThan(whileLoading, 0, "the census was read at least once while the kept chapter loaded")
        XCTAssertEqual(spinning, [], "nothing of Readium's moved out of sight while the kept chapter loaded")
        awaitCount()
        let left = lasting("after the kept chapter loaded")
        XCTAssertEqual(moving(left), [], "nothing keeps moving once the kept chapter is shown")
    }

    /// On the shelf with nothing loading, nothing keeps moving: not the spinners of the books opened ahead of a tap,
    /// waiting behind the shelf, and a tap waits on no animation.
    func testNothingAnimatesOnTheShelfAtRest() {
        app.launchArguments = common
        app.launch()
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 60), "the shelf")
        // Every book behind the shelf warm, and no more coming, on 40 reads in a row (10 s): nothing left to load.
        // The books join one by one, so "1 of 1" comes and goes before "3 of 3" (probe run 46239271021).
        var reads = 0, still = 0, last = ""
        func ready(_ warm: String) -> Bool {
            let parts = warm.components(separatedBy: " of ")
            return parts.count == 2 && parts[0] == parts[1]
        }
        while reads < 1200, still < 40 {
            if AppGone.ended(app, "the shelf warm-up", read: reads) { break }
            let warm = (el("library.warmReady").value as? String) ?? ""
            still = ready(warm) && warm == last ? still + 1 : 0
            last = warm
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        print("ANIMATIONS shelf at rest after \(reads) reads: \(last)")
        XCTAssertGreaterThanOrEqual(still, 40, "the shelf came to rest within \(reads) reads (\(last))")
        let left = lasting("on the shelf")
        print("ANIMATIONS on the shelf, on every read: \(left)")
        XCTAssertEqual(moving(left), [], "nothing keeps moving on the shelf at rest")
        // The shelf's title bar, clear of its buttons.
        XCTAssertLessThan(tapWait(at: CGVector(dx: 0.5, dy: 0.015), "on the shelf at rest"), 45,
                          "a tap on the shelf at rest waited on no animation (\(census))")
    }

    /// XCTest's own wait for the app to settle, before a tap at `point` of the screen: seconds.
    private func tapWait(at point: CGVector, _ what: String) -> TimeInterval {
        let began = Date()
        app.coordinate(withNormalizedOffset: point).tap()
        let waited = Date().timeIntervalSince(began)
        print("ANIMATIONS a tap \(what) took \(String(format: "%.1f", waited)) s")
        return waited
    }

    /// Under the reader, the shelf's repeating animations stop: a cover still on its way (its light moving across
    /// the cloth) and the sync line checking the Cloud (its arrows turning), both held up for good here. Before, they
    /// went on under the reader's full-screen cover, where nothing draws them and nothing ends them.
    func testNothingAnimatesUnderTheReader() {
        app.launchArguments = common + ["-GatefoldHoldCovers", "YES", "-GatefoldHoldSyncCheck", "YES"]
        app.launch()
        XCTAssertTrue(el("library.grid").waitForExistence(timeout: 60), "the shelf")
        var reads = 0
        while reads < 240, !(census.contains("pending cover's light") && census.contains("sync line's turning arrows")) {
            if AppGone.ended(app, "the animation census", read: reads) { break }
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        print("ANIMATIONS on the shelf, held: \(census)")
        XCTAssertTrue(census.contains("pending cover's light") && census.contains("sync line's turning arrows"),
                      "the shelf shows a pending cover and the sync check, so this test sets up the case (\(census))")
        let cover = el("book.gutenberg-pride-and-prejudice")
        XCTAssertTrue(cover.waitForExistence(timeout: 30), "the book on the shelf")
        cover.tap()
        XCTAssertTrue(el("reader.page").waitForExistence(timeout: 60), "the book opened")
        awaitCount()
        let left = lasting("under the reader")
        print("ANIMATIONS under the reader, on every read: \(left)")
        XCTAssertEqual(left.filter { $0.hasPrefix("SwiftUI ") }, [], "the shelf's animations stopped under the reader")
        XCTAssertEqual(moving(left), [], "nothing keeps moving under the reader")
        XCTAssertLessThan(tapWait(at: CGVector(dx: 0.5, dy: 0.5), "under the reader"), 45,
                          "a tap in the reader waited on no animation (\(census))")
    }
}

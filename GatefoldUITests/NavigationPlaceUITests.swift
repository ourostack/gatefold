import XCTest
import UIKit

/// Every way of moving that isn't a page turn keeps the place: he jumps, leaves without turning, and
/// the book reopens where he jumped to. Build 17 lost a move reported while the iPad's first layout
/// was still settling (it reopened at the start, then landed on the Cloud's older place).
@MainActor
final class NavigationPlaceUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        // The iPad on its side lays out a spread after a portrait first layout: the reflow that held the move.
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    /// Empty until the reader is up: `value` on an element not there yet fails the test on the spot, a few retries in
    /// (run 43738034691, gatefold#407), so it is read only once it exists.
    private var visibleText: String {
        let e = app.descendants(matching: .any)["reader.visibleText"]
        return e.exists ? (e.value as? String) ?? "" : ""
    }

    /// A first look (no `old`) waits for the page to show, in reads (`pageReady`), before its words: on a starved
    /// iPad the book's first page took 55 s past the launch, so a 60 s clock ran out on the shelf (gatefold#407,
    /// run 43669382142). The clock then only judges the words on a page already shown.
    private func waitForWords(changingFrom old: String? = nil, timeout: TimeInterval = 60,
                              file: StaticString = #filePath, line: UInt = #line) -> String {
        if old == nil { XCTAssertTrue(pageReady(file: file, line: line), "the page showed", file: file, line: line) }
        let up = Date().addingTimeInterval(timeout)
        while Date() < up {
            let now = visibleText
            if !now.isEmpty, now != old { return now }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return visibleText
    }

    /// The words that open the page: a spread's right page can still be drawing when it is read.
    private func opening(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ")
    }

    private func openFresh(_ extra: [String] = []) -> String {
        app.launchArguments = common + extra + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice"]
        app.launch()
        return waitForWords()
    }

    private func showChrome() {
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["reader.contents"].waitForExistence(timeout: 5))
    }

    /// Leaves without a turn and comes back: the reopen shows the page he left, and that page is not `words`.
    /// The page left and the reopen are each read once their words hold still (`ReaderReads.settle`), in reads,
    /// never a sleep (gatefold#309).
    private func leaveAndReturn(expecting words: String, _ how: String) {
        let settled = ReaderReads.settle(app, "the \(how)'s page") { print("REPRO jump \($0)") }.words
        // The place is saved a moment after the page settles; leave once the saved words are on the page, as a slow
        // runner would otherwise reopen on the old page (main, 2026-11-20).
        let savedProbe = app.descendants(matching: .any)["reader.savedWords"]
        let flat = { (t: String) in t.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
        for _ in 1...150 {
            if AppGone.ended(app, "the saved words") { return }
            let saved = flat(String(((savedProbe.value as? String) ?? "").prefix(24)))
            if !saved.isEmpty, flat(settled).contains(saved) { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        sleep(3)
        app.quit()
        app.launchArguments = common
        app.relaunch()
        let back = ReaderReads.settle(app, "the reopen after a \(how)") { print("REPRO jump \($0)") }.words
        XCTAssertEqual(opening(back), opening(settled), "after a \(how) and no turn, the reopen is on the page he jumped to")
        XCTAssertNotEqual(opening(settled), opening(words), "the \(how) moved the page")
    }

    func testAContentsJumpKeepsThePlace() {
        let first = openFresh()
        showChrome()
        app.buttons["reader.contents"].tap()
        // The list is lazy: chapter XXX is only built once it scrolls into view.
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter XXX")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter I")).firstMatch.waitForExistence(timeout: 10),
                      "the contents opened")
        XCTAssertTrue(ContentsRow.tap(row, in: app).ok, "the contents list chapter XXX")
        let moved = readsUntilMoved(from: first)
        print("REPRO jump contents: moved \(moved.ok) after \(moved.reads) reads\(moved.hung ? " (hang guard)" : "")")
        XCTAssertTrue(moved.ok, "the contents jump never moved the page in \(moved.reads) reads\(moved.hung ? " (hang guard)" : "")")
        XCTAssertTrue(keptWhatIsShown(), "the jump kept a place other than the page shown")
        leaveAndReturn(expecting: first, "contents jump")
    }

    /// A Contents jump whose chapter is still loading keeps the old page veiled until it has loaded, and
    /// the veil lifts onto words, never onto a blank page and Readium's spinner (#38). The load is held
    /// open for a set number of looks (`-GatefoldHoldChapterLoad`), as a slow device does: the old veil
    /// gave up after 160 looks (8 s) and lifted while the chapter still loaded.
    /// The veil's own limit (5 s on the clock, gatefold#694) is set past this test's reach
    /// (`-GatefoldVeilLimitSeconds 600`): on a starved runner the 400 held looks outlast 5 s, the veil let go
    /// as designed, and the test counted that as lifting early (probe run 46215779299, bare 10 of 16 samples).
    /// What a let-go mid-load leaves on screen is `testAVeilLetGoMidLoadLeavesWordsOrTheLoadingSign`.
    func testAJumpsVeilHoldsWhileTheChapterLoads() {
        let first = openFresh(["-GatefoldHoldChapterLoad", "400", "-GatefoldVeilLimitSeconds", "600"])
        showChrome()
        app.buttons["reader.contents"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter XXX")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter I")).firstMatch.waitForExistence(timeout: 10),
                      "the contents opened")
        XCTAssertTrue(ContentsRow.tap(row, in: app).ok, "the contents list chapter XXX")
        let held = app.descendants(matching: .any)["reader.loadingHeld"]
        let veil = app.descendants(matching: .any)["reader.veil"]
        XCTAssertTrue(held.waitForExistence(timeout: 10), "the chapter's load is held open")
        // Sampled until the held load ends: every sample while it is held must find the veil up.
        var samples = 0, bare = 0
        let up = Date().addingTimeInterval(120)
        while held.exists, Date() < up {
            samples += 1
            if !veil.exists, held.exists { bare += 1 }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        print("VEIL samples=\(samples) bareWhileLoading=\(bare) heldAtEnd=\(held.exists)")
        XCTAssertEqual(bare, 0, "the veil stayed up while the chapter loaded")
        XCTAssertFalse(held.exists, "the held load ended (the veil kept looking)")
        XCTAssertTrue(veil.waitForNonExistence(timeout: 15), "the veil lifted once the chapter had loaded")
        let words = waitForWords(changingFrom: first, timeout: 15)
        XCTAssertFalse(words.isEmpty, "the veil lifted onto words")
        XCTAssertNotEqual(opening(words), opening(first), "the jump moved the page")
        XCTAssertTrue(keptWhatIsShown(), "the jump kept a place other than the page shown")
    }

    /// A veil that lets go at its limit while the jump's chapter still loads leaves words or the loading
    /// sign on screen, never a bare page (gatefold#173 let it go; #38 is the bare page it must not show).
    /// The limit is 1 s on the clock (`-GatefoldVeilLimitSeconds 1`) and the load is held far longer, so
    /// the let-go always comes mid-load. Every look until the held load ends must find the page's words or
    /// Readium's spinner, as the app reads its screen at that look (`reader.screen`). The words probe can't
    /// judge it: it lags the page by its location report and a read of its words, and a look in that gap
    /// (0.76 s on probe run 46245496638) found no words and no spinner on a page that showed its words
    /// (run 46236533019, `samples=17 bare=1`).
    func testAVeilLetGoMidLoadLeavesWordsOrTheLoadingSign() {
        veilLetGoMidLoad()
    }

    /// The same let-go, come before the veil's cover went up: on a starved runner the old page took 2.3 s to picture,
    /// the 1 s limit passed first, and the jump went on with no cover (#747's App run 46447095565, job 141948872298).
    /// Its held load never armed, so the test had nothing to judge. Here the old page is pictured 2 s late
    /// (`-GatefoldSlowOldPagePicture 2`), every time: the jump still goes on mid-load, and the page shows its words
    /// or the loading sign.
    func testAVeilLetGoBeforeItsCoverLeavesWordsOrTheLoadingSign() {
        veilLetGoMidLoad(["-GatefoldSlowOldPagePicture", "2"], noCover: true)
    }

    private func veilLetGoMidLoad(_ extra: [String] = [], noCover: Bool = false) {
        _ = openFresh(["-GatefoldHoldChapterLoad", "4000", "-GatefoldVeilLimitSeconds", "1"] + extra)
        showChrome()
        app.buttons["reader.contents"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter XXX")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter I")).firstMatch.waitForExistence(timeout: 10),
                      "the contents opened")
        XCTAssertTrue(ContentsRow.tap(row, in: app).ok, "the contents list chapter XXX")
        let held = app.descendants(matching: .any)["reader.loadingHeld"]
        let veil = app.descendants(matching: .any)["reader.veil"]
        let letGo = app.descendants(matching: .any)["reader.veilLetGo"]
        let screen = app.descendants(matching: .any)["reader.screen"]
        XCTAssertTrue(held.waitForExistence(timeout: 10), "the chapter's load is held open")
        // Long enough for a starved runner: the limit is on the app's clock, not this wait's.
        XCTAssertTrue(letGo.waitForExistence(timeout: 120), "the veil never let go at its 1 s limit")
        if noCover {
            let how = letGo.value as? String ?? ""
            XCTAssertTrue(how.hasPrefix("no cover"), "the veil let go after its cover went up (\(how)): not the path under test")
        }
        XCTAssertTrue(held.exists, "the veil let go only once the load had ended: no let-go mid-load to judge")
        XCTAssertTrue(screen.exists, "the app reads its screen once the veil lets go")
        var samples = 0, bare = 0, shows: [String: Int] = [:]
        let up = Date().addingTimeInterval(30)
        while held.exists, Date() < up {
            if !veil.exists {
                samples += 1
                let now = screen.value as? String ?? "unread"
                shows[now, default: 0] += 1
                if now != "words", now != "spinner" { bare += 1 }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        print("VEIL let go mid-load: samples=\(samples) bare=\(bare) shows=\(shows.sorted { $0.key < $1.key }) heldAtEnd=\(held.exists)")
        XCTAssertGreaterThan(samples, 0, "the veil never came off while the load was held")
        XCTAssertEqual(bare, 0, "a veil let go mid-load left a page with no words and no loading sign")
    }

    /// A veil let go once its jump is back, its page still loading beneath it, leaves the page his and the way
    /// back up (gatefold#708: Back waited on the picture of a page the veil no longer covered). The model's watch
    /// lets such a veil go from its own branch, the jump back (`watchVeil`), and the marker's label says so
    /// (`reader.veilLetGo`: "its jump back", or "its jump on its way"). The scrubber's jump comes back at once
    /// (207 ms on main run 46221213484), and the load of its page is held far longer (`-GatefoldHoldChapterLoad
    /// 4000`, a minute and more), so the picture waits under the veil. The app says when the jump is back
    /// (`reader.jumpBack`), and his tap then lets the veil go: on a starved runner the jump can take longer than
    /// any short limit to come back, and a limit would then let go from the other branch. The limit itself is
    /// set past this test's reach (`-GatefoldVeilLimitSeconds 600`); a tap and the limit take the same branch.
    func testAVeilLetGoWithItsJumpBackLeavesBackUp() {
        _ = openFresh(["-GatefoldHoldChapterLoad", "4000", "-GatefoldVeilLimitSeconds", "600"])
        showChrome()
        let scrubber = app.descendants(matching: .any)["reader.scrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5))
        let from = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)))
        let held = app.descendants(matching: .any)["reader.loadingHeld"]
        let veil = app.descendants(matching: .any)["reader.veil"]
        let jumpBack = app.descendants(matching: .any)["reader.jumpBack"]
        let letGo = app.descendants(matching: .any)["reader.veilLetGo"]
        let back = app.descendants(matching: .any)["reader.back"].firstMatch
        XCTAssertTrue(held.waitForExistence(timeout: 30), "the jump's page load is held open")
        XCTAssertTrue(jumpBack.waitForExistence(timeout: 120), "the scrubber's jump never came back")
        XCTAssertTrue(veil.exists, "the veil was gone before the jump's page was pictured: no veil to let go")
        XCTAssertFalse(back.exists, "Back was up under the veil")
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(letGo.waitForExistence(timeout: 60), "his tap on the veil didn't let it go")
        let marker = try? letGo.snapshot()
        let how = marker?.label ?? "?", after = marker?.value as? String ?? "?"
        print("VEIL let go with its jump back: \(how), \(after) s, held \(held.exists)")
        XCTAssertEqual(how, "its jump back", "the veil let go, but not from its jump-back branch")
        XCTAssertTrue(after.hasPrefix("tap"), "the veil let go, but not by his tap: \(after)")
        XCTAssertTrue(veil.waitForNonExistence(timeout: 30), "the veil is still on the screen after it let go")
        XCTAssertTrue(back.waitForExistence(timeout: 30), "the jump is back and its veil let go, but Back isn't up")
        XCTAssertTrue(held.exists, "the held load ended before the veil was gone and Back up: nothing judged mid-load")
    }

    /// A Contents jump made while the page he leaves is still loading starts at once: the old page is
    /// pictured as it is, never waited on (the wait held the jump back about 60 s on CI's iPad, and the
    /// page never moved: gatefold#73). What the held load (1200 looks, about a minute) could hold back is
    /// the jump's start, so that is what is judged: the old page gets the one look a page still loading
    /// gets (`OldPagePicture.tries`), counted by the app in looks, and the veil is up within 10 probe
    /// reads of where the same jump from a loaded page has it, on the same runner. Both jumps then move
    /// the page and put up Back before `jumpReadLimit`.
    ///
    /// The far chapter's load after the start is the same code for both and is not judged in reads: on CI's
    /// iPad, at a load average near 400, it took 5.8 to 26.8 s run to run, with or without the hold,
    /// either one the slower (#73: loaded 22 and still loading 11 reads at e8d5ae1, 14 and 33 at
    /// d2534bd; run 43188075650, held first and last: held 10, loaded 27, loaded 26, held 11). In every
    /// one of those runs the jump pictured its old page in one look, under 0.7 s. A 60-read ceiling on the
    /// move timed that load, not the start (gatefold#358): across 41 runs from 11-15 to 11-16 the held
    /// jump moved in 7 to 82 reads and the loaded one in 10 to 52, with no step at any merge, and it failed
    /// only at the top of that spread (64 at 74383b3, 82 at b27d41b, at a load average near 600, where
    /// WebKit took 10 s to start the far chapter's web process). Both of those still started in 1 read.
    func testAJumpFromAPageStillLoadingStartsAtOnce() {
        let plain = contentsJumpReads([])
        let held = contentsJumpReads(["-GatefoldHoldOldPageLoad", "1200"])
        print("OLDPAGEHELD reads to start: loaded \(plain.start), still loading \(held.start); old page looks: loaded \(plain.looks.map(String.init) ?? "none"), still loading \(held.looks.map(String.init) ?? "none"); to move: loaded \(plain.move), still loading \(held.move); to Back: loaded \(plain.back), still loading \(held.back)")
        // Both jumps arrive: the page moves and Back comes up before the read limit. How long the far
        // chapter takes to load is the runner's (gatefold#358), so it is printed above, not judged.
        XCTAssertLessThan(plain.move, Self.jumpReadLimit, "the jump from a loaded page never moved the page")
        XCTAssertLessThan(held.move, Self.jumpReadLimit, "the jump from a page still loading never moved the page")
        XCTAssertLessThan(plain.back, Self.jumpReadLimit, "the jump from a loaded page never put up Back")
        XCTAssertLessThan(held.back, Self.jumpReadLimit, "the jump from a page still loading never put up Back")
        // The start. Both jumps ran under a veil, and the app kept the looks its old page took.
        XCTAssertNotNil(plain.looks, "the jump from a loaded page ran under a veil")
        XCTAssertNotNil(held.looks, "the jump from a page still loading ran under a veil")
        // One look for a page still loading (gatefold#155 took ten; waiting on it would take the 1200).
        XCTAssertEqual(held.looks, 1, "the jump from a page still loading looked at its old page \(held.looks ?? -1) times before it began")
        XCTAssertLessThanOrEqual(plain.looks ?? .max, 10, "the jump from a loaded page looked at its old page \(plain.looks ?? -1) times before it began")
        XCTAssertLessThanOrEqual(held.start, plain.start + 10, "a jump from a page still loading started only after \(held.start) reads (\(plain.start) from a loaded one)")
    }

    private static let jumpReadLimit = 400

    /// Opens fresh, jumps to chapter XXX through Contents, and counts probe reads from the tap until
    /// the jump starts (its veil is up), until the words change, and until Back is up (the limit when
    /// they never do); with the looks the app says the jump's old page took (nil when it ran unveiled).
    private func contentsJumpReads(_ extra: [String]) -> (start: Int, looks: Int?, move: Int, back: Int) {
        let first = openFresh(extra)
        showChrome()
        app.buttons["reader.contents"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter XXX")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter I")).firstMatch.waitForExistence(timeout: 10),
                      "the contents opened")
        let marker = app.descendants(matching: .any)["reader.jumpStartLooks"]
        XCTAssertFalse(marker.exists, "no veiled jump ran before the Contents jump")
        XCTAssertTrue(ContentsRow.tap(row, in: app).ok, "the contents list chapter XXX")
        // All counted from the tap: the reads until the veil is up, until the words change, and until
        // Back is up. A jump that moved the page with no veil seen started no later than it moved.
        let veil = app.descendants(matching: .any)["reader.veil"]
        var reads = 0, start: Int?, move: Int?, back: Int?
        while reads < Self.jumpReadLimit, move == nil || back == nil {
            if AppGone.ended(app, "the Contents jump", read: reads) { break }
            reads += 1
            if start == nil, veil.exists { start = reads }
            let now = visibleText
            if move == nil, !now.isEmpty, opening(now) != opening(first) { move = reads; start = start ?? reads }
            if back == nil, app.descendants(matching: .any)["reader.back"].firstMatch.exists { back = reads }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let looks = marker.exists ? (marker.value as? String).flatMap { Int($0) } : nil
        XCTAssertTrue(keptWhatIsShown(), "the jump kept a place other than the page shown")
        if extra.contains("-GatefoldHoldOldPageLoad") {
            XCTAssertTrue(app.descendants(matching: .any)["reader.oldPageHeld"].exists, "the old page's held load armed")
        }
        app.quit()
        return (start ?? reads, looks, move ?? reads, back ?? reads)
    }

    /// While the first page is still loading behind the opening cover, a tap still brings up the
    /// controls and Close still closes the book (#104): the cover took every tap, Close among them, for
    /// over a minute while a load hung (#94). The load is held open (`-GatefoldHoldOpeningLoad`), and
    /// each answer is judged in reads, never seconds.
    func testTheOpeningCoverLetsTheControlsThrough() {
        app.launchArguments = common + ["-GatefoldHoldOpeningLoad", "2400", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice"]
        app.launch()
        let held = app.descendants(matching: .any)["reader.loadingHeld"]
        let cover = app.descendants(matching: .any)["reader.opening"]
        let ready = app.descendants(matching: .any)["reader.pageReady"]
        XCTAssertTrue(held.waitForExistence(timeout: 60), "the first page's load is held open")
        XCTAssertTrue(cover.waitForExistence(timeout: 10), "the opening cover is up")

        // A tap in the middle of the cover: the controls come up within a few reads.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let close = app.buttons["reader.close"].firstMatch
        var reads = 0, up = false
        while reads < 15 {
            reads += 1
            if close.exists, close.isHittable { up = true; break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let stillLoading = held.exists && (ready.value as? String) == "0"
        print("PLACEHOLDER controls up=\(up) after \(reads) reads; still loading=\(stillLoading)")
        XCTAssertTrue(stillLoading, "the page was still loading when the controls were judged")
        XCTAssertTrue(up, "a tap on the opening cover brings up the controls")
        guard up else { return }

        // Close still closes the book while it loads.
        close.tap()
        let shelf = app.descendants(matching: .any)["library.grid"]
        reads = 0
        while reads < 25, !shelf.exists {
            reads += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        print("PLACEHOLDER shelf=\(shelf.exists) after \(reads) reads")
        XCTAssertTrue(shelf.exists, "Close on the opening cover goes back to the shelf")
    }

    /// The words a test reads are the words he sees: none while the opening cover is up, though the page beneath
    /// has laid out (gatefold#374). The reviewers' spread check, on its side with a launch jump, read the page's
    /// words from under a cover held for that jump (the open's rotation reflow didn't settle, and its 12 s watchdog
    /// read the page beneath), judged them settled, and tapped the cover's edge: that brought the controls up, as a
    /// tap on the cover does (#104), and its next tap took them down, so neither turned the page. Here the first
    /// page's load is held (`-GatefoldHoldOpeningLoad`) until the page beneath has reported its words, this test
    /// has read the screen 10 times since, and for 600 looks after, so the cover stays up for the launch jump with
    /// words beneath it, however slow the runner (the looks once counted from the open, and a starved runner spent
    /// them all first: run 44170382162). Each read under the cover must find no words; once it lifts,
    /// the words come. Judged in reads, never seconds.
    func testNoWordsAreReadUnderTheOpeningCover() {
        app.launchArguments = common + ["-GatefoldHoldOpeningLoad", "600", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        let cover = app.descendants(matching: .any)["reader.opening"]
        let beneath = app.descendants(matching: .any)["reader.wordsBeneath"]
        XCTAssertNotNil(ReaderReads.opened(app, "the jump's open", say: { print("PLACEHOLDER \($0)") }), "the reader's page is up")
        var coveredReads = 0, wordsUnderCover = 0, beneathReads = 0
        for read in 1...ReaderReads.coverReads {
            if AppGone.ended(app, "the opening cover's reads", read: read) { return }
            // The words first: read after the cover, they could be the uncovered page's.
            let words = visibleText
            guard cover.exists else { break }
            coveredReads += 1
            // The page beneath has words to leak: without them a read under the cover proves nothing.
            if !((beneath.value as? String) ?? "").isEmpty { beneathReads += 1 }
            if !words.isEmpty {
                wordsUnderCover += 1
                print("PLACEHOLDER words under the cover at read \(coveredReads): \(words.count) characters")
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        print("PLACEHOLDER the cover was up for \(coveredReads) reads; words beneath it on \(beneathReads); words read under it on \(wordsUnderCover)")
        XCTAssertGreaterThan(coveredReads, 0, "the opening cover was up while the jump went on")
        XCTAssertGreaterThan(beneathReads, 0, "the page beneath the cover had words that could have been read")
        XCTAssertEqual(wordsUnderCover, 0, "no words are read under the opening cover")
        guard wordsUnderCover == 0 else { return }
        XCTAssertFalse(cover.exists, "the opening cover lifted within \(ReaderReads.coverReads) reads")
        XCTAssertFalse(ReaderReads.settle(app, "the page once the cover lifted", say: { print("PLACEHOLDER \($0)") }).words.isEmpty,
                       "the words come once the cover has lifted")
    }

    /// The Cloud's offer, shown while the first page is still loading behind the opening cover, takes
    /// his tap: Catch up was drawn beneath the cover, which took the tap as a call for the controls, so
    /// the offer was never taken and the book stayed on its wordless cover (#46 at c8d3084, CI's iPad:
    /// ReopenAfterControls round 1, no words for 120 s after Catch up). Judged in reads, never seconds.
    func testTheCloudsOfferOverTheOpeningCoverTakesHisTap() {
        // The first page loads until Catch up is taken, however slow the runner (gatefold#277: 2400 looks ran out first).
        app.launchArguments = common + ["-GatefoldHoldOpeningLoadUntilCatchUp", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldNoLatency", "YES", "-GatefoldOpenBook", "gutenberg-pride-and-prejudice",
                                        // This host's queries take seconds; the offer mustn't fold between seeing it and the tap.
                                        "-GatefoldOfferFoldSeconds", "600"]
        app.launch()
        let held = app.descendants(matching: .any)["reader.loadingHeld"]
        let cover = app.descendants(matching: .any)["reader.opening"]
        let ready = app.descendants(matching: .any)["reader.pageReady"]
        let offer = app.buttons["banner.jump"], tab = app.descendants(matching: .any)["banner.tab"]
        // If it is folded into its tab anyway, the tab opens it again.
        let up = Date().addingTimeInterval(90)
        while !offer.exists, Date() < up {
            if tab.exists { tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(offer.exists, "the Cloud's place is offered while the first page loads")
        guard offer.exists else { return }
        let coverUp = cover.exists
        // Read as the tap is made, as the cover is: taking it lets the held load go on.
        let stillLoading = held.exists && (ready.value as? String) == "0"
        offer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // Taken: the offer and its tab are gone at once. Missed: the offer stays, or folds into its tab.
        var reads = 0, taken = false
        while reads < 10 {
            reads += 1
            if !offer.exists, !tab.exists { taken = true; break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        print("PLACEHOLDER offer taken=\(taken) after \(reads) reads; cover up=\(coverUp); still loading=\(stillLoading)")
        XCTAssertTrue(coverUp, "the opening cover was up when Catch up was tapped")
        XCTAssertTrue(stillLoading, "the page was still loading when Catch up was tapped")
        XCTAssertTrue(taken, "Catch up over the opening cover takes the tap")
        // And it lands: once the page shows, it is on words (the round that missed showed none for 120 s).
        XCTAssertFalse(waitForWords(timeout: 180).isEmpty, "the page never showed words after Catch up")
    }

    func testAScrubberJumpKeepsThePlace() {
        let first = openFresh()
        showChrome()
        let scrubber = app.descendants(matching: .any)["reader.scrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5))
        // A deliberate drag along the bar: a tap on it never jumps (PlaceUndoUITests).
        let from = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)))
        // The jump's landing, in reads, never seconds: on CI's iPad its chapter can load for over 25 s, and the old
        // 20 s wait and 2 s sleep read the page before the jump as the page it settled on (gatefold#309, run
        // 43277705735: still on its way 25 s after the drag, at a load average of 528).
        let moved = readsUntilMoved(from: first)
        print("REPRO jump scrubber: moved \(moved.ok) after \(moved.reads) reads\(moved.hung ? " (hang guard)" : "")")
        XCTAssertTrue(moved.ok, "the scrubber jump never moved the page in \(moved.reads) reads\(moved.hung ? " (hang guard)" : "")")
        leaveAndReturn(expecting: first, "scrubber jump")
    }

    /// Reads, at least 0.3 s apart, until the jump has landed: its veil down and the page showing words other than
    /// `first`'s (a page the jump passes on its way, its file's first, shows under the veil). Up to
    /// `ReaderReads.coverReads`, as long as a jump's chapter may take to load on a starved runner. `HangGuard` ends it
    /// only on a hang.
    private func readsUntilMoved(from first: String) -> (ok: Bool, reads: Int, hung: Bool) {
        let veil = app.descendants(matching: .any)["reader.veil"]
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: ReaderReads.coverReads))
        for read in 1...ReaderReads.coverReads {
            if AppGone.ended(app, "the jump's landing", read: read) { return (false, read, true) }
            let now = visibleText
            if !now.isEmpty, opening(now) != opening(first), !veil.exists { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        return (false, ReaderReads.coverReads, false)
    }

    /// The same jump left while its chapter still loads (`-GatefoldHoldJumpSends`: the jump never reaches
    /// the page, so Readium never reports it, as on a slow runner's iPad): nothing was written, and the
    /// reopen came back at the book's start (gatefold#279). The reopen is on the jump's page, never the
    /// opening one. The leave's ordinary write is held for good (`-GatefoldHoldLeaveWrites`), as the
    /// loading chapter held its read of the page until iOS ended Gatefold (gatefold#309): only what
    /// leaving writes at once counts.
    func testAScrubberJumpLeftWhileItsChapterLoadsKeepsItsTarget() {
        let first = openFresh(["-GatefoldHoldJumpSends", "YES", "-GatefoldHoldLeaveWrites", "YES"])
        showChrome()
        let scrubber = app.descendants(matching: .any)["reader.scrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5))
        let from = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.5)))
        let held = app.descendants(matching: .any)["reader.loadingHeld"]
        XCTAssertTrue(held.waitForExistence(timeout: 10), "the jump is held, never sent")
        // He leaves while it is still held: no turn, no wait for the page.
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        sleep(3)
        app.quit()
        app.launchArguments = common
        app.relaunch()
        let back = ReaderReads.settle(app, "the reopen after a scrubber jump left on its way") { print("REPRO jump \($0)") }.words
        XCTAssertFalse(back.isEmpty, "the reopen shows words")
        XCTAssertNotEqual(opening(back), opening(first), "after a scrubber jump left while its chapter loaded, the reopen is on the jump's page, not the opening one")
    }

    /// A reopen whose move after its load Readium never hears of (`-GatefoldLoseMoveReport`): main's iPad reopened on
    /// chapter XL, 0.78 into its file, while Readium still named the file's start (App run 46643836298), and nothing
    /// reported the page until his next move, so the running head, the page number and the Cloud's "here" all named
    /// the start. As the cover lifts, the place shown is the place he kept.
    func testAReopenWhoseMoveReadiumNeverHearsOfShowsThePlaceKept() {
        reopenWithItsMoveReportLost("YES")
    }

    /// The same, with Readium told a stale place partway through the file (0.5) in place of the move's: any place
    /// Readium names off the page shown leaves the head, the page number and the Cloud's "here" on it.
    func testAReopenWhoseMoveReadiumHearsAsAStalePlaceShowsThePlaceKept() {
        reopenWithItsMoveReportLost("0.5")
    }

    /// The same, with the open's cover forced ready while the restore's cover waits for the stale report: main run
    /// 47051996225's order, where a first chapter 7.9 s slow let the forced reveal check Readium's place first. The
    /// hook's premise must hold whichever cover lifts first. The stale report is let go 2 s into the wait, so the
    /// forced cover has lifted well before Readium names any place (main run 47094027092 read it in that gap).
    func testAReopenWhoseOpenIsForcedWhileTheStaleReportIsOnItsWayShowsThePlaceKept() {
        reopenWithItsMoveReportLost("0.5", extra: ["-GatefoldForceRevealDuringStaleWait", "YES",
                                                   "-GatefoldStaleReportLetGoAfter", "2"])
    }

    /// gatefold#1177: after a reopen Readium can name the chapter's start under his page until his next move (App run
    /// 46643836298). A tap on the ribbon then took every bookmark between the two as on his page and removed them,
    /// unseen, marking nothing. With a bookmark two pages before his place in the same file, the tap marks his page and
    /// keeps the earlier one.
    func testTheRibbonUnderAStaleReadiumMarksHisPageAndKeepsAnEarlierBookmark() {
        _ = openFresh()
        showChrome()
        contentsTap("Chapter XL")
        let veil = app.descendants(matching: .any)["reader.veil"]
        _ = readsUntil(4) { veil.exists }
        XCTAssertTrue(readsUntil(240) { !veil.exists }, "the jump landed")
        let count = app.descendants(matching: .any)["reader.bookmarkCount"]
        let marked = app.descendants(matching: .any)["reader.bookmarked"]
        // Two pages back, still in the chapter's file (it starts 0.78 into it), a bookmark.
        var words = waitForWords(changingFrom: "")
        for _ in 0..<2 {
            turn(forward: false)
            words = waitForWords(changingFrom: words)
        }
        showChrome()
        app.buttons["reader.bookmark"].tap()
        XCTAssertTrue(readsUntil(40) { (count.value as? String) == "1" }, "the earlier page is bookmarked")
        if app.buttons["reader.contents"].exists {
            app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(readsUntil(40) { !self.app.buttons["reader.contents"].exists }, "the controls went down")
        for _ in 0..<2 {
            turn(forward: true)
            words = waitForWords(changingFrom: words)
        }
        XCTAssertTrue(readsUntil(40) { (marked.value as? String) == "0" }, "his page is not marked")
        XCTAssertTrue(keptWhatIsShown(), "his page is kept")
        relaunchExtra = ["-GatefoldLoseMoveReport", "YES", "-GatefoldMoveReportLostForGood", "YES"]
        leaveAndRelaunch()
        XCTAssertTrue(pageReady(), "the reopened page showed")
        // The premise: Readium names the file's start under his page.
        let probe = app.descendants(matching: .any)["reader.namedAtLift"]
        _ = readsUntil(60) { !((probe.value as? String) ?? "").isEmpty }
        XCTAssertEqual(probe.value as? String, "0.000000", "Readium named the file's start as the cover lifted")
        XCTAssertTrue(readsUntil(40) { (count.value as? String) == "1" }, "the reopen has the earlier bookmark")
        XCTAssertEqual(marked.value as? String, "0", "the ribbon shows his page unmarked")
        showChrome()
        app.buttons["reader.bookmark"].tap()
        XCTAssertTrue(readsUntil(40) { (marked.value as? String) == "1" }, "the tap marks his page")
        XCTAssertEqual(count.value as? String, "2", "the earlier bookmark is kept beside his page's")
    }

    /// Jumps to chapter XL (0.78 into its file), leaves, and reopens with the page's first report of a place past its
    /// start lost (`lose`: "YES") or reported as another place (a progression), with `extra` launch arguments: the
    /// reopen names the place it shows.
    private func reopenWithItsMoveReportLost(_ lose: String, extra: [String] = []) {
        _ = openFresh()
        showChrome()
        contentsTap("Chapter XL")
        let veil = app.descendants(matching: .any)["reader.veil"]
        _ = readsUntil(4) { veil.exists }
        XCTAssertTrue(readsUntil(240) { !veil.exists }, "the jump landed")
        XCTAssertTrue(keptWhatIsShown(), "the jump kept the page shown")
        let chapter = tag(app.descendants(matching: .any)["reader.savedPlace"])
        XCTAssertGreaterThan(chapter?.1 ?? 0, 0.6, "the chapter starts well into its file, past the stale place")
        relaunchExtra = ["-GatefoldLoseMoveReport", lose] + extra
        leaveAndRelaunch()
        XCTAssertTrue(readsUntil(240) { self.app.descendants(matching: .any)["reader.page"].exists }, "the book reopened")
        XCTAssertTrue(pageReady(), "the reopened page showed")
        // The test's own premise first: Readium named the stale place (or, its report lost, the file's start) as the
        // cover lifted. If the hook let the page's real report through, there was nothing to catch, and it says so.
        // The probe is set once the hook's wait for the stale report ends, which can come after the cover lifts (main
        // run 47094027092 read it in that gap and found nothing): it is read once set, within 60 reads, past the
        // wait's 3 s and any let-go delay.
        let probe = app.descendants(matching: .any)["reader.namedAtLift"]
        _ = readsUntil(60) { !((probe.value as? String) ?? "").isEmpty }
        let named = (probe.value as? String) ?? ""
        let stale = Double(lose) ?? 0
        guard let heard = Double(named), abs(heard - stale) < 0.01 else {
            return XCTFail("the stale report didn't hold: Readium named \(named.isEmpty ? "nothing" : named) as the cover lifted, not \(stale)")
        }
        // The cover never waits on Readium's report: the page was asked again only once the cover had lifted.
        let asked = (app.descendants(matching: .any)["reader.askedAgain"].value as? String) ?? ""
        XCTAssertEqual(asked, "asked after the lift", "the cover lifted as it would have, and the page was asked again after it")
        let kept = keptWhatIsShown(reads: 4)
        let shown = tag(app.descendants(matching: .any)["reader.shownPlace"])
        print("MOVELOST \(lose) chapter \(chapter.map { "\($0.0)@\($0.1)" } ?? "none") shown \(shown.map { "\($0.0)@\($0.1)" } ?? "none")")
        XCTAssertTrue(kept, "the reopen shows the place it kept, not the place Readium last heard of")
        XCTAssertEqual(shown?.0, chapter?.0, "the place shown is in the chapter's file")
        XCTAssertLessThan(abs((shown?.1 ?? -9) - (chapter?.1 ?? 9)), 0.1, "the place shown is the chapter he chose")
    }

    /// A Contents jump left while its chapter still loads keeps the chapter he chose: never the place
    /// from before the jump, never its file's first page (gatefold#259). The reopen's saved place and page
    /// are judged against the same jump made again, unheld, to its end: same file, near the same place.
    func testAContentsJumpLeftWhileItsChapterLoadsKeepsTheChapter() {
        _ = openFresh(["-GatefoldHoldChapterLoad", "400"])
        let before = (app.descendants(matching: .any)["reader.savedPlace"].value as? String) ?? ""
        showChrome()
        contentsTap("Chapter XL")
        XCTAssertTrue(readsUntil(40) { self.app.descendants(matching: .any)["reader.loadingHeld"].exists }, "the chapter's load is held open")
        // He leaves while it is still on its way. The reopen meets CI's starved iPad (gatefold#310): Readium puts it
        // on its file's first page, and the page answers no script past the cover's own bound.
        relaunchExtra = Self.stalledReopen
        leaveAndRelaunch()
        // Judged by places, not words: the place from before the jump is the book's opening, its cover
        // page, which has none, so a reopen there (main's, the red) shows no words to wait for.
        XCTAssertTrue(readsUntil(240) { self.app.descendants(matching: .any)["reader.page"].exists }, "the book reopened")
        // Judged as the cover lifts: the first page he sees is the place kept, not one put right later.
        XCTAssertTrue(pageReady(), "the reopened page showed")
        XCTAssertTrue(keptWhatIsShown(reads: 4), "the reopen shows the place it kept")
        let reopened = tag(app.descendants(matching: .any)["reader.savedPlace"])
        // Past the opening (the chapter's place), the page must show words: a blank page there is a reopen bug.
        if let r = reopened, "\(r.0)@\(String(format: "%.5f", r.1))" != before, !r.0.hasPrefix("wrap") {
            XCTAssertFalse(waitForWords().isEmpty, "the reopen on the chapter's place shows words")
        }
        // The same jump, to its end: where the chapter he chose is.
        showChrome()
        contentsTap("Chapter XL")
        let veil = app.descendants(matching: .any)["reader.veil"]
        _ = readsUntil(4) { veil.exists }
        XCTAssertTrue(readsUntil(240) { !veil.exists }, "the jump landed")
        XCTAssertTrue(keptWhatIsShown(), "the jump kept the page shown")
        let chapter = tag(app.descendants(matching: .any)["reader.savedPlace"])
        print("CONTENTSLEFT before \(before) reopened \(reopened.map { "\($0.0)@\($0.1)" } ?? "none") chapter \(chapter.map { "\($0.0)@\($0.1)" } ?? "none")")
        XCTAssertNotNil(reopened, "the reopen kept a place")
        XCTAssertNotEqual(reopened.map { "\($0.0)@\(String(format: "%.5f", $0.1))" }, before, "the reopen is not the place from before the jump")
        XCTAssertEqual(reopened?.0, chapter?.0, "the reopen is in the chapter's file")
        XCTAssertGreaterThan(chapter?.1 ?? 0, 0.1, "the chapter starts partway through its file, so its file's first page is another place")
        XCTAssertGreaterThan(reopened?.1 ?? 0, 0.01, "the reopen is its file's first page")
        XCTAssertLessThan(abs((reopened?.1 ?? -9) - (chapter?.1 ?? 9)), 0.1, "the reopen is at the chapter he chose, not its file's first page")
    }

    /// A reopen on his words, upright, with no picture of his page, whose page answers no script past the cover's
    /// own bound, and Readium's first page off his words: the page he sees once it shows is his. On main 361a0b6 the
    /// cover's bound showed Readium's page, and the settle that found his words later only offered them (gatefold#373,
    /// 6 pages early; gatefold#332, under a rotation's restore).
    func testAReopenWhosePageAnswersLateShowsHisWords() {
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        let first = ReaderReads.settle(app, "the launch jump's page") { print("REOPENLATE \($0)") }.words
        // His turn writes his place with his words.
        turn(forward: true)
        XCTAssertTrue(readsUntil(240) { let now = self.visibleText; return !now.isEmpty && now != first }, "his turn moved the page")
        let his = ReaderReads.settle(app, "his page") { print("REOPENLATE \($0)") }.words
        XCTAssertNotEqual(opening(his), opening(first), "his turn moved the page")
        let saved = (app.descendants(matching: .any)["reader.savedWords"].value as? String) ?? ""
        XCTAssertFalse(saved.isEmpty, "his place carries his words")
        // The controls up as he leaves: no picture of his page is kept, so nothing covers the page but the cover.
        showChrome()
        relaunchExtra = Self.lateReopenOffHisWords
        leaveAndRelaunch()
        XCTAssertTrue(readsUntil(240) { self.app.descendants(matching: .any)["reader.page"].exists }, "the book reopened")
        XCTAssertFalse(app.descendants(matching: .any)["reader.reopenPicture"].exists, "no picture of his page covers the reopen")
        // Judged as the cover lifts: the first page he sees, not one put right later.
        XCTAssertTrue(pageReady(), "the reopened page showed")
        let back = ReaderReads.settle(app, "the reopen") { print("REOPENLATE \($0)") }.words
        print("REOPENLATE his \(opening(his).count) chars, reopen same \(opening(back) == opening(his))")
        XCTAssertEqual(opening(back), opening(his), "the reopen shows his page")
    }

    /// The reopen above: Readium starts it on its chapter's start, and no script answers for 400 looks (at least 20 s),
    /// past the cover's own 11.5 s, as on CI's starved iPad (gatefold#310, #373).
    private static let lateReopenOffHisWords = ["-GatefoldReopenOffHisWords", "YES", "-GatefoldStallOpenScripts", "400"]

    private func contentsTap(_ title: String) {
        app.buttons["reader.contents"].tap()
        // Exactly this chapter: Contents shows the title tidied ("Chapter XL", its full stop dropped by
        // `Headings.tidy`), alone or followed by its page number, and "Chapter XL" also starts XLI to XLIX.
        let row = app.buttons.matching(NSPredicate(format: "label ==[c] %@ OR label BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@", title, title + ",", title + " ")).firstMatch
        // Contents opens scrolled to the chapter he is in, so any chapter row shows it opened.
        let anyChapter = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "Chapter ")).firstMatch
        XCTAssertTrue(readsUntil(40) { anyChapter.exists }, "the contents opened")
        // Brought into view by frame reads and held drags, never `isHittable` or a fling (gatefold#98): Chapter XL is
        // further down than XXX, so it gets twice the drags; opened on it, it is tapped where it is.
        XCTAssertTrue(ContentsRow.tap(row, in: app, reads: 160, drags: 40).ok, "the contents list \(title)")
    }

    private func tag(_ e: XCUIElement) -> (String, Double)? {
        let parts = ((e.value as? String) ?? "").split(separator: "@")
        guard parts.count == 2, let p = Double(parts[1]) else { return nil }
        return (String(parts[0]), p)
    }

    private func turn(forward: Bool) {
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.97 : 0.03, dy: 0.5)).tap()
    }

    private func leaveAndRelaunch() {
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        sleep(3)
        app.quit()
        app.launchArguments = common + relaunchExtra
        app.relaunch()
    }

    private var relaunchExtra: [String] = []
    /// A reopen as CI's starved iPad met it (run 43291536110, gatefold#310): on its file's first page, and no script
    /// answered for 400 looks (at least 20 s), past the cover's own 11.5 s.
    private static let stalledReopen = ["-GatefoldReopenOnChapterStart", "YES", "-GatefoldStallOpenScripts", "400"]

    /// Reads (at least 0.25 s apart) until the reader reports its page shown: 1200, past the cover's longest hold.
    private func pageReady(reads: Int = 1200, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let ready = app.descendants(matching: .any)["reader.pageReady"]
        return readsUntil(reads, file: file, line: line) { ready.exists && (ready.value as? String) == "1" }
    }

    /// Judged in reads, one every 0.25 s, never a timeout in seconds; a hang guard sized from the reads stops a stuck query.
    /// A hang fails on its own, with its read count and the caller's line, so a red says which it was (`HangGuard`).
    private func readsUntil(_ reads: Int, file: StaticString = #filePath, line: UInt = #line, _ done: () -> Bool) -> Bool {
        let hung = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 0..<reads {
            if AppGone.ended(app, "readsUntil", read: read) { return false }
            if done() { return true }
            if Date() > hung { XCTFail("hang guard: stuck at read \(read) of \(reads)", file: file, line: line); return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return done()
    }

    /// The review's path on the iPad spread: his place is saved (a turn there and back), he closes the
    /// book, opens it from the shelf, and leaves twice without turning. Build 17 reopened chapter X,
    /// then XI, from chapter XIX.
    func testOpenedFromTheShelfThenLeftTwiceWithoutATurnKeepsThePlace() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        let first = waitForWords()
        sleep(3)
        turn(forward: true)
        _ = waitForWords(changingFrom: first, timeout: 10)
        sleep(2)
        turn(forward: false)
        sleep(3)
        let saved = opening(visibleText)
        XCTAssertFalse(saved.isEmpty)

        showChrome()
        app.buttons["reader.close"].firstMatch.tap()
        let cover = app.descendants(matching: .any)["book.gutenberg-pride-and-prejudice"].firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 15), "back on the shelf")
        sleep(2)
        // He leaves from the shelf for the Home Screen, as in the rounds below. Terminating the app in front
        // while it warms books behind the shelf failed outright on CI after 73 to 148 s, and left it running
        // past the test (gatefold#161); his place was written at his last turn.
        leaveAndRelaunch()
        XCTAssertTrue(cover.waitForExistence(timeout: 30), "the shelf after a relaunch")
        cover.tap()
        _ = waitForWords()
        sleep(4)
        XCTAssertEqual(opening(visibleText), saved, "opened from the shelf on his saved page")

        for round in 1...2 {
            leaveAndRelaunch()
            _ = waitForWords()
            sleep(5)
            XCTAssertEqual(opening(visibleText), saved, "reopen \(round) after leaving without a turn is on his page")
        }
    }

    private func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// The review's rotation path: a Contents jump, two pages read in portrait, a turn to landscape and
    /// out without a turn. Build 17 reopened a page early each time (his first line on the right-hand
    /// page, the saved place rewritten to the spread's left edge). A layout change never moves the place:
    /// every reopen shows his first words, however many times he leaves.
    func testReadInPortraitRotatedThenLeftKeepsHisFirstWords() throws {
        try rotateThenLeave(furniture: false)
    }

    /// The same with page numbers on, as he reads: the count runs while he reads and rotates.
    func testWithPageNumbersOnReadInPortraitRotatedThenLeftKeepsHisFirstWords() throws {
        try rotateThenLeave(furniture: true)
    }

    private func rotateThenLeave(furniture: Bool) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread on rotation is an iPad path")
        XCUIDevice.shared.orientation = .portrait
        relaunchExtra = furniture ? ["-GatefoldPageFurniture", "YES"] : []
        let first = openFresh(relaunchExtra)
        showChrome()
        app.buttons["reader.contents"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter XXX")).firstMatch
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter I")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(ContentsRow.tap(row, in: app).ok, "the contents list chapter XXX")
        // The jump is waited for until it lands, in reads, as the contents jump above is: on a starved iPad chapter
        // XXX took 51 s to load, past a 20 s clock and the place check's reads after it (gatefold#500).
        let moved = readsUntilMoved(from: first)
        print("REPRO jump contents: moved \(moved.ok) after \(moved.reads) reads\(moved.hung ? " (hang guard)" : "")")
        XCTAssertTrue(moved.ok, "the contents jump never moved the page in \(moved.reads) reads\(moved.hung ? " (hang guard)" : "")")
        XCTAssertTrue(keptWhatIsShown(), "the jump kept a place other than the page shown")
        var words = visibleText
        sleep(3)
        for _ in 0..<2 {
            turn(forward: true)
            words = waitForWords(changingFrom: words, timeout: 10)
            sleep(2)
        }
        let his = opening(visibleText)
        XCTAssertFalse(his.isEmpty)

        // The layout counted before the rotation, read until there is one (a fresh install, `-GatefoldReset`,
        // keeps no counts, so every layout after it is counted behind the page).
        var portraitLayout = pageCountLayout
        for _ in 0..<40 where portraitLayout.isEmpty {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            portraitLayout = pageCountLayout
        }
        XCTAssertFalse(portraitLayout.isEmpty, "the portrait page has a layout to count")
        XCUIDevice.shared.orientation = .landscapeLeft
        // He stays on the new spread until its page count has finished behind it, then until its words hold
        // still: counted in reads, never a fixed wait (gatefold#210, which a 45 s sleep let run out first).
        XCTAssertTrue(spreadCounted(after: portraitLayout), "the spread's page count finished")
        _ = steadyWords()
        // The place he left: the saved place's words begin on a whole word, which the spread shows; the portrait
        // opening can begin with the tail of a word the page cut, which it never shows (gatefold#434, run 43936540323).
        let savedInPortrait = flat(savedWords)
        let expected = savedInPortrait.isEmpty ? his.split(separator: " ").dropFirst().joined(separator: " ") : opening(savedInPortrait)
        XCTAssertFalse(expected.isEmpty)
        XCTAssertTrue(flat(visibleText).contains(expected), "the spread shows his first words")
        let spread = opening(visibleText)
        for round in 1...3 {
            leaveAndRelaunch()
            _ = waitForWords()
            sleep(6)
            XCTAssertTrue(flat(visibleText).contains(expected), "reopen \(round) after a rotation and no turn shows his first words")
            XCTAssertEqual(opening(visibleText), spread, "reopen \(round) is the spread he left, not one a page early")
        }
    }

    /// Scroll mode: a scroll is his move even after the launch reflow, through all of a long scroll's
    /// reports, so a reopen shows where he scrolled to, not where the scroll began. Every wait is a
    /// count of reads of the page, never seconds (#171).
    func testScrolledAfterTheLaunchReflowThenLeftKeepsWhereHeScrolled() {
        scrollAfterTheLaunchReflowThenLeave()
    }

    /// The same, with the first launch's reflows stalled behind their cover (`-GatefoldStallReflow`; the reopen isn't),
    /// so the switch to Scroll settles only after the 12 s watchdog shows its page and starts it again, as on CI's slow
    /// iPad. The words probe holds still meanwhile, and a swipe then lands on a page that can't move: swiping once the
    /// words held still, without waiting for the reflow to settle, failed "the scroll moved the words" (gatefold#342).
    func testScrolledAfterAStalledSwitchToScrollKeepsWhereHeScrolled() {
        scrollAfterTheLaunchReflowThenLeave(["-GatefoldStallReflow", "YES"])
    }

    /// The switch to Scroll whose first script never came back, so the watchdog started its reflow again: his swipes
    /// still scroll the page. Main's starved iPad (run 46300269134) scrolled nothing in six swipes after that restart.
    func testScrolledAfterASwitchToScrollWhoseScriptStalledKeepsWhereHeScrolled() {
        scrollAfterTheLaunchReflowThenLeave(["-GatefoldStallFirstScript", "YES"])
    }

    private func scrollAfterTheLaunchReflowThenLeave(_ extra: [String] = []) {
        var first = openFresh(extra)
        // A fresh install offers the Cloud's place and never lands on it (#46): the book opens on its
        // cover, which has no words to scroll through. He takes the offer, as he would.
        if first.isEmpty { first = takeTheCloudsOffer() }
        XCTAssertFalse(first.isEmpty, "the page he scrolls from shows words")
        // The controls: a tap of the offer's that met the page as it folded may have brought them up already,
        // and then a tap would put them away (#171's probe 42969303572). Up to three taps, each looked for.
        let contents = app.buttons["reader.contents"]
        var taps = 0
        while !contents.waitForExistence(timeout: 5), taps < 3 {
            taps += 1
            app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(contents.exists, "a tap brings up the controls")
        let appearance = app.descendants(matching: .any)["reader.appearance"].firstMatch
        appearance.tap()
        let turnStyle = app.descendants(matching: .any)["appearance.pageTurn"].firstMatch
        XCTAssertTrue(turnStyle.waitForExistence(timeout: 5))
        turnStyle.tap()
        let scroll = app.buttons["Scroll"].firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5), "the page turn menu offers Scroll")
        let reflowBefore = ReaderReads.reflowNumber(app)
        scroll.tap()
        let close = app.buttons["appearance.close"].exists ? app.buttons["appearance.close"] : app.buttons["appearance.back"]
        if close.exists { close.tap() } else { app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap() }
        // The switch to Scroll reflows the book: he swipes once its reflow has settled and the page has held still.
        // Settled, not only still: on CI's slow iPad the reflow ran past the 12 s watchdog, which showed the page and
        // started it again while the Scroll layout loaded under Readium's spinner. The words probe held still only
        // because nothing reported, and six swipes on the loading page moved nothing (gatefold#342).
        XCTAssertNotNil(ReaderReads.reflowSettled(app, since: reflowBefore, "the switch to Scroll") { print("SCROLL \($0)") },
                        "the switch to Scroll's reflow (newer than \(reflowBefore)) settled")
        let before = steadyWords()
        let page = app.descendants(matching: .any)["reader.page"]
        let savedBefore = savedWords
        for _ in 0..<6 { page.swipeUp(velocity: .fast) }
        let scrolled = steadyWords()
        XCTAssertNotEqual(opening(scrolled), opening(first), "the scroll moved the words")
        XCTAssertNotEqual(opening(scrolled), opening(before), "the scroll moved the words from where Scroll began")
        // He leaves once his scroll's place is written, not after a guessed number of seconds: the saved
        // words are words of the page he scrolled to. A gate, not a check: the reopen below judges.
        let lead = flat(opening(scrolled)).split(separator: " ").prefix(4).joined(separator: " ")
        var looks = 0
        while looks < 150 {
            let saved = flat(savedWords)
            if saved != flat(savedBefore), !saved.isEmpty, flat(scrolled).contains(saved.split(separator: " ").prefix(4).joined(separator: " ")) || saved.contains(lead) { break }
            looks += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        print("SCROLL his place written \(looks < 150) after \(looks) looks")
        leaveAndRelaunch()
        XCTAssertTrue(page.waitForExistence(timeout: 60))
        let ready = app.descendants(matching: .any)["reader.pageReady"]
        looks = 0
        while looks < 300, (ready.value as? String) != "1" {
            if AppGone.ended(app, "the page ready", read: looks) { break }
            looks += 1
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        print("SCROLL reopen page ready \(looks < 300) after \(looks) looks")
        let back = steadyWords()
        let words = opening(scrolled).split(separator: " ").prefix(6).joined(separator: " ")
        XCTAssertTrue(flat(back).contains(words), "reopened where he scrolled to")
    }

    private var pageCount: String { (app.descendants(matching: .any)["reader.pageCount"].value as? String) ?? "" }
    private var pageCountLayout: String { (app.descendants(matching: .any)["reader.pageCountLayout"].value as? String) ?? "" }

    /// After a rotation, true once the two-column spread (a layout other than `old`, the one counted before
    /// it) has its whole total. The layout is read on both sides of the total, so a total read across a layout swap never
    /// counts: a portrait count still finishing during the reflow is the old layout's (#210's review).
    /// Bounded by reads; a whole count of a book on a slow iPad runner takes about 50 s (#94's probes),
    /// which 1200 reads a quarter second apart cover.
    private func spreadCounted(after old: String, reads limit: Int = 1200) -> Bool {
        for read in 0..<limit {
            if AppGone.ended(app, "the spread's count", read: read) { return false }
            let before = pageCountLayout, total = pageCount, after = pageCountLayout
            if before.contains("-c2-"), before != old, before == after, !total.isEmpty {
                print("ROTATION spread counted after \(read) reads")
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }

    private var savedWords: String { (app.descendants(matching: .any)["reader.savedWords"].value as? String) ?? "" }

    /// The page's words once the same non-empty words have been read `hold` times in a row. The bound
    /// is a count of reads, generous enough for a slow iPad's restarting reflow.
    private func steadyWords(hold: Int = 20, reads limit: Int = 600) -> String {
        var last = "", same = 0, reads = 0
        while reads < limit {
            if AppGone.ended(app, "steady words", read: reads) { break }
            reads += 1
            let now = visibleText
            if now == last { same += 1 } else { last = now; same = 1 }
            if !now.isEmpty, same >= hold { return now }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return visibleText
    }

    /// Takes the Cloud's offer on a fresh install's wordless cover, and returns the page's words.
    /// Unanswered, the offer folds into its tab, and it can fold between a look and the tap: this
    /// test's own lookup timed out on the tab (#171 at :392) and tapped an offer gone by the tap
    /// ("Failed to tap banner.jump"). So every look opens the tab if the offer has folded and taps the
    /// offer where it was just seen, until the page shows words (as `takeTheOffer` does since #178).
    /// The tap goes to the point, so an offer that folded in between makes no failed tap. Bounded by
    /// looks, not seconds.
    /// Where to tap `element`, read from its frame. Never `isHittable`: asked of an offer in the middle of
    /// folding, XCTest fails the test ("Activation point invalid", #171's probe 42966309493).
    private func tappable(_ element: XCUIElement) -> CGRect? {
        HitCheck.frame(of: element).flatMap { HitCheck.usable($0, within: app.frame) }
    }

    private func takeTheCloudsOffer() -> String {
        let offer = app.descendants(matching: .any)["banner.jump"].firstMatch
        let tab = app.descendants(matching: .any)["banner.tab"].firstMatch
        let origin = app.coordinate(withNormalizedOffset: .zero)
        var looks = 0, offers = 0, tabs = 0, quiet = 0
        while looks < 400, visibleText.isEmpty {
            looks += 1
            // After a tap the page gets some looks to answer before another: a second tap on a page that has
            // just landed would turn it or bring up the controls.
            if quiet > 0 {
                quiet -= 1
            } else if offer.exists, let f = tappable(offer) {
                origin.withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
                offers += 1
                quiet = 10
            } else if tab.exists, let f = tappable(tab) {
                origin.withOffset(CGVector(dx: f.midX, dy: f.midY)).tap()
                tabs += 1
                quiet = 2
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        print("SCROLL offer taps \(offers), tab taps \(tabs), looks \(looks), words \(!visibleText.isEmpty)")
        XCTAssertGreaterThan(offers, 0, "a fresh install on the cover offers the Cloud's place")
        return waitForWords()
    }

    /// The place kept is the page Readium shows: same file, near the same place in it (gatefold#166: a
    /// Contents jump kept its file's first page while the page went on to the chapter 0.79 into it).
    /// Judged in reads; a mismatch that lasts all of them is a wrong place kept.
    private func keptWhatIsShown(reads: Int = 40) -> Bool {
        let saved = app.descendants(matching: .any)["reader.savedPlace"], shown = app.descendants(matching: .any)["reader.shownPlace"]
        func tag(_ e: XCUIElement) -> (String, Double)? {
            let parts = ((e.value as? String) ?? "").split(separator: "@")
            guard parts.count == 2, let p = Double(parts[1]) else { return nil }
            return (String(parts[0]), p)
        }
        for _ in 0..<reads {
            if let a = tag(saved), let b = tag(shown), a.0 == b.0, abs(a.1 - b.1) < 0.1 { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return false
    }
}

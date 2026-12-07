import UIKit
import XCTest

/// Contents closes the way a reader's sheet does: a swipe down from its header, a swipe down in the list once it is at
/// its top, or a pull that takes the list past its top. Flicking through the list never closes it. Build 47's review
/// swiped down fast and pulled down from inside the list, on iPad and on the folded Duo, and Contents stayed up every
/// time: both began in a list scrolled away from its top, so they scrolled it back and stretched it past the top, and
/// the sheet never took them over. The swipes from the header and from the list's top passed before the change too;
/// the pull past the top failed on both devices. Closed without a row chosen, Contents leaves the very page he was on.
/// Pages are compared by a hash of their words, never the words (no book text in a log). Judged in reads.
@MainActor
final class ContentsCloseUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    /// The Contents list's chapter rows, his current one included.
    private var contentsRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR identifier BEGINSWITH %@", "contents.current", "contents.entry."))
    }
    private var list: XCUIElement { app.collectionViews.firstMatch }
    /// The book's first chapter row: on screen only when the list is at (or near) its top.
    private var firstRow: XCUIElement { el("contents.entry.0") }

    private func hash(_ text: String) -> String {
        var h: UInt32 = 0x811C_9DC5
        for b in text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ").utf8 { h = (h ^ UInt32(b)) &* 0x0100_0193 }
        return String(format: "%08x", h)
    }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> (ok: Bool, reads: Int, hung: Bool) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, "readsUntil", read: read) { return (false, read, true) }
            if done() { return (true, read, false) }
            if Date() > guardEnds { return (false, read, true) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return (false, reads, false)
    }

    /// Opens the book fresh half way through, its Contents list opening on a chapter far from the top, and returns the
    /// settled page.
    private func open() -> String {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52"]
        app.launch()
        let page = ReaderReads.settle(app, "the opened page") { print("CONTENTSCLOSE \($0)") }.words
        let window = app.windows.firstMatch.frame
        print("CONTENTSCLOSE opened \(hash(page)) in a \(Int(window.width))x\(Int(window.height)) window")
        return page
    }

    private func openContents() {
        var shown = (ok: false, reads: 0, hung: false)
        for _ in 0..<4 where !app.buttons["reader.contents"].exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            shown = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
            if shown.hung { break }
        }
        XCTAssertTrue(app.buttons["reader.contents"].exists, "the controls came up\(shown.hung ? " (hang guard)" : "")")
        app.buttons["reader.contents"].tap()
        let up = readsUntil(reads: 60) { contentsRows.firstMatch.exists }
        XCTAssertTrue(up.ok, "Contents opened within \(up.reads) reads\(up.hung ? " (hang guard)" : "")")
        XCTAssertTrue(list.exists, "the Contents list")
        XCTAssertFalse(firstRow.exists, "Contents opened on his chapter, away from the list's top")
    }

    /// Waits until the list has stopped coasting: the same rows at the same heights for three reads.
    private func waitForStill(file: StaticString = #filePath, line: UInt = #line) {
        var last = "", same = 0
        let still = readsUntil(reads: 60) {
            let now = contentsRows.allElementsBoundByIndex.prefix(3).map { "\($0.identifier)@\(Int($0.frame.minY))" }.joined(separator: ",")
            same = now == last ? same + 1 : 0
            last = now
            return same >= 3
        }
        XCTAssertTrue(still.ok, "the list stopped within \(still.reads) reads\(still.hung ? " (hang guard)" : "")", file: file, line: line)
    }

    /// Contents is still up after the list has settled: a gesture that must not close it didn't.
    private func expectStillUp(_ how: String, file: StaticString = #filePath, line: UInt = #line) {
        waitForStill(file: file, line: line)
        let up = contentsRows.firstMatch.exists && list.exists
        print("CONTENTSCLOSE \(how): still up \(up)")
        XCTAssertTrue(up, "\(how) closed Contents", file: file, line: line)
    }

    /// A swipe, in pixels a second. `XCUIGestureVelocity.fast` and `.slow` are markers that only `swipeDown(velocity:)`
    /// and its kin understand (they read -30 and -20); handed to a drag, they jump the finger to its end with no
    /// speed, and no sheet or list takes that for a swipe.
    private let swipe = XCUIGestureVelocity(2000)
    /// A pull, slow enough that the finger, not a flick, carries it.
    private let pull = XCUIGestureVelocity(400)

    /// A finger on the list, `dy` points down (negative: up), released while still moving: a flick.
    private func flick(dy: CGFloat) {
        let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: dy > 0 ? 0.25 : 0.75))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: swipe, thenHoldForDuration: 0)
    }

    /// Flicks the list down until its first chapter shows, each a short flick from a list not yet at its top, so the
    /// list's own coasting carries it there, not his finger; then waits for it to rest.
    private func flickToTop() {
        for _ in 0..<30 where !firstRow.exists {
            flick(dy: 120)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            XCTAssertTrue(contentsRows.firstMatch.exists, "a flick toward the list's top closed Contents")
        }
        waitForStill()
        XCTAssertTrue(firstRow.exists, "the list reached its top")
        print("CONTENTSCLOSE at the top: first row at \(Int(firstRow.frame.minY)), list at \(Int(list.frame.minY))")
    }

    /// Waits for Contents to be gone: no row and no list left.
    private func expectContentsClosed(_ how: String, file: StaticString = #filePath, line: UInt = #line) {
        let gone = readsUntil(reads: 30) { !contentsRows.firstMatch.exists && !list.exists }
        print("CONTENTSCLOSE \(how): closed \(gone.ok) in \(gone.reads) reads")
        XCTAssertTrue(gone.ok, "\(how) closed Contents within \(gone.reads) reads\(gone.hung ? " (hang guard)" : "")", file: file, line: line)
    }

    private func expectSamePage(as before: String, _ how: String, file: StaticString = #filePath, line: UInt = #line) {
        let after = ReaderReads.settle(app, "the page after \(how)") { print("CONTENTSCLOSE \($0)") }.words
        print("CONTENTSCLOSE \(how): \(hash(before)) -> \(hash(after)); back up \(el("reader.back").exists)")
        XCTAssertEqual(hash(after), hash(before), "\(how) moved the page (\(hash(before)) to \(hash(after)))", file: file, line: line)
        XCTAssertFalse(el("reader.back").exists, "\(how) left a Back to return from", file: file, line: line)
    }

    /// A fast swipe down that starts on the header, the list still on his chapter part way down: Contents goes.
    /// On a starved runner (load 366 on 3 cores) the swipe once never reached the app: its screen recording shows
    /// nothing move for 20 s after it (gatefold#772, App run 46375442556). The app counts the touches that begin in
    /// it, so a swipe it never received is sent again, at most twice, and said so; one it received must close
    /// Contents the first time.
    func testAFastSwipeDownFromTheHeaderClosesContents() {
        let before = open()
        // The reader's own marker: it stays up after Contents closes, so the count is read whatever the swipe did. Read
        // first with the reader on screen, before Contents covers it.
        let resigned = el("reader.resignedActive")
        func inactives() -> Int { Int((resigned.value as? String) ?? "") ?? -1 }
        XCTAssertTrue(resigned.exists, "the app's count of times it stopped being active, on the reader in UI tests")
        XCTAssertEqual(inactives(), 0, "the app stopped being active before the swipe")
        openContents()
        let header = el("contents.header")
        XCTAssertTrue(header.exists, "Contents' header")
        let touches = el("contents.touchesBegan")
        XCTAssertTrue(touches.exists, "the app's count of touches begun, shown with Contents in UI tests")
        func begun() -> Int { Int((touches.value as? String) ?? "") ?? -1 }
        // From the header's blank strip left of the tabs, at the tabs' height. Not its top padding: begun at 0.15 of the
        // header on the Duo, the swipe was iOS's pull-down from the screen's top edge, and the app went inactive (App run
        // 46762668411, duo-contents). Not the tabs: begun at the header's middle, the swipe was the segmented picker's,
        // and the sheet never moved (App run 46882517544, duo-contents).
        let tabs = header.segmentedControls.firstMatch
        XCTAssertTrue(tabs.exists, "Contents' tabs, in its header")
        let blank = tabs.frame.minX - header.frame.minX
        guard blank >= 12 else {
            return XCTFail("the header has no blank strip left of its tabs to swipe from (\(Int(blank)) pt)")
        }
        let start = CGVector(dx: blank / 2, dy: tabs.frame.midY - header.frame.minY)
        var swipes = 0
        while true {
            let counted = begun()
            let from = header.coordinate(withNormalizedOffset: .zero).withOffset(start)
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 220)), withVelocity: swipe, thenHoldForDuration: 0)
            swipes += 1
            let gone = readsUntil(reads: 30) { !contentsRows.firstMatch.exists && !list.exists }
            if gone.ok || swipes == 3 || !touches.exists || begun() != counted { break }
            print("CONTENTSCLOSE swipe \(swipes) never reached the app (touches begun still \(counted)); sent again")
        }
        // What the app saw of the last swipe: how fast it came, how far the sheet came down under it, what took it.
        print("CONTENTSCLOSE a fast swipe down from the header, as the app saw it: \((el("reader.lastDrag").value as? String) ?? "no marker")")
        // Every time, Contents closed or not: a swipe can close Contents and still start iOS's own gesture from the top
        // edge, and the app resigning active is how that shows.
        XCTAssertTrue(resigned.exists, "the app's count of times it stopped being active, after the swipe")
        if inactives() != 0 {
            return XCTFail("the swipe went to iOS: the app stopped being active \(inactives()) times")
        }
        expectContentsClosed("a fast swipe down from the header")
        print("CONTENTSCLOSE a fast swipe down from the header: \(swipes) swipes sent")
        expectSamePage(as: before, "a fast swipe down from the header")
    }

    /// The list flicked up to its top, then a fast swipe down on the list: Contents goes.
    func testAFastSwipeDownInTheListAtItsTopClosesContents() {
        let before = open()
        openContents()
        flickToTop()
        flick(dy: 220)
        expectContentsClosed("a fast swipe down in the list at its top")
        expectSamePage(as: before, "a fast swipe down in the list at its top")
    }

    /// The list a little way from its top, then one slow pull from inside it to the screen's foot: the pull scrolls the
    /// list back to its top and carries on past it, and Contents goes.
    func testAPullPastTheTopOfTheListClosesContents() {
        let before = open()
        openContents()
        flickToTop()
        // Up 80 points and held, so the list is just off its top and doesn't coast. On the folded Duo a slow drag up
        // from the list's very top now and then left it where it was (2 of 17 drags in local runs), so the drag is made
        // again until the list has moved, at most three times.
        func offTop() -> Bool { !firstRow.exists || firstRow.frame.minY < list.frame.minY - 20 }
        var drags = 0
        for _ in 0..<3 where !offTop() {
            let low = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            low.press(forDuration: 0.05, thenDragTo: low.withOffset(CGVector(dx: 0, dy: -80)), withVelocity: pull, thenHoldForDuration: 0.5)
            drags += 1
            waitForStill()
            XCTAssertTrue(contentsRows.firstMatch.exists, "a short scroll up closed Contents")
        }
        print("CONTENTSCLOSE off the top after \(drags) drags up: \(offTop())")
        XCTAssertTrue(offTop(), "the list scrolled off its top")
        let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: pull, thenHoldForDuration: 0.2)
        expectContentsClosed("a pull past the top of the list")
        expectSamePage(as: before, "a pull past the top of the list")
    }

    /// Flicks up and down through the middle of the list, the way he looks for a chapter: Contents stays up, and the
    /// close button then leaves the same page.
    func testFlickingThroughTheListKeepsContentsUp() {
        let before = open()
        openContents()
        for k in 0..<3 {
            flick(dy: -260)
            expectStillUp("flick up \(k)")
            XCTAssertFalse(firstRow.exists, "the list is still away from its top before flick down \(k)")
            flick(dy: 260)
            expectStillUp("flick down \(k)")
        }
        let close = app.buttons["contents.close"].firstMatch
        XCTAssertTrue(close.exists, "Contents' close button")
        close.tap()
        expectContentsClosed("the close button")
        expectSamePage(as: before, "flicking through Contents and closing it")
    }

    /// Every panel over the page closes one way: a Close button with an X at its top trailing corner. The review panel
    /// of 2026-11-22 found five: a filled X on Contents, a grey X on Your Page's leading side, Done on the iPad's Search
    /// and an outlined X on the Duo's. Fine-Tune, a level pushed inside Your Page, keeps its back chevron.
    /// One launch opens all three in turn: a launch for each, ended each time, met CI's starved runners' "Failed to
    /// terminate" (gatefold#363) in 11 of about 220 Contents shard runs from 25 to 30 November 2026, each costing the
    /// shard a second run.
    func testEveryPanelClosesTheSameWay() {
        continueAfterFailure = true
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldNoLatency", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldSheet", "contents"]
        app.launch()
        for (sheet, id) in [("contents", "contents.close"), ("search", "search.close"), ("appearance", "appearance.close")] {
            if sheet != "contents" {
                // The next panel from the controls, as he opens it.
                let button = app.buttons["reader.\(sheet)"]
                for _ in 0..<4 where !button.exists {
                    el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    _ = readsUntil(reads: 10) { button.exists }
                }
                XCTAssertTrue(button.exists, "the controls came up with reader.\(sheet)")
                guard button.exists else { continue }
                button.tap()
            }
            let close = app.buttons[id].firstMatch
            let up = readsUntil(reads: 300) { close.exists && close.isHittable }
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "close-\(sheet)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertTrue(up.ok, "\(sheet) has its Close button, \(id)")
            guard up.ok else { continue }
            let window = app.windows.firstMatch.frame
            let frame = close.frame
            XCTAssertEqual(close.label, "Close", "\(sheet)'s close button is named Close")
            XCTAssertGreaterThan(frame.midX, window.midX, "\(sheet)'s Close stands at the trailing side (\(frame) in \(window))")
            XCTAssertEqual(frame.width, frame.height, accuracy: 1, "\(sheet)'s Close is a round X, not a word (\(frame))")
            close.tap()
            XCTAssertTrue(readsUntil(reads: 50) { !close.exists }.ok, "\(sheet)'s Close closes it")
        }
    }
}

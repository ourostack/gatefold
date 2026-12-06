import XCTest

/// Waits on the reader judged in reads of the app and the reader's own reports, never seconds (gatefold#94, #214,
/// #122). Each read is a round trip to the app, so a starved runner makes reads slower instead of failing what landed
/// late; a fast runner gets at least the gap between reads times the reads. `HangGuard` ends a wait only on a hang, and
/// `AppGone` at the first read that finds the app no longer running.
///
/// CI's starved runners stall a cold launch or a cold page for minutes: one launch in four or five waits 30 s or more
/// for WebKit's page process (#94), and on main 91ca6ca (run 43301488929) a fresh launch with every book downloading
/// had not opened its book 120 s later (#122). A wall-time wait reads that as a failure.
@MainActor
enum ReaderReads {
    /// Reads a wait gets while the reader is on its way or its page isn't ready (`ready`): 1200, at
    /// least 0.3 s apart, as CountingPlaceholder's page-ready wait (#94). A reopen on a starved host has shown no words
    /// for over a minute: 63 s in #238's round 2 (run 43214477644), still loading after 67 s in #195's round 4 (run
    /// 43238536988), #214.
    static let coverReads = 1200
    /// Reads the words get once the reader reports its page ready: past that, an empty page is a blank page, an app
    /// defect, and fails at once instead of waiting out the cover's allowance.
    static let readyReads = 200
    /// Reads that must repeat the words unchanged: 9, so 9 gaps of at least 0.3 s, no less than the old 2.5 s.
    static let quietReads = 9
    /// Reads, at least 0.5 s apart, a book gets to be counted once its page is ready: 600, the old 300 s at its 0.5 s
    /// poll. The count runs only once the page is ready (`ReaderModel.countHeld`), so the cover's reads come first.
    static let countReads = 600
    /// Reads a turn under way may take to land: as long as the turn's own wait for its page beneath, which holds the
    /// old page while the next chapter loads for up to 1200 looks of at least 50 ms (`ReaderHostController.loadingLooks`),
    /// at a tenth of a second or more a read, and its landing after. On CI's simulator a new chapter's page process can
    /// take most of a minute to start (gatefold#94, #783, #784).
    static let turnLandReads = 1500

    private static func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// The reader says the page in view is still loading its chapter (`reader.pageLoading`).
    private static func loading(_ app: XCUIApplication) -> Bool {
        let probe = el(app, "reader.pageLoading")
        return probe.exists && (probe.value as? String) == "1"
    }

    /// The ready page in view shows a drawn picture and no words (`reader.visiblePicture`): a book's cover. Read the way
    /// the product judges a page shown (`PageShows`), so a picture in a hidden web view never counts.
    private static func picture(_ app: XCUIApplication) -> Bool {
        let probe = el(app, "reader.visiblePicture")
        return probe.exists && (probe.value as? String) == "1"
    }

    /// Stands for a picture page's content while its reads repeat: never words a page can show.
    private static let pictureShown = "\u{0}picture"

    /// The reader reports its page ready and no reopen picture covers it. A relaunch's picture can stay up after
    /// `pageReady` (`ReaderModel.showPage`), and the words probe and the count are both held while it is up, so the
    /// ready allowances start only once it is gone.
    /// The probe is looked for before its value is read: on a cold, slow runner the reader can still be coming up
    /// when a settle starts, and reading `value` on a probe that isn't there fails the test at once.
    private static func ready(_ app: XCUIApplication) -> Bool {
        let probe = el(app, "reader.pageReady")
        return probe.exists && (probe.value as? String) == "1" && !el(app, "reader.reopenPicture").exists
    }

    /// The reader's page is up (`reader.page`, there once the reader has laid out its first frame), and the reads it
    /// took, or nil after `coverReads`. Nothing reports progress before the reader is up (the book downloads, opens
    /// and parses behind the shelf), so this wait is its reads alone. `say` notes the outcome.
    static func opened(_ app: XCUIApplication, _ what: String, say: (String) -> Void,
                       file: StaticString = #filePath, line: UInt = #line) -> Int? {
        let page = el(app, "reader.page")
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: coverReads))
        for read in 1...coverReads {
            if AppGone.ended(app, what, read: read, file: file, line: line) { return nil }
            if page.exists {
                say("\(what) opened at read \(read)")
                return read
            }
            if Date() > guardEnds {
                XCTFail("hang: \(what) ran \(read) reads without the reader's page", file: file, line: line)
                return nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        say("\(what) not opened after \(coverReads) reads")
        return nil
    }

    /// The page's words once they have come and then repeated unchanged for `quietReads` reads, and the reads it took.
    /// Judged in reads and the reader's own ready report, never seconds (#94, #214). Empty words never count as
    /// settled, nor do words read before the page is ready: the words probe can report the page laid out beneath the
    /// cover (a restore's watchdog reads it, gatefold#332), which he can't see, and a reopen's place may still be put
    /// back there (gatefold#310). A ready page with no words that shows a drawn picture (a book's cover) is content: held
    /// still for `quietReads` reads it settles, with no words, and `say` says so. `say` notes why a settle failed.
    /// The reads the last settled `settle` found its ready page blank and still loading its chapter (gatefold#94).
    private(set) static var lastLoadingReads = 0

    static func settle(_ app: XCUIApplication, _ what: String, say: (String) -> Void,
                       file: StaticString = #filePath, line: UInt = #line) -> (words: String, reads: Int) {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: coverReads))
        var last = "", same = 0, readyAt: Int?, loadingReads = 0, loadingAtLastRead = false
        // A settle that fails never sets it: a count left by an earlier test must not read as this one's.
        lastLoadingReads = 0
        for read in 1...coverReads {
            if AppGone.ended(app, what, read: read, file: file, line: line) { return ("", read) }
            let now = app.readerVisibleText
            if readyAt == nil, ready(app) { readyAt = read }
            // A ready page with no words whose chapter is still loading is a slow chapter, not a blank page: it waits
            // out the cover's reads, counted again from its load's end (gatefold#94). Asked only of a blank ready page.
            loadingAtLastRead = readyAt != nil && now.isEmpty && loading(app)
            if loadingAtLastRead {
                readyAt = read
                loadingReads += 1
            }
            // A ready page with no words that shows a picture shows that: asked only of a blank ready page.
            let shown = readyAt != nil && now.isEmpty && !loadingAtLastRead && picture(app) ? pictureShown : now
            // Counted only once the page is shown, so words that held still beneath the cover need their quiet reads again.
            if shown == last, readyAt != nil { same += 1 } else { last = shown; same = 0 }
            if !shown.isEmpty, same >= quietReads {
                lastLoadingReads = loadingReads
                if loadingReads > 0 { say("\(what) settle waited \(loadingReads) reads for a loading chapter (gatefold#94)") }
                if shown == pictureShown { say("\(what) settled on a picture, no words, at read \(read)") }
                return (now, read)
            }
            if let readyAt, shown.isEmpty, read - readyAt >= readyReads {
                say("\(what) blank: the page was ready at read \(readyAt) and showed no words \(readyReads) reads later")
                XCTFail("\(what): the page was ready and showed no words for \(readyReads) reads", file: file, line: line)
                return (now, read)
            }
            if Date() > guardEnds {
                XCTFail("hang: \(what) ran \(read) reads without settled words", file: file, line: line)
                return (now, read)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        let picture = last == pictureShown
        if picture { last = "" }
        say("\(what) no settled words after \(coverReads) reads (words \(!last.isEmpty), picture \(picture), ready \(readyAt.map(String.init) ?? "never"), loading reads \(loadingReads))")
        XCTFail(last.isEmpty && loadingAtLastRead ? "\(what): the page's chapter was still loading after \(coverReads) reads (gatefold#94)"
                : picture ? "\(what): the page's picture never held still in \(coverReads) reads"
                : last.isEmpty ? "\(what): the page never showed words in \(coverReads) reads"
                               : "\(what): the words never held still in \(coverReads) reads", file: file, line: line)
        return (last, coverReads)
    }

    /// The book's page count (`reader.pageCount`), or nil: judged in reads and the reader's own ready report, never
    /// seconds (#122). Up to `coverReads` while the page isn't ready, as the count waits on it, then `countReads` once
    /// it is: a book never counted once its page is ready returns nil, and `say` says which. The caller asserts. Every
    /// read here is at least 0.5 s apart, so the cover's reads give a fast runner at least 600 s, not `settle`'s 360 s.
    static func counted(_ app: XCUIApplication, _ what: String, say: (String) -> Void,
                        file: StaticString = #filePath, line: UInt = #line) -> Int? {
        let count = el(app, "reader.pageCount")
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: coverReads + countReads))
        var readyAt: Int?
        for read in 1...(coverReads + countReads) {
            if AppGone.ended(app, what, read: read, file: file, line: line) { return nil }
            if let v = count.value as? String, let n = Int(v) {
                say("\(what) counted \(n) at read \(read), ready at read \(readyAt.map(String.init) ?? "never")")
                return n
            }
            if readyAt == nil, ready(app) { readyAt = read }
            if let readyAt, read - readyAt >= countReads {
                say("\(what) not counted: the page was ready at read \(readyAt) and had no count \(countReads) reads later")
                return nil
            }
            if readyAt == nil, read >= coverReads {
                say("\(what) not counted: the page was never ready in \(coverReads) reads")
                return nil
            }
            if Date() > guardEnds {
                XCTFail("hang: \(what) ran \(read) reads without a count", file: file, line: line)
                return nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return nil
    }

    /// The reader's reflow number now (`reader.reflow`, "N reflowing", "N placed" or "N settled"; 0 before any). Read
    /// before a switch that reflows the book, so its own reflow can be told from an older one that still reads "settled".
    static func reflowNumber(_ app: XCUIApplication) -> Int {
        let now = (el(app, "reader.reflow").value as? String) ?? ""
        return Int(now.split(separator: " ").first ?? "") ?? 0
    }

    /// Reads until a reflow newer than `before` has settled, its page laid out and shown, and the reads it took, or nil
    /// after `coverReads`. A reflow the 12 s watchdog showed unsettled still reads "reflowing" while it starts again, and
    /// its page may still be loading: a touch then lands on a page that can't move, and the words probe holds still
    /// only because nothing reports (gatefold#342). `say` notes the outcome.
    static func reflowSettled(_ app: XCUIApplication, since before: Int, _ what: String, say: (String) -> Void,
                              file: StaticString = #filePath, line: UInt = #line) -> Int? {
        let reflow = el(app, "reader.reflow")
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: coverReads))
        var now = ""
        for read in 1...coverReads {
            if AppGone.ended(app, what, read: read, file: file, line: line) { return nil }
            now = (reflow.value as? String) ?? ""
            if (Int(now.split(separator: " ").first ?? "") ?? 0) > before, now.hasSuffix("settled") {
                say("\(what): reflow \(now) at read \(read)")
                return read
            }
            if Date() > guardEnds {
                XCTFail("hang: \(what) ran \(read) reads without its reflow settling (was \(before), now \(now))", file: file, line: line)
                return nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        say("\(what): no reflow newer than \(before) settled in \(coverReads) reads (now \(now))")
        return nil
    }
}

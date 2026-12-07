import XCTest

/// The open's cover lifting, for a test that taps the page once the reader is ready. The page's first place
/// (`reader.anchorCheck` reading "ready") can be taken seconds before the cover lifts: the launch jump held it 7 s past
/// that on main run 47153574164, and a tap on the cover brings up the controls instead of reaching the page
/// (gatefold#978). Judged in reads, never seconds, as `ReaderReads`; `HangGuard` ends the wait only on a hang.
@MainActor
enum CoverLift {
    /// Reads the cover gets to lift: `ReaderReads.coverReads` (1200, at least 0.3 s apart).
    static let reads = ReaderReads.coverReads

    /// Waits until the reader reports its page ready (`reader.pageReady` reads "1") and neither the opening cover
    /// (`reader.opening`) nor a reopen picture (`reader.reopenPicture`) is up. Returns the reads it took, or nil.
    static func lifted(_ app: XCUIApplication, _ what: String, say: (String) -> Void = { print($0) },
                       file: StaticString = #filePath, line: UInt = #line) -> Int? {
        func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        let ready = el("reader.pageReady"), cover = el("reader.opening"), reopen = el("reader.reopenPicture")
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for read in 1...reads {
            if AppGone.ended(app, what, read: read, file: file, line: line) { return nil }
            if ready.exists, (ready.value as? String) == "1", !cover.exists, !reopen.exists {
                say("\(what): the opening cover lifted at read \(read)")
                return read
            }
            if Date() > guardEnds {
                XCTFail("hang: \(what) ran \(read) reads without the opening cover lifting", file: file, line: line)
                return nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
        say("\(what): the opening cover still up after \(reads) reads")
        return nil
    }
}

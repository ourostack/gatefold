import UIKit
import XCTest

/// A turn within a chapter pictures the page beneath once, for the leaf's underside, and takes no pictures only to judge
/// whether that page has settled: the page says it is ready (`waitForReadyPage`). On CI's iPad those judging pictures
/// held main a median 127 ms a turn, and every turn in which one held it 250 ms or more had a frame of 250 ms or more
/// (63 of 63, main runs 47069939603, 47122028682 and 47203244691). And no turn shows a page that wasn't ready: once
/// each turn has come to rest, the screen's copy of the page (`screenCopy`) is neither bare nor black, and its words are
/// the ones the leaf uncovered. Counts only, never words.
@MainActor
final class TurnPicturesUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    /// The numbers in a tally mark, in order ("turns 4 used 4 judging 0 ..." reads [4, 4, 0, ...]); none before the app
    /// first marks it (reading a missing element's value fails the test: run 47330320242 asked for the whole-page check
    /// before any turn).
    private func counts(_ id: String) -> [Int] {
        let mark = el(id)
        guard mark.exists else { return [] }
        return ((mark.value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    /// The quiet method's seam (`-GatefoldQuietTurns`): after one tap the reader turns by itself, so a test can sleep
    /// through the turns it times, with no input or query of its own under way.
    func testAfterOneTapTheReaderTakesItsQuietTurnsByItself() {
        let quiet = 3
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31", "-GatefoldQuietTurns", "\(quiet)",
        ]
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("QUIETTURNS \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("QUIETTURNS \($0)") }.words.isEmpty,
                       "the opened page showed words")
        el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        // Quiet: no query while the reader turns. Each turn starts 1.5 s after the last landed.
        Thread.sleep(forTimeInterval: Double(quiet + 1) * 5)
        // Then judged in reads, never seconds: a starved runner's turns take longer (gatefold#166).
        var reads = 0
        while (counts("reader.turnLandings").first ?? 0) < quiet + 1, reads < 600 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        let line = "QUIETTURNS landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "his turn and the reader's \(quiet) landed: \(line)")
        // No more after them: the count holds.
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(counts("reader.turnLandings").first ?? 0, quiet + 1, "the reader stopped after its \(quiet): \(line)")
        // The first turn after the open is no more than twice as halting as the quiet turns after it: its longest frame
        // was 499 to 1107 ms against 49 to 169 ms for theirs on CI's iPad, in four main runs in a row (47466520010,
        // 47470522905, 47484358866, 47495340665).
        let worst = el("reader.turnWorst").value as? String ?? ""
        print("QUIETTURNS longest frame of each turn, ms: \(worst)")
        let ms = worst.split(separator: " ").compactMap { Int($0) }
        XCTAssertEqual(ms.count, quiet + 1, "each turn's longest frame was measured: \(worst)")
        if let first = ms.first, let quietWorst = ms.dropFirst().max() {
            XCTAssertLessThanOrEqual(first, 2 * quietWorst,
                                     "the first turn's longest frame, \(first) ms, is at most twice the quiet turns' longest, \(quietWorst) ms")
        }
    }

    func testATurnWithinAChapterPicturesItsPageOnceAndShowsItReady() {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
            "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
        ]
        app.launch()
        XCTAssertNotNil(ReaderReads.opened(app, "the book") { print("TURNPICTURES \($0)") }, "the book opened")
        XCTAssertFalse(ReaderReads.settle(app, "the opened page") { print("TURNPICTURES \($0)") }.words.isEmpty,
                       "the opened page showed words")
        let page = el("reader.page")
        // Twenty turns, so one run's median and p90 settle a bar: four gave the same code a median of 36 ms in one run and
        // 70 ms in another (runs 47294751155 and 47314276266, gatefold#991).
        let turns = 20
        for turn in 1...turns {
            page.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            // Judged in reads, never seconds: a starved runner's queries take seconds (gatefold#166).
            var reads = 0
            while (counts("reader.turnLandings").first ?? 0) < turn, reads < 600 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                reads += 1
            }
            XCTAssertEqual(counts("reader.turnLandings").first ?? 0, turn, "turn \(turn) landed")
        }
        // turns, used, judging, fallbacks, fallback judging, redrawn (turns that took the ready answer only)
        let pictures = counts("reader.turnPictures")
        // landed, bare, black, words differ, unlike the screen
        let landings = counts("reader.turnLandings")
        let line = "TURNPICTURES pictures \(el("reader.turnPictures").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
        print(line)
        XCTContext.runActivity(named: line) { _ in }
        XCTAssertEqual(pictures.count, 6, "every turn's pictures were counted: \(line)")
        XCTAssertEqual(landings.count, 5, "every landing was checked: \(line)")
        guard pictures.count == 6, landings.count == 5 else { return }
        XCTAssertEqual(pictures[0], turns, "each turn pictured its page beneath: \(line)")
        XCTAssertEqual(pictures[2], 0, "a turn the page said was ready took no pictures only to judge it: \(line)")
        XCTAssertLessThan(pictures[3], turns, "at least one turn took the page's ready answer, so the check means something: \(line)")
        // Drawing the web view's snapshot again into a new picture held main 31 to 96 ms a turn on CI's Duo, waiting
        // for the snapshot's surface and copying every pixel (run 47294751155, gatefold#991).
        XCTAssertEqual(pictures[5], 0, "a turn kept its picture as the web view gave it, drawing it again nowhere: \(line)")
        XCTAssertEqual(landings[1], 0, "no turn came to rest on a bare page: \(line)")
        XCTAssertEqual(landings[2], 0, "no turn came to rest on a black page: \(line)")
        XCTAssertEqual(landings[3], 0, "every turn's page showed the words the leaf uncovered: \(line)")
    }

    /// A turn's picture kept as its web view gave it, not drawn again (gatefold#991), has the scale and color space of
    /// the picture drawn again on the paper, and the same colors, in a sepia and a dark theme: the leaf shows the page as
    /// it was. The app draws the copy once per theme only for this check (`-GatefoldCheckWholePage`).
    ///
    /// And the running head stays on the screen through that turn. The kept picture is only the web view's, laid on the
    /// paper where it sits; the band above it is the paper's, under the running head, which is drawn live above the
    /// leaf. The app films the turn (`GATEFOLD_FILMSTRIP_DIR`, the screen as last drawn, every other frame), and every
    /// frame has the running head's ink where it was before the turn. The frames stay with the shard's logs (`proof`).
    ///
    /// It runs on the Duo (duo-turnback), whose running head sits in the band beside the camera. On the iPad at this
    /// place the head was laid out 0 pt wide, with no ink in any frame (run 47335719782), so there it checked nothing.
    func testAKeptPictureMatchesItsCopyAndTheRunningHeadStaysThroughItsTurn() throws {
        let root = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] ?? NSTemporaryDirectory()
        for theme in ["vellum", "midnight"] {
            let films = URL(fileURLWithPath: root).appendingPathComponent("turn-filmstrip-\(theme)-\(UUID().uuidString.prefix(6))")
            app.launchEnvironment["GATEFOLD_FILMSTRIP_DIR"] = films.path
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTheme", theme, "-GatefoldCheckWholePage", "YES",
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
            ]
            app.launch()
            XCTAssertNotNil(ReaderReads.opened(app, "the book in \(theme)") { print("TURNPICTURES \($0)") }, "the book opened in \(theme)")
            _ = ReaderReads.settle(app, "the opened page in \(theme)") { print("TURNPICTURES \($0)") }
            let head = el("reader.runningHead").firstMatch
            XCTAssertTrue(head.exists, "the page shows a running head in \(theme)")
            let headFrame = head.frame
            let page = el("reader.page")
            // A turn the page's ready answer pictured is checked; a fallback's isn't, so up to three turns.
            var checkedTurn = 0
            for turn in 1...3 where (counts("reader.wholePageCheck").first ?? 0) == 0 {
                page.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
                var reads = 0
                while (counts("reader.turnLandings").first ?? 0) < turn, reads < 600 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                    reads += 1
                }
                checkedTurn = turn
            }
            // checked, scale differs, space differs, unlike
            let check = counts("reader.wholePageCheck")
            let line = "TURNPICTURES \(theme) whole page check \(counts("reader.wholePageCheck")); pictures \(counts("reader.turnPictures"))"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            XCTAssertEqual(check, [1, 0, 0, 0], "in \(theme), a turn's kept picture had its copy's scale, color space and colors: \(line)")
            try runningHeadStays(theme: theme, turn: checkedTurn, in: films, head: headFrame)
        }
    }

    /// The checked turn's frames, each with the running head's ink: at least half the ink of the frame before the leaf
    /// lifted, in the head's own box. And some of them showed the kept picture beneath the leaf.
    private func runningHeadStays(theme: String, turn: Int, in films: URL, head: CGRect) throws {
        let filmed = el("reader.turnFilmstrip")
        var reads = 0
        while counts("reader.turnFilmstrip").first ?? 0 < turn, reads < 100 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            reads += 1
        }
        // turn, frames, kept, whole
        let strip = counts("reader.turnFilmstrip")
        let said = filmed.exists ? filmed.value as? String ?? "none" : "none"
        XCTAssertEqual(strip.first, turn, "in \(theme), the checked turn was filmed: \(said)")
        guard strip.count == 4, strip[0] == turn else { return }
        XCTAssertGreaterThan(strip[2], 0, "in \(theme), the leaf turned over the kept picture in some frames: \(said)")
        let dir = films.appendingPathComponent("turn-\(turn)")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".png") }.sorted()
        XCTAssertEqual(names.count, strip[1], "in \(theme), every frame was written: \(said)")
        let inks = names.compactMap { name in Self.ink(in: dir.appendingPathComponent(name).path, box: head).map { (name, $0) } }
        XCTAssertEqual(inks.count, names.count, "in \(theme), every frame was read")
        let reference = inks.first?.1 ?? 0
        let report = "TURNHEAD \(theme) turn \(turn) head \(Int(head.minX)),\(Int(head.minY)) \(Int(head.width))x\(Int(head.height)): " +
            inks.map { "\($0.0.split(separator: "-").dropFirst().prefix(2).joined(separator: "-")) \($0.1)" }.joined(separator: ", ")
        print(report)
        XCTContext.runActivity(named: report) { _ in }
        XCTAssertGreaterThan(reference, 15, "in \(theme), the running head had ink before the turn: \(report)")
        let faint = inks.filter { $0.1 * 2 < reference }
        XCTAssertTrue(faint.isEmpty, "in \(theme), the running head showed in every frame of the turn; faint in \(faint.map(\.0)): \(report)")
    }

    /// Pixels in `box` (points; the frames are at 1x) that differ from the paper by more than 40 levels of grey, the
    /// paper read at the band's leading edge, beside the box.
    private static func ink(in path: String, box: CGRect) -> Int? {
        guard let image = UIImage(contentsOfFile: path)?.cgImage else { return nil }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let rect = box.integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !rect.isEmpty else { return 0 }
        let paper = Int(pixels[min(h - 1, Int(rect.midY)) * w + 2])
        var ink = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) where abs(Int(pixels[y * w + x]) - paper) > 40 { ink += 1 }
        }
        return ink
    }
}

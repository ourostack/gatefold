import UIKit
import XCTest

/// gatefold#991's A/B on one runner. A runner's own speed moved a turn's picture more than #991 does (a median of 17 ms
/// on one runner, 90 to 160 ms on others), so separate runs can't compare the two: this test alternates launches that
/// keep each picture as its web view gave it with launches that draw every picture again on the paper, as before
/// (`-GatefoldTurnPicturesArm`), over the same turns, in the order kept, redrawn, redrawn, kept, kept, redrawn. The
/// reader's log names each launch's arm; tools compare the arms' turn pictures and turn frames. A third arm, `quiet`,
/// keeps its pictures, and after one tap the app takes its other seven turns by itself with nothing asked of it, to size
/// what the test's own taps and reads cost a turn's frames (XCUITest resolves the page again during each tap). Not on main
/// (scripts/ci-shards.unrun): a probe places it in a shard and dispatches it.
@MainActor
final class TurnPicturesABUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func counts(_ id: String) -> [Int] {
        let mark = el(id)
        guard mark.exists else { return [] }
        return ((mark.value as? String) ?? "").split(separator: " ").compactMap { Int($0) }
    }

    func testAKeptPictureAgainstARedrawnOneOnTheSameRunner() {
        let arms = ["kept", "redrawn", "quiet", "quiet", "redrawn", "kept", "kept", "quiet", "redrawn"]
        let turns = 8
        for (launch, arm) in arms.enumerated() {
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES", "-GatefoldSignedIn", "YES",
                "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTurnPicturesArm", arm,
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31",
            ]
            app.launch()
            guard ReaderReads.opened(app, "the book, launch \(launch + 1)", say: { print("TURNAB \($0)") }) != nil else {
                XCTFail("launch \(launch + 1) (\(arm)): the book never opened")
                continue
            }
            _ = ReaderReads.settle(app, "the opened page, launch \(launch + 1)") { print("TURNAB \($0)") }
            let page = el("reader.page")
            for turn in 1...turns {
                if arm != "quiet" || turn == 1 { page.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap() }
                // The app takes the rest of its turns by itself (1.5 s after each landing): one tap, then nothing
                // asked of the app until they are done, then the reads below.
                if arm == "quiet", turn == 1 { RunLoop.current.run(until: Date().addingTimeInterval(35)) }
                var reads = 0
                while (counts("reader.turnLandings").first ?? 0) < turn, reads < 600 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                    reads += 1
                }
            }
            // turns, used, judging, fallbacks, fallback judging, redrawn; landed, bare, black, words differ, unlike
            let pictures = counts("reader.turnPictures"), landings = counts("reader.turnLandings")
            let line = "TURNAB launch \(launch + 1) arm \(arm) pictures \(el("reader.turnPictures").value as? String ?? "none"); landings \(el("reader.turnLandings").value as? String ?? "none")"
            print(line)
            XCTContext.runActivity(named: line) { _ in }
            guard pictures.count == 6, landings.count == 5 else {
                XCTFail("launch \(launch + 1) (\(arm)): its tallies were unread: \(line)")
                continue
            }
            XCTAssertEqual(landings[0], turns, "every turn landed: \(line)")
            XCTAssertEqual(Array(landings[1...3]), [0, 0, 0], "no turn came to rest bare, black or on other words: \(line)")
            XCTAssertEqual(pictures[5], arm == "redrawn" ? pictures[0] - pictures[3] : 0,
                           "the \(arm) arm drew again \(arm == "redrawn" ? "every" : "none") of its turns' pictures: \(line)")
        }
    }

    /// #991's running-head proof on the Duo, where the head is drawn (the iPad's launch showed none): TurnPicturesUITests'
    /// test of the same steps, copied here so the probe's verify run adds no ipad-undo-rest shard.
    func testTheRunningHeadStaysThroughAKeptPicturesTurnOnTheDuo() throws {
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

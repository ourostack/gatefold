import UIKit
import XCTest
import GatefoldCore

/// A jump's chapter that loads but never places its page is reloaded, and the screen is never left blank meanwhile: from
/// 1 s after the tap the veil holds with the loading sign over it until the chapter's words show. On CI's Duo
/// (run 46322979529) a Contents jump's spread never heard its script say it had loaded: Readium's spinner stopped on its
/// timeout, the spread stayed hidden at its file's start, and the page was blank from then on. Here the jump's spread
/// loses those messages on purpose (`-GatefoldLoseChapterLoad`). Judged by the screen itself: once no veil covers the
/// page, its middle band shows ink.
@MainActor
final class ChapterNeverPlacedUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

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

    /// The share of dark (ink) pixels in the middle band of the page, sampled on a grid.
    private func inkShare() -> Double {
        let page = el("reader.page").frame
        let shot = app.windows.firstMatch.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let upright = UIGraphicsImageRenderer(size: shot.size, format: format).image { _ in shot.draw(at: .zero) }
        guard let cg = upright.cgImage else { return 0 }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sx = CGFloat(w) / shot.size.width, sy = CGFloat(h) / shot.size.height
        let x0 = Int((page.minX + page.width * 0.1) * sx), x1 = Int((page.maxX - page.width * 0.1) * sx)
        let y0 = Int((page.minY + page.height * 0.25) * sy), y1 = Int((page.maxY - page.height * 0.25) * sy)
        var dark = 0, all = 0
        for y in stride(from: max(0, y0), to: min(h, y1), by: 3) {
            for x in stride(from: max(0, x0), to: min(w, x1), by: 3) {
                let i = (y * w + x) * 4
                if (Int(data[i]) * 3 + Int(data[i + 1]) * 6 + Int(data[i + 2])) / 10 < 110 { dark += 1 }
                all += 1
            }
        }
        return all == 0 ? 0 : Double(dark) / Double(all)
    }

    /// The jump loads its chapter, which loses its load messages. With no chapter kept ready: since #1142 the chapter
    /// after his (h-9, which holds XXXVII to XL) is kept loaded beside the page, so the jump landed in it at once and
    /// loaded nothing that could be lost (main run 47887912628).
    func testAJumpsChapterThatNeverPlacesIsReloadedAndShown() {
        jumpIntoAChapterThatNeverPlaced(["-GatefoldLoseChapterLoad", "YES", "-GatefoldNoChapterKeptReady", "YES"])
    }

    /// The jump lands in the chapter kept ready beside the page (#1142), whose own load lost its messages before the
    /// jump, so it never placed: the jump still ends on his place, reloaded, as a jump that loads its chapter does.
    /// Left alone, the reader replaces the whole page 3 s after the kept chapter stands still, which drops it, and a jump
    /// after that loads its chapter as usual (dispatch 47913233321); the flag keeps it broken until the jump.
    func testAJumpIntoTheKeptChapterThatNeverPlacedIsReloadedAndShown() {
        jumpIntoAChapterThatNeverPlaced(["-GatefoldLoseKeptChapterLoad", "YES"])
    }

    private func jumpIntoAChapterThatNeverPlaced(_ loses: [String]) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.52",
            // The reload's scroll view is at its file's head after it is put on the anchor, as on main's Duo (job
            // 143287943078): the swap must still show the anchor.
            "-GatefoldStandbyScrollAtHead", "YES",
        ] + loses
        app.launch()
        _ = ReaderReads.settle(app, "the opened page") { print("NEVERPLACED \($0)") }
        let opened = inkShare()
        print("NEVERPLACED the opened page's ink: \(String(format: "%.3f", opened))")
        XCTAssertGreaterThan(opened, 0.004, "the opened page shows its words")

        for _ in 0..<4 where !app.buttons["reader.contents"].exists {
            el("reader.page").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            _ = readsUntil(reads: 10) { app.buttons["reader.contents"].exists }
        }
        XCTAssertTrue(app.buttons["reader.contents"].exists, "the controls came up")
        app.buttons["reader.contents"].tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'contents.entry.'"))
        let up = readsUntil(reads: 60) { rows.firstMatch.exists }
        XCTAssertTrue(up.ok, "Contents opened\(up.hung ? " (hang guard)" : "")")
        let window = app.windows.firstMatch.frame
        // Chapters XXXVII to XL, in h-9 after the tail of XXXVI: each heading well inside its file, so a landing at the
        // file's head is a miss (main run 46568767335 showed h-9's head for XXXVII). Another file than his, at 0.52.
        let midFile = (37...40).map { rows.matching(identifier: "contents.entry.\($0)").firstMatch }
        var inView: [XCUIElement] = []
        for _ in 0..<4 {
            inView = midFile.filter { $0.exists && window.insetBy(dx: 0, dy: 120).contains($0.frame) }
            if !inView.isEmpty { break }
            let below = midFile.contains { $0.exists && $0.frame.minY > window.midY }
            // A drag across the list's middle, slow, so it scrolls by about half a screen and no row is tapped.
            let w = app.windows.firstMatch
            let from = w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.7 : 0.35))
            from.press(forDuration: 0.05, thenDragTo: w.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.35 : 0.7)))
            _ = readsUntil(reads: 5) { false }
        }
        guard let row = inView.last else { XCTFail("Chapters XXXVII to XL in view (contents.entry.37 to 40)"); return }
        print("NEVERPLACED jumping to \(row.identifier)")
        row.tap()
        let tapped = Date()

        let lost = readsUntil(reads: 150) { el("reader.chapterLoadLost").exists }
        XCTAssertTrue(lost.ok, "the jump's chapter lost its load messages\(lost.hung ? " (hang guard)" : "")")
        print("NEVERPLACED \((el("reader.chapterLoadLost").value as? String) ?? "?") lost its load messages, read \(lost.reads)")

        // From 1 s after the tap until the reload is swapped in, every read finds the loading sign, or no veil and a page
        // with words or Readium's spinner (`reader.screen`, as the app reads its page). A frozen veil or a bare page is
        // allowed no stretch longer than 1 s (main run 46568767335: bare with the controls up for 31 s).
        // One look per read (`reader.seen`): reading the page, the sign and the veil as three looks paired a bare page
        // from before the reload's swap with no sign from after it, when the page had its words (main run 46632243878,
        // "3.0 s"; its recording shows the sign, then words).
        let seenNow = el("reader.seen"), recovery = el("reader.neverPlaced")
        // A blank stretch runs from the last read that wasn't (or from 1 s after the tap) to the read that finds it.
        let allowed = tapped.addingTimeInterval(1)
        var reads = 0, bad = 0, worst = 0.0, lastFine = tapped
        while Date().timeIntervalSince(tapped) < 150 {
            if recovery.exists, (recovery.value as? String ?? "").hasPrefix("reloaded") { break }
            reads += 1
            let seen = seenNow.exists ? (seenNow.value as? String ?? "unread") : "unread"
            let fine = !LastResort.isBlank(seen: seen)
            let now = Date()
            if fine {
                lastFine = now
            } else if now > allowed {
                bad += 1
                worst = max(worst, now.timeIntervalSince(max(lastFine, allowed)))
                print("NEVERPLACED read \(reads) at \(String(format: "%.1f", now.timeIntervalSince(tapped))) s: he sees \(seen)")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        let recovered = recovery.exists ? recovery.value as? String : nil
        // The reload's page shows his place as it is swapped in, never its file's head first: main run 46632243878
        // showed the head of the file for 0.5 s, then the jump moved it to the anchor (gatefold#847).
        let reloadShownMarker = el("reader.reloadShown")
        _ = readsUntil(reads: 30) { reloadShownMarker.exists }
        let reloadShown = reloadShownMarker.exists ? reloadShownMarker.value as? String : nil
        let miss = el("reader.anchorMiss").exists ? el("reader.anchorMiss").value as? String : nil

        // The old page is gone by now (its spread was taken down for the jump's), so ink with no veil over the page
        // is the jump's chapter itself.
        var ink = 0.0
        let shown = readsUntil(reads: 300) {
            guard !el("reader.veil").exists else { return false }
            ink = inkShare()
            return ink > 0.004
        }
        print("NEVERPLACED reads \(reads), \(bad) with neither words nor the sign, longest \(String(format: "%.1f", worst)) s; anchor miss \(miss ?? "none") pages; ink \(String(format: "%.3f", ink)), read \(shown.reads); recovery: \(recovered ?? "none")")
        XCTAssertLessThanOrEqual(worst, 1.0, "the screen showed no words and no loading sign for \(String(format: "%.1f", worst)) s")
        print("NEVERPLACED the reload's page as swapped in: \(reloadShown ?? "never marked")")
        XCTAssertEqual(reloadShown, "anchor", "the reload's page was swapped in away from his place: \(reloadShown ?? "never marked")")
        XCTAssertTrue(shown.ok, "the jump's chapter showed its words; the page stayed blank (ink \(String(format: "%.3f", ink)))\(shown.hung ? " (hang guard)" : "")")
        // What he sees once the reload is in: kept with the shard's logs for the pull request's picture (a passing shard
        // uploads no result bundle, so an attachment would be lost).
        if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("never-placed-reloaded.png"))
        }
        // Named by file: a reload of another chapter (a cold launch's slow first page) doesn't stand in for this one.
        let lostFile = (el("reader.chapterLoadLost").value as? String) ?? "?"
        XCTAssertEqual(recovered, "reloaded \(lostFile)", "the jump's chapter came back by the reload")
    }
}

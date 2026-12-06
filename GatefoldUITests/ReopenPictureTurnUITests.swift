import GatefoldCore
import XCTest

/// Turning the iPad while a reopen still shows his page's picture (gatefold#970). The picture was drawn into the turned
/// screen as it was, his upright page stretched a third wider and a quarter shorter until the live page lifted it, 5 to
/// 7 s on CI (probe run 47291203680). Judged on the screen (`InkBlock`): the words' block keeps the shape it had
/// upright in every screenshot taken while the picture shows after the turn; none is blank. Judged from the screen's
/// screenshots only: copying frames inside the app during the turn held main (`drawHierarchy` waiting on the render
/// server, 1037 ms in verify run 47406945334), and a held main is what shows the stretched page. Once the live page lifts the
/// picture, it shows his words, his running head and his kept place.
@MainActor
final class ReopenPictureTurnUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Reopens judged: each must show the picture before and after the turn.
    private static let rounds = 2
    private static let attempts = 4
    /// How far the words' block may differ from its upright shape after the turn. Tighter than `InkBlock.tolerance`: a
    /// turned page reads 0.999 times its upright shape, and the stretched first frame of a cold reopen read 1.058
    /// (verify run 47510323812), inside that tolerance but a page a person sees stretched (gatefold#1018).
    private static let sameShape = 0.02
    /// Screenshots of the screen not yet turned, taken first, that are not judged.
    private static let upright = 3

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    override func tearDown() {
        app?.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    func testTheReopenPictureKeepsItsShapeWhenTheIPadTurns() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad turns")
        var judged = 0
        for attempt in 1...Self.attempts where judged < Self.rounds {
            if reopenAndTurn(attempt) { judged += 1 }
        }
        XCTAssertEqual(judged, Self.rounds, "the picture showed before and after the turn in \(Self.rounds) reopens of \(Self.attempts)")
    }

    /// One reopen turned sideways while its picture shows. False when the picture had gone before it could be judged.
    private func reopenAndTurn(_ attempt: Int) -> Bool {
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.74"]
        app.launch()
        let his = settledText(timeout: 90, quiet: 3)
        XCTAssertFalse(his.isEmpty, "attempt \(attempt): the page he leaves shows its words")
        let mid = middle(his)
        let keptHead = runningHead, keptPlace = value("reader.savedPlace")
        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        sleep(4)
        app.quit()
        // The picture stays 8 s past the page's ready, so the turn's screenshots (3 s from when the turn returns) find it
        // however soon the page is ready: on main run 47626103402 it lifted 1043 ms after the turn was asked, before the
        // first screenshot, in 3 reopens of 4 (`LaunchOptions.holdReopenPicture`).
        app.launchArguments = common + ["-GatefoldHoldReopenPicture", "8"]
        app.relaunch()

        let picture = app.descendants(matching: .any)["reader.reopenPicture"].firstMatch
        guard picture.waitForExistence(timeout: 15) else {
            print("REOPENTURN attempt \(attempt): no picture to judge")
            return false
        }
        // The reader is up over the picture, so its turn's frames are judged too. Up, not its page ready: the turn comes
        // while the page may still load beneath the picture, as a person's would (gatefold#970). `reader.number` is there
        // once the reader is, beside `reader.pageReady` in the reader's probes (ReaderScreen `probes`); `reader.pageReady`
        // is there as soon too, reading 0 until the page is ready, so its existence never meant the page was ready.
        _ = el("reader.number").waitForExistence(timeout: 15)
        let upright = Self.block(XCUIScreen.main.screenshot().image)
        guard picture.exists, let before = upright else {
            print("REOPENTURN attempt \(attempt): the picture went before it was pictured upright")
            return false
        }
        let shelfUpright = value("reader.shelfBeneath")
        let buildsUpright = value("reader.shelfBuilds")
        // Host clock, which the app's log shares, to set each screenshot beside the app's frames of the turn.
        let clock = DateFormatter()
        clock.dateFormat = "HH-mm-ss.SSS"
        let asked = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        print("REOPENTURN attempt \(attempt): turn asked at \(clock.string(from: asked)), returned at \(clock.string(from: Date()))")
        var shapes: [Double] = []
        var skipped = 0
        // The shelf's builds as the first turned screenshot is taken, before the reader saves his place on the turned
        // page and the shelf, beneath, shows it (`buildsTurned`).
        var buildsAtTurn: String?
        let start = Date()
        while Date().timeIntervalSince(start) < 3 {
            let taken = Date()
            let image = XCUIScreen.main.screenshot().image
            let shot = Self.block(image)
            guard picture.exists else { break }
            // A screen still upright: iOS has not begun turning the window, or has only just begun. Its words stand
            // upright in the screen's own pixels, as they did before the turn; a stretched page stands sideways in them
            // like any turned screen (probe runs 47520437715 and 47520470075: with main free the turn returned 283 to
            // 550 ms after it was asked, while the screen still showed the upright page).
            // Only before the first turned screenshot, and at most `upright` of them: an upright screen after a turned
            // one, or a turn that never lands, fails.
            if let raw = Self.unturned(image), InkBlock.keepsShape(raw / before, of: 1) {
                let ms = Int(taken.timeIntervalSince(start) * 1000)
                print("REOPENTURN attempt \(attempt): screenshot taken at \(clock.string(from: taken)) (\(ms) ms): the screen not yet turned")
                guard shapes.isEmpty else {
                    XCTFail("attempt \(attempt): a screenshot \(ms) ms after the turn showed the screen upright again after it had turned")
                    break
                }
                skipped += 1
                guard skipped <= Self.upright else {
                    XCTFail("attempt \(attempt): the screen had not turned in \(skipped) screenshots, \(ms) ms after the turn")
                    break
                }
                continue
            }
            // Each screenshot after the turn kept, the first for the pull request's proof (gatefold#970).
            let ms = Int(taken.timeIntervalSince(start) * 1000)
            let judged = shot.map { abs($0 / before - 1) <= Self.sameShape ? "" : "-out-of-shape" } ?? "-blank"
            let band = Self.undrawn(image) ?? 0
            print("REOPENTURN attempt \(attempt): screenshot \(shapes.count + 1) taken at \(clock.string(from: taken)) (\(ms) ms): "
                  + "block \(shot.map { String(format: "%.3f", $0 / before) } ?? "blank") times upright, \(band) columns undrawn")
            if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                let name = shapes.isEmpty ? "reopen-turn-attempt\(attempt).jpg"
                    : "reopen-turn-attempt\(attempt)-\(clock.string(from: taken))-\(ms)ms\(judged).jpg"
                try? image.jpegData(compressionQuality: 0.8)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
            }
            // The window's new room never shows black on the screen (the app's own copy of the turn's first frame
            // showed it, verify run 47346237893).
            XCTAssertLessThan(band, 20, "attempt \(attempt): a screenshot \(ms) ms after the turn showed \(band) columns of the window undrawn, black")
            guard let after = shot else {
                XCTFail("attempt \(attempt): a screenshot \(ms) ms after the turn, with the picture up, was blank")
                return true
            }
            if shapes.isEmpty { buildsAtTurn = value("reader.shelfBuilds") }
            shapes.append(after / before)
        }
        print("REOPENTURN attempt \(attempt): upright words' block \(String(format: "%.3f", before)) wide to tall; after the turn, "
              + "with the picture up, \(shapes.map { String(format: "%.3f", $0) }) times that; \(skipped) screenshots before the screen turned")
        // The shelf under his book keeps the size it had upright, so the turn draws none of its covers again: each was
        // drawn again into a new texture as the window turned, 255 ms of main in the turn's first frame (probe run
        // 47506898969), and a held main is what shows the stretched page (gatefold#1018).
        let shelfTurned = value("reader.shelfBeneath")
        print("REOPENTURN attempt \(attempt): the shelf beneath laid out at \(shelfUpright) upright, \(shelfTurned) after the turn")
        XCTAssertFalse(shelfUpright.isEmpty || shelfUpright == "-", "attempt \(attempt): the shelf beneath his book has a size")
        XCTAssertEqual(shelfTurned, shelfUpright, "attempt \(attempt): the shelf beneath his book keeps its upright size as the iPad turns")
        // Nor does the turn build the shelf again and again: the window turning re-ran everything inside the shelf's own
        // GeometryReader twice, though its size and insets were the same (probe run 47599530094), about 35 ms of main in
        // the turn's first frame (probe run 47592975586), and the root's rebuilds and the iPad camera's region moving
        // built it again (6 or 7 builds a turn in all, run 47605007317). Up to 2 remain: SwiftUI sometimes builds the shelf
        // in the turn though its == was never asked (`LibraryView: @self changed`, probe run 47616953892), and about a
        // second after the page loads the reading session's count changes the book, which builds the shelf's content
        // again beneath it (probe run 47636459388); on a starved runner the page loads before the first turned
        // screenshot. His place saved on the turned page about 4 s on builds it again too, after this count. The Cloud's
        // place fetched again unchanged no longer writes the books, which built it once more (main run 47623888326).
        let buildsTurned = buildsAtTurn ?? value("reader.shelfBuilds")
        print("REOPENTURN attempt \(attempt): the shelf's content built \(buildsUpright) times upright, \(buildsTurned) at the turn")
        if let upright = Int(buildsUpright), let turned = Int(buildsTurned) {
            XCTAssertLessThanOrEqual(turned - upright, 2, "attempt \(attempt): turning the iPad under his book builds the shelf at most twice")
        } else {
            XCTFail("attempt \(attempt): the shelf's builds read \(buildsUpright) upright and \(buildsTurned) at the turn, not counts")
        }
        guard !shapes.isEmpty else {
            print("REOPENTURN attempt \(attempt): the picture went before a screenshot after the turn")
            return false
        }
        for (n, shape) in shapes.enumerated() {
            XCTAssertLessThanOrEqual(abs(shape - 1), Self.sameShape,
                          "attempt \(attempt), screenshot \(n + 1) after the turn: the picture keeps its shape (words' block \(String(format: "%.2f", shape)) times as wide to tall as upright)")
        }
        // The live page lifts the picture onto his place.
        XCTAssertTrue(picture.waitForNonExistence(timeout: 40), "attempt \(attempt): the live page lifted the picture")
        let back = settledText(timeout: 40, quiet: 3)
        XCTAssertTrue(flat(back).contains(mid), "attempt \(attempt): after the lift the page shows his words")
        XCTAssertEqual(runningHead, keptHead, "attempt \(attempt): his running head")
        XCTAssertEqual(value("reader.savedPlace"), keptPlace, "attempt \(attempt): his kept place")
        app.terminate()
        return true
    }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func value(_ id: String) -> String { el(id).valueText(missing: "-") }
    private var visibleText: String { let e = el("reader.visibleText"); return e.exists ? (e.value as? String ?? "") : "" }
    private var runningHead: String { let e = el("reader.runningHead"); return e.exists ? e.label : "-" }
    private func flat(_ t: String) -> String { t.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    private func middle(_ t: String) -> String {
        let c = Array(flat(t))
        guard c.count > 80 else { return String(c) }
        return String(c[(c.count / 2 - 20)..<(c.count / 2 + 20)])
    }

    private func settledText(timeout: TimeInterval, quiet: TimeInterval) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var text = visibleText, still = Date()
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            let now = visibleText
            if now != text { text = now; still = Date() }
            if !text.isEmpty, Date().timeIntervalSince(still) >= quiet { return text }
        }
        return text
    }
}

extension ReopenPictureTurnUITests {
    /// The block of words in a screenshot, as the screen shows it, upright or turned, the home indicator left out
    /// (`InkBlock.ratio(points:)`); nil for none.
    /// The columns of the screenshot drawn solid black: the window's room not yet drawn (`InkBlock.solidColumns`).
    static func undrawn(_ image: UIImage) -> Int? {
        let scale = UIScreen.main.scale
        let points = CGSize(width: image.size.width * image.scale / scale, height: image.size.height * image.scale / scale)
        return InkBlock.solidColumns(points: points) { ctx, rect in
            UIGraphicsPushContext(ctx)
            image.draw(in: rect)
            UIGraphicsPopContext()
        }
    }

    /// The block of words in the screen's own pixels, the screenshot's turn left out: upright while the screen is.
    static func unturned(_ image: UIImage) -> Double? {
        guard let cg = image.cgImage, image.imageOrientation != .up else { return nil }
        return block(UIImage(cgImage: cg, scale: image.scale, orientation: .up))
    }

    static func block(_ image: UIImage) -> Double? {
        let scale = UIScreen.main.scale
        let points = CGSize(width: image.size.width * image.scale / scale, height: image.size.height * image.scale / scale)
        return InkBlock.ratio(points: points, leavingOutBottom: InkBlock.homeIndicator) { ctx, rect in
            UIGraphicsPushContext(ctx)
            image.draw(in: rect)
            UIGraphicsPopContext()
        }
    }
}

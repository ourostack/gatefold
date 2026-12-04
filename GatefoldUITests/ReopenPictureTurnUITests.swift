import GatefoldCore
import XCTest

/// Turning the iPad while a reopen still shows his page's picture (gatefold#970). The picture was drawn into the turned
/// screen as it was, his upright page stretched a third wider and a quarter shorter until the live page lifted it, 5 to
/// 7 s on CI (probe run 47291203680). Judged on the screen (`InkBlock`): the words' block keeps the shape it had
/// upright in every frame of the turn's animation, as the app copies them from the screen (`reader.reopenTurnFrames`),
/// and in every screenshot taken while the picture shows after it; none is blank. Once the live page lifts the
/// picture, it shows his words, his running head and his kept place.
@MainActor
final class ReopenPictureTurnUITests: XCTestCase {
    private var app: XCUIApplication!
    /// Reopens judged: each must show the picture before and after the turn.
    private static let rounds = 2
    private static let attempts = 4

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
        app.launchArguments = common
        if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] { app.launchEnvironment["GATEFOLD_REOPEN_TURN_SHOTS"] = dir }
        app.relaunch()

        let picture = app.descendants(matching: .any)["reader.reopenPicture"].firstMatch
        guard picture.waitForExistence(timeout: 15) else {
            print("REOPENTURN attempt \(attempt): no picture to judge")
            return false
        }
        // The reader is up over the picture, so its turn's frames are judged too.
        _ = el("reader.pageReady").waitForExistence(timeout: 15)
        let upright = Self.block(XCUIScreen.main.screenshot().image)
        guard picture.exists, let before = upright else {
            print("REOPENTURN attempt \(attempt): the picture went before it was pictured upright")
            return false
        }
        // Host clock, which the app's log shares, to set each screenshot beside the app's frames of the turn.
        let clock = DateFormatter()
        clock.dateFormat = "HH-mm-ss.SSS"
        let asked = Date()
        XCUIDevice.shared.orientation = .landscapeLeft
        print("REOPENTURN attempt \(attempt): turn asked at \(clock.string(from: asked)), returned at \(clock.string(from: Date()))")
        var shapes: [Double] = []
        let start = Date()
        while Date().timeIntervalSince(start) < 3 {
            let taken = Date()
            let image = XCUIScreen.main.screenshot().image
            let shot = Self.block(image)
            guard picture.exists else { break }
            // Each screenshot after the turn kept, the first for the pull request's proof (gatefold#970).
            let ms = Int(taken.timeIntervalSince(start) * 1000)
            let judged = shot.map { InkBlock.keepsShape($0 / before, of: 1) ? "" : "-out-of-shape" } ?? "-blank"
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
            shapes.append(after / before)
        }
        print("REOPENTURN attempt \(attempt): upright words' block \(String(format: "%.3f", before)) wide to tall; after the turn, "
              + "with the picture up, \(shapes.map { String(format: "%.3f", $0) }) times that")
        guard !shapes.isEmpty else {
            print("REOPENTURN attempt \(attempt): the picture went before a screenshot after the turn")
            return false
        }
        for (n, shape) in shapes.enumerated() {
            XCTAssertTrue(InkBlock.keepsShape(shape, of: 1),
                          "attempt \(attempt), screenshot \(n + 1) after the turn: the picture keeps its shape (words' block \(String(format: "%.2f", shape)) times as wide to tall as upright)")
        }
        // Each frame of the turn's animation, as the app copied it from the screen.
        let turnFrames = el("reader.reopenTurnFrames")
        XCTAssertTrue(turnFrames.waitForExistence(timeout: 15), "attempt \(attempt): the app judged the turn's frames")
        let frames = turnFrames.value as? String ?? ""
        print("REOPENTURN attempt \(attempt): the turn's frames: \(frames)")
        XCTAssertFalse(frames.hasPrefix("not watched"), "attempt \(attempt): the app watched the turn's frames: \(frames)")
        XCTAssertFalse(frames.hasPrefix("frames 0,"), "attempt \(attempt): the app judged at least one frame of the turn: \(frames)")
        XCTAssertTrue(frames.contains("blank 0,"), "attempt \(attempt): no frame of the turn was blank: \(frames)")
        XCTAssertTrue(frames.contains("stretched 0,"), "attempt \(attempt): no frame of the turn was stretched: \(frames)")
        // The window's room not yet drawn showed black in the app's frames (verify run 47363988586, 344 columns).
        XCTAssertTrue(frames.contains("undrawn 0,"), "attempt \(attempt): no frame of the turn showed the window's room black: \(frames)")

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
    private func value(_ id: String) -> String { let e = el(id); return e.exists ? (e.value as? String ?? "") : "-" }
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

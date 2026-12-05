import UIKit
import XCTest

/// Page numbers, the position in the book and pages left are his to show; he usually prefers them
/// off, so they start off. Turning one on never moves the words, and the choice is kept.
@MainActor
final class PageFurnitureUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private let common = [
        "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
        "-GatefoldSignedIn", "YES", "-GatefoldAllowReopen", "YES",
    ]

    private var visibleText: String { app.readerVisibleText }
    private var pageNumber: XCUIElement { app.descendants(matching: .any)["reader.pageNumber"].firstMatch }

    private func openCounted() {
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].waitForExistence(timeout: 60))
        // Counted: with the numbers off, nothing to see changes when counting ends, so wait on the probe.
        let count = app.descendants(matching: .any)["reader.pageCount"]
        let counted = NSPredicate(format: "value != nil AND value != ''")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: counted, evaluatedWith: count)], timeout: 300), .completed,
                       "the book was counted")
        let up = Date().addingTimeInterval(30)
        while visibleText.isEmpty, Date() < up { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        sleep(2)
    }

    private func showChrome() {
        app.descendants(matching: .any)["reader.page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // 30 s, not 5: this test is about the page number and his page, not how soon the controls come. On a starved
        // runner (main's run 47398537204, ipad-taps-furniture: load 140 on 3 CPUs, each query 4 s) the tap reached
        // the app 8 s after it landed, the app raised the controls, and the button wasn't seen in the 5 s after.
        XCTAssertTrue(app.buttons["reader.appearance"].waitForExistence(timeout: 30), "the controls, after a tap on the page")
    }

    func testOffByDefaultYetVoiceOverStillHearsWhereHeIs() {
        openCounted()
        XCTAssertFalse(pageNumber.exists, "no page number on a fresh install")
        showChrome()
        XCTAssertFalse(app.descendants(matching: .any)["reader.positionLine"].exists, "no position or pages left in the capsule")
        let scrubber = app.descendants(matching: .any)["reader.scrubber"]
        XCTAssertTrue(scrubber.exists)
        let said = scrubber.value as? String ?? ""
        XCTAssertTrue(said.hasPrefix("Page ") || said.hasSuffix(" percent"), "the scrubber still says where he is (\(said))")
    }

    func testTurningNumbersOnKeepsTheWordsAndIsKept() {
        openCounted()
        showChrome()
        app.buttons["reader.appearance"].tap()
        let fineTune = app.buttons["appearance.customize"]
        XCTAssertTrue(fineTune.waitForExistence(timeout: 10))
        if !fineTune.isHittable { app.descendants(matching: .any)["appearance.panel"].firstMatch.swipeUp() }
        fineTune.tap()
        let toggle = app.switches["appearance.pageNumbers"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        for _ in 0..<4 where !toggle.isHittable { app.descendants(matching: .any)["appearance.panel"].firstMatch.swipeUp() }
        XCTAssertEqual(toggle.value as? String, "0", "Page Numbers starts off")
        sleep(2)
        let before = visibleText
        XCTAssertFalse(before.isEmpty)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        XCTAssertTrue(pageNumber.waitForExistence(timeout: 10), "the number shows as soon as it's on")
        sleep(2)
        XCTAssertEqual(visibleText, before, "turning page numbers on doesn't move the words")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(pageNumber.waitForNonExistence(timeout: 10), "and goes as soon as it's off")
        sleep(2)
        XCTAssertEqual(visibleText, before, "turning them off doesn't move the words")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(pageNumber.waitForExistence(timeout: 10))

        // Kept across a relaunch: the book reopens on his page with its numbers on.
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.quit()
        app.launchArguments = common
        app.relaunch()
        XCTAssertTrue(pageNumber.waitForExistence(timeout: 120), "page numbers are still on after a relaunch")
    }

    /// The iPad on its side (a spread), as the build 17 review found it: in chapter XIX he turns two
    /// furniture toggles on in Fine-Tune, turns no page, leaves and comes back. The reopen came back in
    /// chapter X. (Run on the iPad only.)
    /// A spread's first words: its right page can still be drawing when the whole text is read.
    private func opening(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).prefix(12).joined(separator: " ")
    }

    func testOnTheIPadSpreadTwoTogglesThenAReopenKeepHisPage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "a spread in landscape is an iPad path")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].waitForExistence(timeout: 60))
        let up = Date().addingTimeInterval(60)
        while visibleText.isEmpty, Date() < up { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        sleep(3)
        let before = visibleText
        XCTAssertFalse(before.isEmpty)

        showChrome()
        app.buttons["reader.appearance"].tap()
        let fineTune = app.buttons["appearance.customize"]
        XCTAssertTrue(fineTune.waitForExistence(timeout: 10))
        if !fineTune.isHittable { app.descendants(matching: .any)["appearance.panel"].firstMatch.swipeUp() }
        fineTune.tap()
        for id in ["appearance.positionLabel", "appearance.pageNumbers"] {
            let toggle = app.switches[id].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 10), id)
            for _ in 0..<4 where !toggle.isHittable { app.descendants(matching: .any)["appearance.panel"].firstMatch.swipeUp() }
            XCTAssertEqual(toggle.value as? String, "0", "\(id) starts off")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, "1", "\(id) turned on")
        }
        sleep(2)
        XCTAssertEqual(opening(visibleText), opening(before), "the toggles don't move the words")
        let close = app.buttons["appearance.close"].exists ? app.buttons["appearance.close"] : app.buttons["appearance.back"]
        close.tap()
        if app.buttons["appearance.close"].waitForExistence(timeout: 3) { app.buttons["appearance.close"].tap() }
        sleep(2)
        XCTAssertEqual(opening(visibleText), opening(before), "closing the panel doesn't move the words")

        XCUIDevice.shared.press(.home)
        if !app.wait(for: .runningBackground, timeout: 3) {
            XCUIApplication(bundleIdentifier: "com.apple.springboard").activate()
        }
        sleep(4)
        app.quit()
        app.launchArguments = common
        app.relaunch()
        let back = Date().addingTimeInterval(60)
        while visibleText.isEmpty, Date() < back { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        sleep(4)
        XCTAssertEqual(opening(visibleText), opening(before), "the reopen is on the page he left")
    }

    /// On the iPad the chapter heads the page in the band above its words, as a printed page carries it, in portrait
    /// and on its side (where the left page carries the book's title). Main runs 47330320242 and 47335719782 found it
    /// laid out 0 pt wide at the screen's top, with no ink, and no page number either.
    func testOnTheIPadTheRunningHeadsShowInPortraitAndOnItsSide() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the iPad's page furniture")
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = common + ["-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldTheme", "daylight",
                                        "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        for (turn, heads) in [(UIDeviceOrientation.portrait, ["reader.runningHead"]),
                              (.landscapeLeft, ["reader.runningHead.book", "reader.runningHead"])] {
            XCUIDevice.shared.orientation = turn
            let ready = app.descendants(matching: .any)["reader.pageReady"]
            let up = Date().addingTimeInterval(60)
            while Date() < up, !(ready.exists && (ready.value as? String) == "1") {
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
            XCTAssertEqual(ready.value as? String, "1", "the page is ready (\(turn.rawValue))")
            sleep(3)
            let window = app.windows.firstMatch.frame
            let shot = app.screenshot()
            let a = XCTAttachment(screenshot: shot)
            a.name = "running heads, orientation \(turn.rawValue)"
            a.lifetime = .keepAlways
            add(a)
            // Into the results artifact's proof/ folder, as a green run keeps no xcresult.
            if let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"] {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                let name = turn == .portrait ? "ipad-heads-portrait" : "ipad-heads-on-its-side"
                try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
            for id in heads {
                let head = app.descendants(matching: .any)[id].firstMatch
                XCTAssertTrue(head.exists, "\(id) is there (\(turn.rawValue))")
                let f = head.frame
                let ink = ink(in: f, of: shot, window: window)
                print("FURNITUREHEAD \(id) orientation \(turn.rawValue) window \(Int(window.width))x\(Int(window.height)) "
                      + "frame \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) ink \(ink) label '\(head.label)'")
                // The frame is its words' own: "Chapter XIX" is 83 pt wide in its face here.
                XCTAssertGreaterThanOrEqual(f.width, 40, "\(id) has room for its words (\(turn.rawValue)): \(f)")
                XCTAssertTrue(window.contains(f), "\(id) is on the screen (\(turn.rawValue)): \(f)")
                XCTAssertGreaterThan(ink, 15, "\(id) is drawn (\(turn.rawValue)): \(f)")
            }
        }
    }

    /// Pixels darker than the paper (its brightest common grey) inside `rect`, in window points: the head's grey ink.
    private func ink(in rect: CGRect, of shot: XCUIScreenshot, window: CGRect) -> Int {
        guard let image = shot.image.cgImage, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return 0 }
        let scale = CGFloat(image.width) / window.width
        let perRow = image.bytesPerRow, perPixel = image.bitsPerPixel / 8
        let x0 = max(0, Int(((rect.minX - window.minX) * scale).rounded())), x1 = min(image.width, Int(((rect.maxX - window.minX) * scale).rounded()))
        let y0 = max(0, Int(((rect.minY - window.minY) * scale).rounded())), y1 = min(image.height, Int(((rect.maxY - window.minY) * scale).rounded()))
        guard x1 > x0, y1 > y0 else { return 0 }
        var dark = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let p = bytes + y * perRow + x * perPixel
                // The daylight paper is near white; the head's grey is well under it.
                if Int(p[0]) + Int(p[1]) + Int(p[2]) < 3 * 180 { dark += 1 }
            }
        }
        return dark
    }
}

import XCTest

/// Probe only, dispatched with only_tests: whether `XCUIDevice.shared.appearance` turns the simulator's system dark,
/// and how soon, at the home screen and with a book open.
@MainActor
final class AppearanceProbeUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    func testProbeTheSystemTurnsDark() throws {
        XCUIDevice.shared.appearance = .light
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        app.launchArguments = ["-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldSkipWelcome", "YES",
                               "-GatefoldSignedIn", "YES", "-GatefoldNoLatency", "YES", "-GatefoldReset", "YES", "-GatefoldDownloadAll", "YES",
                               "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.31"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["reader.page"].firstMatch.waitForExistence(timeout: 120), "the book opened")
        wait(8)
        let reading = shot("reading, light")
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 10)
        wait(2)
        let home = shot("home, light")
        let set = Date()
        XCUIDevice.shared.appearance = .dark
        say("set dark in \(Int(Date().timeIntervalSince(set) * 1000)) ms; reads back \(XCUIDevice.shared.appearance.rawValue)")
        for after in [0.5, 1, 2, 4, 8, 16] {
            RunLoop.current.run(until: set.addingTimeInterval(after))
            _ = shot("home \(after) s after dark")
        }
        app.activate()
        _ = app.wait(for: .runningForeground, timeout: 30)
        wait(2)
        _ = shot("back in the app")
        XCUIDevice.shared.appearance = .light
        wait(3)
        _ = shot("in the app, light again")
        XCUIDevice.shared.appearance = .dark
        for after in [1.0, 3, 6] {
            wait(after == 1 ? 1 : after / 2)
            _ = shot("in the app \(after) s after dark")
        }
        say("reading light \(Self.brightness(reading.image)), home light \(Self.brightness(home.image))")
    }

    private func wait(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func say(_ line: String) { print("APPEARANCEPROBE \(line)") }

    /// A screenshot kept in the results, with its median brightness printed.
    @discardableResult
    private func shot(_ name: String) -> XCUIScreenshot {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        say("\(name): brightness \(Self.brightness(shot.image))")
        return shot
    }

    private static func brightness(_ image: UIImage) -> Double {
        guard let cg = image.cgImage else { return -1 }
        let w = 32, h = 32
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return -1 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let lumas = stride(from: 0, to: px.count, by: 4).map { (0.2126 * Double(px[$0]) + 0.7152 * Double(px[$0 + 1]) + 0.0722 * Double(px[$0 + 2])) / 255 }.sorted()
        return lumas[lumas.count / 2]
    }
}

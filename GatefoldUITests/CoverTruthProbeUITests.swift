import XCTest

/// Probe only (gatefold#964): what the screen shows as the open's cover lifts onto the book's cover page, from the
/// test side (`XCUIScreen`), on the fix. The same rounds as probe/cover-truth (run 47183900296) took on main.
@MainActor
final class CoverTruthProbeUITests: XCTestCase {
    func testTheCoverPageAsTheScreenShowsIt() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let dir = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"]
        if let dir { try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        for round in 0..<6 {
            let app = XCUIApplication()
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
                "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldTheme", "vellum",
            ]
            app.launch()
            let ready = app.descendants(matching: .any)["reader.pageReady"]
            let start = Date()
            var lifted: Date?
            var shots = 0
            while Date().timeIntervalSince(start) < 90 {
                if lifted == nil {
                    if ready.exists, (ready.value as? String) == "1" { lifted = Date() } else { continue }
                }
                let at = Date()
                let shot = XCUIScreen.main.screenshot()
                let ms = Int(at.timeIntervalSince(lifted!) * 1000)
                let ink = Self.ink(shot.image)
                print("probe-shot round \(round), \(ms) ms after the lift was read: ink \(ink) of 1200 cells")
                if let dir, let jpeg = shot.image.jpegData(compressionQuality: 0.6) {
                    try? jpeg.write(to: URL(fileURLWithPath: dir).appendingPathComponent("after-r\(round)-\(ms)ms-ink\(ink).jpg"))
                }
                shots += 1
                if Date().timeIntervalSince(lifted!) > 2.5 { break }
            }
            print("probe-shot round \(round): \(shots) shots, lift read \(lifted == nil ? "never" : "yes")")
            app.terminate()
        }
    }

    /// Cells (of a 30 x 40 grey grid) that stray more than 10 from the grid's median: paper is near 0, a cover far more.
    static func ink(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return -1 }
        let w = 40, h = 30
        var buffer = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &buffer, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return -1 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let median = Int(buffer.sorted()[buffer.count / 2])
        return buffer.filter { abs(Int($0) - median) > 10 }.count
    }
}

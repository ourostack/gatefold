import XCTest

/// Probe only (gatefold#850): what the screen shows as the open's cover lifts onto the book's cover page, from the
/// test side (`XCUIScreen`, the render server's picture), to check the app's own pictures of that page against.
@MainActor
final class CoverTruthProbeUITests: XCTestCase {
    func testTheCoverPageAsTheScreenShowsIt() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        stamp.timeZone = TimeZone(identifier: "UTC")
        let fileStamp = DateFormatter()
        fileStamp.dateFormat = "HHmmss-SSS"
        fileStamp.timeZone = TimeZone(identifier: "UTC")
        // Arms, like for like in one run: decoding=sync from the document's end at the cover's own size, then without
        // sync at a quarter, once and four times the cover's pixels.
        let arms: [(sync: Bool, side: Double)] = [(true, 1.0), (false, 1.0), (false, 0.5), (false, 2.0)]
        for round in 0..<16 {
            let (sync, side) = arms[round % arms.count]
            let app = XCUIApplication()
            app.launchArguments = [
                "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
                "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES",
                "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldTheme", "vellum",
                "-GatefoldProbeCoverSide", "\(side)", "-GatefoldProbeSyncAtStart", sync ? "YES" : "NO",
            ]
            print("probe-shot round \(round): the cover is served at \(side) times its sides, sync from the document's end \(sync)")
            let proof = ProcessInfo.processInfo.environment["GATEFOLD_PROOF_SHOTS"]
            if let proof {
                try? FileManager.default.createDirectory(atPath: proof, withIntermediateDirectories: true)
                app.launchEnvironment["GATEFOLD_PROBE_SHOTS"] = proof
            }
            app.launch()
            let ready = app.descendants(matching: .any)["reader.pageReady"]
            let start = Date()
            var lifted: Date?
            var shots = 0
            var lastBare: Int?, firstInk: Int?
            while Date().timeIntervalSince(start) < 90 {
                if lifted == nil {
                    if ready.exists, (ready.value as? String) == "1" { lifted = Date() } else { continue }
                }
                let at = Date()
                let shot = XCUIScreen.main.screenshot()
                let ms = Int(at.timeIntervalSince(lifted!) * 1000)
                let ink = Self.ink(shot.image)
                if ink > 150 { if firstInk == nil { firstInk = ms } } else { lastBare = ms }
                print("probe-shot round \(round) at \(stamp.string(from: at))Z, \(ms) ms after the lift was read: ink \(ink) of 1200 cells")
                if let proof, let jpeg = shot.image.jpegData(compressionQuality: 0.5) {
                    try? jpeg.write(to: URL(fileURLWithPath: proof).appendingPathComponent("screen-r\(round)-\(sync ? "sync" : "nosync")-side\(side)-\(ms)ms-\(fileStamp.string(from: at))-ink\(ink).jpg"))
                }
                let attachment = XCTAttachment(screenshot: shot)
                attachment.name = "round\(round)-\(ms)ms"
                attachment.lifetime = .keepAlways
                add(attachment)
                shots += 1
                if Date().timeIntervalSince(lifted!) > 4 { break }
            }
            print("probe-shot round \(round) sync \(sync) side \(side) bounds: last bare shot at \(lastBare.map { "\($0) ms" } ?? "none"), first inked shot at \(firstInk.map { "\($0) ms" } ?? "none") after the lift was read")
            print("probe-shot round \(round): \(shots) shots, lift read \(lifted.map { stamp.string(from: $0) + "Z" } ?? "never")")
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

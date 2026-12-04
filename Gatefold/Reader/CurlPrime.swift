import SwiftUI
import UIKit

/// Builds the page curl's Metal pipelines before the first turn needs them, once per install, app update or OS update.
///
/// SwiftUI's renderer builds a layer effect's pipelines the first time it draws one. With the device's Metal shader
/// cache cold (a new install, an update) that build ran on main inside the first turn's commit: 146 to 162 ms of the
/// first turn's hold on CI's simulators, and up to about 800 ms on a slow runner (probe runs 46631661128, 46638093981),
/// against 4 ms once the cache held them. So once the opened page has sat still for a second, and only while the cache
/// is cold, the curl is drawn once where he can't see it, and the cache is warm for the turn.
/// - `Shader.compile(as:)` builds the function, not the pipelines (#818, probe run 46339883673).
/// - Drawn on main, it held main as the turn would have, where a touch could wait on it (#818).
enum CurlPrime {
    /// How the curl is drawn ahead of the turn. Drawn on main, hidden under the page, it held main as the turn would
    /// have, up to 116 ms in the idle seconds on CI's Duo; the canvas held it 0 ms (probe run 46776643394).
    enum Arm: String {
        /// A hidden `Canvas` that renders asynchronously: the shader drawn as a layer filter, off main.
        case canvas
        /// UI tests only: main's code before the prime. `startCurlPrime` and `endCurlPrime` return at their first
        /// line, so no task waits for the still page and nothing is stamped: the first turn builds the pipelines.
        case none
        /// Probe only: waits for the still page as `canvas` does and logs its placement and end at the same moments,
        /// but draws nothing, so main's holds in that window without the prime can be set beside those with it.
        case idle
    }

    /// UI tests only: tells the test the prime is over (done, skipped or idle) through `GATEFOLD_CURL_PRIME_DONE`.
    static func tellTheTest(_ what: String) {
        guard let path = LaunchOptions.curlPrimeDoneFile else { return }
        try? Data(what.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// Read once: launch arguments don't change in a process.
    static let arm: Arm = LaunchOptions.curlPrimeArm.flatMap(Arm.init(rawValue:)) ?? .canvas

    private static let key = "GatefoldCurlPipelinesBuiltFor"

    /// The app build and the OS: a new one of either finds the shader cache without the curl's pipelines.
    private static var stamp: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(build) / \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    /// Whether the shader cache most likely lacks the curl's pipelines: no curl has been drawn on this build and OS.
    static var isCold: Bool { UserDefaults.standard.string(forKey: key) != stamp }

    /// A curl was drawn (a turn's, or the prime's): the cache has its pipelines.
    static func noteBuilt() {
        guard isCold else { return }
        UserDefaults.standard.set(stamp, forKey: key)
    }

    /// UI tests only, with the shader cache cleared: no curl drawn yet.
    static func forget() { UserDefaults.standard.removeObject(forKey: key) }

    /// Whether this process has drawn it or decided not to.
    @MainActor static var settled = false

    /// The Metal shader cache's folder for this app.
    static var cacheFolder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: Bundle.main.bundleIdentifier ?? "bot.ouro.gatefold").appending(path: "com.apple.metal")
    }

    /// Files in the shader cache: logged before and after a prime, to show it added the pipelines.
    static func cacheFiles() -> Int {
        guard let folder = cacheFolder else { return -1 }
        return (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects.count) ?? 0
    }

    /// UI tests only: the shader cache cleared before anything draws, as after an install.
    static func clearCacheForUITest() {
        guard let folder = cacheFolder else { return }
        let files = cacheFiles()
        let removed = (try? FileManager.default.removeItem(at: folder)) != nil
        forget()
        readerLog.notice("curl prime: shader cache cleared for the test (\(files, privacy: .public) files, removed \(removed, privacy: .public))")
    }

    /// A blank page the size of the reader's, in the theme's paper: the curl's pipelines don't depend on what the page
    /// shows, so nothing is pictured for it. Made off main.
    static func paper(size: CGSize, scale: CGFloat, color: UIColor) async -> UIImage {
        await Task.detached(priority: .utility) {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                color.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
            }
        }.value
    }
}

/// The canvas arm: the curl's shader drawn by a `Canvas` that renders asynchronously, so its pipelines are built on
/// the renderer's own thread. Drawn twice, as a turn draws it: the leaf alone, and the leaf over a page beneath.
struct CurlPrimeCanvas: View {
    let page: UIImage
    let size: CGSize
    let paper: Color
    let ink: Color
    let isDark: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            canvas(beneath: false)
            canvas(beneath: true)
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func canvas(beneath: Bool) -> some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(paper))
            if beneath { ctx.draw(Image(uiImage: page), in: CGRect(origin: .zero, size: size)) }
            ctx.drawLayer { layer in
                layer.addFilter(.layerShader(CurlPrime.shader(size: size, paper: paper, ink: ink, isDark: isDark,
                                                              back: Image(uiImage: page)),
                                             maxSampleOffset: size))
                layer.draw(Image(uiImage: page), in: CGRect(origin: .zero, size: size))
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

extension CurlPrime {
    /// The curl's shader mid-turn, as `CurlOverlay` passes it.
    static func shader(size: CGSize, paper: Color, ink: Color, isDark: Bool, back: Image) -> Shader {
        ShaderLibrary.pageCurl(
            .float(size.width),
            .float4(0, 0, size.width, size.height),
            .float2(CGPoint(x: size.width, y: size.height)),
            .float2(CGPoint(x: size.width * 0.55, y: size.height * 0.8)),
            .float(max(18, size.width * 0.075)),
            .color(paper),
            .color(ink),
            .float(0),
            .float(isDark ? 1 : 0),
            .image(back),
            .float(0))
    }
}

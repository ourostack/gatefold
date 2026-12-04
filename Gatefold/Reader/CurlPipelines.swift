import Foundation

/// Whether the page curl's Metal pipelines are built on this install: SwiftUI's renderer builds a layer effect's
/// pipelines the first time it draws one and keeps them in the app's Metal shader cache
/// (`Library/Caches/<bundle id>/com.apple.metal`, its four files appended to, never added to), which a new install or
/// an update of the app or the OS leaves cold.
///
/// The curl was once drawn ahead of the first turn while the cache was cold (the curl prime, #898). With the cache
/// truly cold on CI's iPad (cleared and removed before each launch, the prime's pipelines written into it: 1164 to
/// 3516 bytes of its function list on a local simulator), the first turn was no quicker with it: its longest frame's
/// median 267 ms with the prime against 205 ms without, over 4 cold launches each (probe run 47292526514), and the
/// prime held main itself in RenderBox's shader compile. So nothing is drawn ahead; the first curl on a cold cache is
/// counted apart instead (`TurnFrames.Kind.cold`), for the devices to say what it costs.
enum CurlPipelines {
    private static let key = "GatefoldCurlPipelinesBuiltFor"

    /// The app build and the OS: a new one of either finds the shader cache without the curl's pipelines.
    private static var stamp: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(build) / \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    /// Whether the shader cache most likely lacks the curl's pipelines: no curl has been drawn on this build and OS.
    static var isCold: Bool { UserDefaults.standard.string(forKey: key) != stamp }

    /// A curl was drawn: the cache has its pipelines.
    static func noteBuilt() {
        guard isCold else { return }
        UserDefaults.standard.set(stamp, forKey: key)
    }

    /// The Metal shader cache's folder for this app.
    static var cacheFolder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: Bundle.main.bundleIdentifier ?? "bot.ouro.gatefold").appending(path: "com.apple.metal")
    }

    /// UI tests only: the shader cache cleared before anything draws, as after an install, and no curl drawn yet.
    static func clearCacheForUITest() {
        guard let folder = cacheFolder else { return }
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects.count) ?? 0
        let removed = (try? FileManager.default.removeItem(at: folder)) != nil
        UserDefaults.standard.removeObject(forKey: key)
        readerLog.notice("curl pipelines: shader cache cleared for the test (\(files, privacy: .public) files, removed \(removed, privacy: .public))")
    }
}

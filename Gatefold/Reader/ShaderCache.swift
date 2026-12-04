import Foundation

/// The app's Metal shader cache, which UI tests clear before a launch so the curl's pipelines are built again, as after
/// an install (`FirstTurnUITests`).
enum ShaderCache {
    /// The Metal shader cache's folder for this app.
    static var folder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: Bundle.main.bundleIdentifier ?? "bot.ouro.gatefold").appending(path: "com.apple.metal")
    }

    static func files() -> Int {
        guard let folder else { return -1 }
        return (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects.count) ?? 0
    }

    /// UI tests only: the shader cache cleared before anything draws, as after an install.
    static func clearForUITest() {
        guard let folder else { return }
        let files = files()
        let removed = (try? FileManager.default.removeItem(at: folder)) != nil
        readerLog.notice("shader cache: cleared for the test (\(files, privacy: .public) files, removed \(removed, privacy: .public))")
    }
}

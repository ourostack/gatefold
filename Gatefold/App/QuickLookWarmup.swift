import Foundation
import QuartzCore

/// QuickLook, loaded off the main thread once the shelf is quiet, before a book's first chapter needs it.
///
/// WebKit on iOS checks each main document that isn't `text/html` or `text/plain` against QuickLook's previewable
/// types, once in each process, and the first check in the app loads QuickLook on the main thread, inside the response
/// policy a chapter waits on before it commits (`WebPageProxy::decidePolicyForResponseShared` →
/// `PreviewConverter::supportsMIMEType`). A book's chapters go out as XHTML. With accessibility off, on CI, that load
/// held main 1.7 to 3.2 s on the first open of each launch (gatefold#1070).
enum QuickLookWarmup {
    /// The framework WebKit loads for that list (PAL's `SOFT_LINK_FRAMEWORK(QuickLook)`), by the same path.
    static let framework = "/System/Library/Frameworks/QuickLook.framework/QuickLook"

    /// How a load went: how long it took, and whether it ran on the main thread.
    struct Load: Equatable {
        var ms: Int
        var onMain: Bool
    }

    /// Whether QuickLook is loaded in this process.
    static var isLoaded: Bool {
        guard let handle = dlopen(framework, RTLD_NOW | RTLD_NOLOAD) else { return false }
        dlclose(handle)
        return true
    }

    /// Loads QuickLook off the main thread and says how long it took. It stays loaded: WebKit's own load of it, on main,
    /// then finds it there. Loaded already, it returns at once.
    static func load() async -> Load {
        await Task.detached(priority: .utility) {
            let began = CACurrentMediaTime()
            _ = dlopen(framework, RTLD_NOW)
            return Load(ms: Int(((CACurrentMediaTime() - began) * 1_000).rounded()), onMain: pthread_main_np() != 0)
        }.value
    }

    /// The launch's: once the shelf is quiet (`WebWarmup.startUnlessABookOpens`), whether or not a book is opening, as a
    /// launch into a book needs it most. Logs how long it took.
    static func startAtTheQuiet() {
        Task {
            let load = await load()
            readerLog.notice("launch: QuickLook loaded off main in \(load.ms, privacy: .public) ms (gatefold#1070)")
        }
    }
}

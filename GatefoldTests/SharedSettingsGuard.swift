import Foundation
import Testing

/// Installs `SharedSettingsGuard` as the test bundle loads, before any test runs (the target's `NSPrincipalClass`).
@objc(GatefoldTestsPrincipal)
final class GatefoldTestsPrincipal: NSObject {
    override init() {
        super.init()
        SharedSettingsGuard.install()
    }
}

/// A test that writes `UserDefaults.standard` fails (gatefold#989). Swift Testing runs suites in parallel, and
/// `.serialized` orders tests only within their own suite, so every suite shares the one store while the others run:
/// a fixture's `pageTurn = .scroll`, saved there for the book every fixture opens, sent the contents jumps of another
/// suite down scroll's path, with no beats (10 `PlaceInvariantTests` failed when `ReaderSyncTests` ran with them).
/// Each test keeps its settings in a store of its own instead (`LibraryStore.settings(for:)`).
///
/// It watches the store's change notice, posted on the thread that wrote, inside the writing test, so the issue lands
/// on that test. Writes outside any test are the host app's own (it launches as the tests' host, with its own library)
/// and are left alone, as are system keys (Apple's, UIKit's, WebKit's).
enum SharedSettingsGuard {
    /// Written only by the guard's own test, to show the guard sees a write; never reported as an issue.
    static let probeKey = "GatefoldSharedSettingsGuardProbe"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: [String: Any] = [:]
    nonisolated(unsafe) private static var isInstalled = false
    nonisolated(unsafe) private static var probes = 0

    static var installed: Bool { lock.withLock { isInstalled } }
    /// How many writes of `probeKey` the guard has seen.
    static var probesSeen: Int { lock.withLock { probes } }

    static func install() {
        let first = owned()
        let fresh = lock.withLock {
            guard !isInstalled else { return false }
            isInstalled = true
            last = first
            return true
        }
        guard fresh else { return }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard,
                                               queue: nil) { _ in changed() }
    }

    private static func changed() {
        let now = owned()
        let keys: [String] = lock.withLock {
            let moved = Set(now.keys).union(last.keys).filter { !same(now[$0], last[$0]) }.sorted()
            last = now
            if moved.contains(probeKey) { probes += 1 }
            return moved.filter { $0 != probeKey }
        }
        guard !keys.isEmpty, Test.current != nil else { return }
        Issue.record("""
            This test wrote UserDefaults.standard (\(keys.joined(separator: ", "))), which every suite shares while \
            they run in parallel: keep its settings in a store of its own (gatefold#989).
            """)
    }

    /// System keys: Apple's frameworks write these (Metal wrote its `METAL_` debug modes as a test drew a curl).
    private static let systemPrefixes = ["Apple", "NS", "com.apple.", "AK", "UI", "WebKit", "WK", "XC", "_", "PK", "MSV", "IN",
                                         "METAL_"]
    /// The app's keys that describe the process itself, which every test shares in fact: the curl's shader pipelines
    /// are in this process's Metal cache once any test has drawn a curl (`CurlPipelines.noteBuilt`).
    private static let processWide: Set<String> = ["GatefoldCurlPipelinesBuiltFor"]

    /// The app's keys in the shared store, with their values.
    private static func owned() -> [String: Any] {
        UserDefaults.standard.dictionaryRepresentation().filter { key, _ in
            !systemPrefixes.contains { key.hasPrefix($0) } && !processWide.contains(key)
        }
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): (a as AnyObject).isEqual(b as AnyObject)
        default: false
        }
    }
}

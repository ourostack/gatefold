import Foundation

/// The casts SwiftUI's animatable attributes make in the iPad's first turn of a launch, asked once off main after the
/// launch goes quiet, so the turn finds the Swift runtime's answer cached instead of searching every image's
/// conformances on main.
///
/// Each pair is a SwiftUI type the turn animates and the protocol SwiftUI asks it about, named by an lldb census at
/// `tryCastToExtendedExistential` across ten turns on CI's iPad (probe run 47610138371): `OpacityRendererEffect`,
/// `_OpacityEffect` and `ViewFrame`, each cast on main to `any AnimationFinishingDefinition<Value == …>.Type`. Both
/// are private to SwiftUI, so they are found by their mangled names; the runtime can't build the constrained
/// existential from its name, so the cast here is to the plain one (`any AnimationFinishingDefinition.Type`), which
/// asks the same conformance and fills the same cache entry.
enum TurnCastWarmup {
    static let protocolMetatype = "7SwiftUI28AnimationFinishingDefinition_pXp"
    static let types = ["7SwiftUI21OpacityRendererEffectV", "7SwiftUI14_OpacityEffectV", "7SwiftUI9ViewFrameV"]

    struct Result: Sendable {
        /// How many of `types` this SwiftUI has, and the protocol with them.
        var found: Int
        var ms: Double
    }

    /// Asks each pair once. Safe off main: the runtime's conformance cache is concurrent.
    nonisolated static func run() -> Result {
        let start = DispatchTime.now().uptimeNanoseconds
        var found = 0
        if let target = _typeByName(protocolMetatype) {
            for name in types {
                guard let source = _typeByName(name) else { continue }
                found += 1
                _ = _openExistential(target, do: ask(source))
            }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        return Result(found: found, ms: ms)
    }

    nonisolated private static func ask<T>(_ source: Any.Type) -> (T.Type) -> Bool {
        { _ in (source as Any) is T }
    }

    /// Once launch has gone quiet (`MainQuiet`), off main.
    @MainActor
    static func runWhenQuiet() async {
        if ProcessInfo.processInfo.environment["GATEFOLD_PROBE_WARM_CASTS"] == "0" { return }
        await MainQuiet.wait()
        let began = LaunchClock.sinceLaunch
        let result = await Task.detached(priority: .utility) { run() }.value
        readerLog.notice("launch: turn casts asked off main, \(result.found, privacy: .public) of \(types.count, privacy: .public) types found, in \(result.ms, privacy: .public) ms, from \(began, privacy: .public) s after launch")
    }
}

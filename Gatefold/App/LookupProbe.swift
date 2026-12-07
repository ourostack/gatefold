#if DEBUG
import Foundation
import GatefoldCore
import ReadiumShared
import SwiftUI
import UIKit

/// Probe only: how long Swift's runtime takes to answer "does this type conform?" the first time and again, for
/// types new to the process and for Search's own, written beside the frame log.
enum LookupProbe {
    struct Fresh1 {}
    struct Fresh2 { var a = 0 }
    struct Fresh3 {}
    struct FreshGeneric<T> { var t: T? }
    final class FreshClass {}
    final class FreshObject: NSObject {}
    final class FreshField: UISearchTextField {}
    struct FreshView: View { var body: some View { EmptyView() } }

    // A mutable global, so the optimizer cannot answer the casts at compile time.
    nonisolated(unsafe) static var types: [(String, Any.Type)] = [
        ("warm-up Fresh3", Fresh3.self),
        ("struct Fresh1", Fresh1.self),
        ("struct Fresh2", Fresh2.self),
        ("FreshGeneric<Int>", FreshGeneric<Int>.self),
        ("FreshGeneric<String>", FreshGeneric<String>.self),
        ("FreshGeneric<Fresh1>", FreshGeneric<Fresh1>.self),
        ("class FreshClass", FreshClass.self),
        ("NSObject FreshObject", FreshObject.self),
        ("UISearchTextField FreshField", FreshField.self),
        ("FreshView", FreshView.self),
        ("ModifiedContent<FreshView, _PaddingLayout>", ModifiedContent<FreshView, _PaddingLayout>.self),
        ("State<FreshGeneric<Fresh2>>", State<FreshGeneric<Fresh2>>.self),
        ("Binding<Fresh2>", Binding<Fresh2>.self),
        ("Locator", Locator.self),
        ("[Locator]", [Locator].self),
        ("State<[Locator]>", State<[Locator]>.self),
        ("ReaderModel", ReaderModel.self),
        ("SearchSheet", SearchSheet.self),
    ]

    @inline(never)
    static func conforms(_ type: Any.Type) -> Bool { type is any DynamicProperty.Type }

    @inline(never)
    static func hashable(_ type: Any.Type) -> Bool { type is any Hashable.Type }

    static func run() -> String {
        var lines: [String] = []
        for (name, type) in types {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let yes = conforms(type)
            let t1 = DispatchTime.now().uptimeNanoseconds
            _ = conforms(type)
            let t2 = DispatchTime.now().uptimeNanoseconds
            let hash = hashable(type)
            let t3 = DispatchTime.now().uptimeNanoseconds
            lines.append(String(format: "LOOKUP %@ | DynamicProperty %@ first %.3f ms again %.3f ms | Hashable %@ first %.3f ms",
                                name, yes ? "yes" : "no", Double(t1 - t0) / 1e6, Double(t2 - t1) / 1e6,
                                hash ? "yes" : "no", Double(t3 - t2) / 1e6))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func write() {
        guard let dir = ProcessInfo.processInfo.environment[FrameLogNames.directoryVariable] else { return }
        let text = run()
        try? Data(text.utf8).write(to: URL(fileURLWithPath: dir).appendingPathComponent("lookups.txt"), options: .atomic)
    }
}
#endif

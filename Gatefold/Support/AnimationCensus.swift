#if DEBUG
import SwiftUI
import UIKit

/// UI tests only: every Core Animation animation on a layer in the app's windows, so a test can say what still moves
/// when nothing should. XCTest waits for the app's animations to finish before each tap; one that never finishes
/// (one repeating for good, under the reader where nobody sees it) held every tap for 60 s and timed out whole shards
/// from the moment a book's pages were counted (#667's run 46221294840, #682's runs 46207990515 and 46214445306).
@MainActor
enum AnimationCensus {
    /// Page counts finished since launch, so a test can wait for the count's end before it looks.
    static var countsFinished = 0

    /// One line for each animation: the view that owns its layer and two of that view's ancestors, the animation's
    /// key, its duration and repeat count, and whether it can be seen (in its window's bounds, nothing above it
    /// hidden or clear).
    static func running() -> [String] {
        var found: [String] = []
        for scene in UIApplication.shared.connectedScenes {
            guard let windows = (scene as? UIWindowScene)?.windows else { continue }
            for window in windows where !window.isHidden {
                walk(window.layer, in: window, seen: true, into: &found)
            }
        }
        return found
    }

    private static func walk(_ layer: CALayer, in window: UIWindow, seen: Bool, into found: inout [String]) {
        let seen = seen && !layer.isHidden && layer.opacity > 0.01
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key) else { continue }
            let frame = layer.convert(layer.bounds, to: window.layer)
            let visible = seen && frame.intersects(window.bounds) && frame.width > 0 && frame.height > 0
            let repeats = animation.repeatCount == .infinity || animation.repeatDuration == .infinity
                ? "repeating" : animation.repeatCount > 0 ? "x\(animation.repeatCount)" : "once"
            found.append("\(owner(of: layer)) \(key) \(String(format: "%.2f", animation.duration)) s \(repeats) \(visible ? "seen" : "unseen")")
        }
        for sublayer in layer.sublayers ?? [] { walk(sublayer, in: window, seen: seen, into: &found) }
    }

    private static func owner(of layer: CALayer) -> String {
        var names: [String] = []
        var view = layer.delegate as? UIView
        while let v = view, names.count < 3 {
            names.append(String(describing: type(of: v)).components(separatedBy: "<").first ?? "?")
            view = v.superview
        }
        return names.isEmpty ? String(describing: type(of: layer)) : names.joined(separator: "<")
    }
}

/// UI tests only: an element whose value is the census, taken as the test reads it (`app.animations`).
struct AnimationCensusProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Marker(frame: CGRect(x: 0, y: 0, width: 1, height: 1)) }
    func updateUIView(_ uiView: UIView, context: Context) {}

    private final class Marker: UIView {
        @MainActor private static var logged = ""

        override init(frame: CGRect) {
            super.init(frame: frame)
            isAccessibilityElement = true
            accessibilityIdentifier = "app.animations"
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override var accessibilityValue: String? {
            get {
                let running = AnimationCensus.running()
                let line = "counted \(AnimationCensus.countsFinished); \(running.count) running" + (running.isEmpty ? "" : ": " + running.joined(separator: "; "))
                // Every query of the screen reads every element's value: logged only when it changes.
                if line != Self.logged { Self.logged = line; readerLog.notice("animations: \(line, privacy: .public)") }
                return String(line.prefix(4000))
            }
            set {}
        }
    }
}
#endif

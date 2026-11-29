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

    /// The app's own repeating SwiftUI animations, by name, with how many views run each now. SwiftUI draws these
    /// itself, so they are on no layer; under a full-screen cover a repeating one stops drawing but never ends, and
    /// XCTest's wait for the app's animations to end before a tap never ends either.
    static var repeating: [String: Int] = [:]

    static func note(_ name: String, running: Bool) {
        repeating[name, default: 0] += running ? 1 : -1
        if repeating[name] ?? 0 <= 0 { repeating[name] = nil }
    }

    /// One line for each animation: the view that owns its layer and two of that view's ancestors, the animation's
    /// key, its duration and repeat count, and whether it can be seen (in its window's bounds, nothing above it
    /// hidden or clear).
    static func running() -> [String] {
        var found = repeating.sorted { $0.key < $1.key }.map { "SwiftUI \($0.key) x\($0.value) repeating" }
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
            // Ended but kept on the layer (not removed on completion): it holds its last frame and moves nothing.
            let total = animation.repeatDuration > 0 ? animation.repeatDuration
                : animation.duration * Double(max(1, animation.repeatCount)) * (animation.autoreverses ? 2 : 1)
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            if !animation.isRemovedOnCompletion, animation.beginTime > 0, now > animation.beginTime + total / Double(max(animation.speed, 0.001)) {
                continue
            }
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

/// Notes a view's repeating SwiftUI animation in the census while `running` (`View.censusNote`).
struct CensusNote: ViewModifier {
    let name: String
    let running: Bool
    @State private var noted = false

    func body(content: Content) -> some View {
        content
            .onChange(of: running, initial: true) { _, now in set(now) }
            .onAppear { set(running) }
            .onDisappear { set(false) }
    }

    private func set(_ now: Bool) {
        guard LaunchOptions.animationCensus, now != noted else { return }
        noted = now
        AnimationCensus.note(name, running: now)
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

import SwiftUI

extension View {
    /// UI tests: the census lists this view's repeating animation, `name`, while `running`. Nothing in release.
    func censusNote(_ name: String, running: Bool) -> some View {
        #if DEBUG
        modifier(CensusNote(name: name, running: running))
        #else
        self
        #endif
    }
}

#if DEBUG
import SwiftUI
import UIKit

/// UI tests only: every Core Animation animation on a layer in the app's windows, and the app's own repeating SwiftUI
/// ones, so a test can say what still moves when nothing should.
@MainActor
enum AnimationCensus {
    /// Page counts finished since launch, so a test can wait for the count's end before it looks.
    static var countsFinished = 0

    /// The app's own repeating SwiftUI animations, by name, with how many views run each now (`View.censusNote`).
    /// SwiftUI draws these itself, so the layer walk below can miss them.
    static var repeating: [String: Int] = [:]

    /// What each reader view is (`tag`): a page counter, the standby page, a page warming behind the shelf, or the
    /// open book's. An animation under one says whose it is.
    private static let roles = NSMapTable<UIView, NSString>.weakToStrongObjects()

    static func tag(_ view: UIView, _ role: String) { roles.setObject(role as NSString, forKey: view) }

    static func note(_ name: String, running: Bool) {
        repeating[name, default: 0] += running ? 1 : -1
        if repeating[name] ?? 0 <= 0 { repeating[name] = nil }
    }

    /// One line for each animation: the view that owns its layer and two of that view's ancestors, the reader view it
    /// is in (`tag`), the animation's key, its duration and repeat count, whether it can be seen (in its window's
    /// bounds, nothing above it hidden or clear), and whether it moves: "paused" on a layer stopped at speed 0 (or
    /// under one), "ended" when it is over but kept on its layer, otherwise "moving".
    static func running() -> [String] {
        var found = repeating.sorted { $0.key < $1.key }.map { "SwiftUI \($0.key) x\($0.value) repeating" }
        for scene in UIApplication.shared.connectedScenes {
            guard let windows = (scene as? UIWindowScene)?.windows else { continue }
            for window in windows where !window.isHidden {
                walk(window.layer, in: window, seen: true, speed: 1, into: &found)
            }
        }
        // Those that move first: the census is cut at 4000 characters, so the cut drops still ones before moving ones.
        return found.filter { !$0.hasSuffix(" paused") && !$0.hasSuffix(" ended") }
            + found.filter { $0.hasSuffix(" paused") || $0.hasSuffix(" ended") }
    }

    private static func walk(_ layer: CALayer, in window: UIWindow, seen: Bool, speed: Float, into found: inout [String]) {
        let seen = seen && !layer.isHidden && layer.opacity > 0.01
        let speed = speed * layer.speed
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key) else { continue }
            let frame = layer.convert(layer.bounds, to: window.layer)
            let visible = seen && frame.intersects(window.bounds) && frame.width > 0 && frame.height > 0
            let repeats = animation.repeatCount == .infinity || animation.repeatDuration == .infinity
                ? "repeating" : animation.repeatCount > 0 ? "x\(animation.repeatCount)" : "once"
            let total = animation.repeatDuration > 0 ? animation.repeatDuration
                : animation.duration * Double(max(1, animation.repeatCount)) * (animation.autoreverses ? 2 : 1)
            let now = layer.convertTime(CACurrentMediaTime(), from: nil)
            let ended = !animation.isRemovedOnCompletion && animation.beginTime > 0
                && now > animation.beginTime + total / Double(max(animation.speed, 0.001))
            let moves = speed == 0 || animation.speed == 0 ? "paused" : ended ? "ended" : "moving"
            // One that never ends by its own clock (infinite duration) says where it is, to tell which view it is on.
            let place = animation.duration.isInfinite
                ? " at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))" : ""
            found.append("\(owner(of: layer))\(role(of: layer)) (\(whose(layer)))\(place) \(key) \(String(format: "%.2f", animation.duration)) s \(repeats) \(visible ? "seen" : "unseen") \(moves)")
        }
        for sublayer in layer.sublayers ?? [] { walk(sublayer, in: window, seen: seen, speed: speed, into: &found) }
    }

    /// Whose an animation is, from the nearest view above it that says: "UIKit's <control>" under a UIKit control, even
    /// one a SwiftUI view of ours puts up (a segmented Picker's UISegmentedControl, whose lens is the control's own);
    /// "Readium's" under a Readium view (its spinners); "ours" under one of our own UIKit classes or our SwiftUI views
    /// (a hosting view, so the glass a `glassEffect` of ours draws); else "UIKit's" (a window's transition, a
    /// presentation's dimming).
    private static func whose(_ layer: CALayer) -> String {
        var view = nearestView(layer)
        while let v = view {
            if v is UIControl { return "UIKit's \(String(describing: type(of: v)).components(separatedBy: "<").first ?? "?")" }
            let name = NSStringFromClass(type(of: v))
            if name.hasPrefix("Readium") { return "Readium's" }
            if name.contains("HostingView") || name.hasPrefix("Gatefold.") { return "ours" }
            view = v.superview
        }
        return "UIKit's"
    }

    /// The view a layer draws for, or the nearest one above it.
    private static func nearestView(_ layer: CALayer) -> UIView? {
        var layer: CALayer? = layer
        while let l = layer {
            if let v = l.delegate as? UIView { return v }
            layer = l.superlayer
        }
        return nil
    }

    /// " in <role>" for a layer under a tagged reader view, else nothing.
    private static func role(of layer: CALayer) -> String {
        var view = nearestView(layer)
        while let v = view {
            if let role = roles.object(forKey: v) { return " in \(role)" }
            view = v.superview
        }
        return ""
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
            // Logged every 5 s too, when it changed: a shard whose taps hang never reads the element.
            Task { @MainActor [weak self] in
                while true {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self else { return }
                    _ = self.accessibilityValue
                }
            }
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

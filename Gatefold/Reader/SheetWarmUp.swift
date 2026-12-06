import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Search's first open in a launch held the screen 520 to 903 ms on CI's iPad and its repeats 132 to 289 ms,
/// whichever sheet came first (probe run 47688605866). A profile of the first open spent 204 ms of main's own time in
/// Swift's protocol conformance lookups, which the process makes once for each of the sheet's view types, and none in
/// the repeat. So once a launch, when the reader has been left alone a while, Search is built in a window beside the
/// screen and thrown away, and his first open costs what a repeat does. Built in no window, it cost nothing and changed
/// nothing (0 to 7 ms; the first open still held 715 ms, run 47694822170). Built whole in one turn of main, it held main
/// 389 to 667 ms (run 47698968252), so it is built in parts, each in a quiet moment of its own.
///
/// Each part holds main, so it waits for quiet: the reader's page up, no finger down and none for `quiet` seconds, the
/// window's size unchanged as long, the app in front, nothing presented over the reader, and no layer in the window
/// animating. With nothing moving, a held main shows nothing. A touch that lands during a part waits for it: that is the
/// one cost a part can have, and the log says when one did and how long it waited.
@MainActor
enum SheetWarmUp {
    /// Seconds with no touch, no size change and nothing over the reader before a part may be built.
    static let quiet: TimeInterval = 1.5
    private static var searchBuilt = false

    /// Search's parts, smallest first: each is built once, so the next and Search itself find the views it shares
    /// already looked up.
    private static func searchParts(_ model: ReaderModel) -> [(name: String, view: AnyView)] {
        [
            ("its bar", AnyView(SearchFrame(field: false))),
            ("its search field", AnyView(SearchFrame(field: true))),
            ("Search", AnyView(SearchSheet(model: model))),
        ]
    }

    /// Builds Search off screen once this launch, a part at each quiet moment with `model`'s page up.
    static func warmSearch(_ model: ReaderModel) async {
        guard !searchBuilt, !LaunchOptions.noSheetWarm else { return }
        let parts = searchParts(model)
        var next = 0
        var watch: QuietWatch?
        var size = CGSize.zero
        var sizeSince = CACurrentMediaTime()
        var built: [(name: String, from: CFTimeInterval, to: CFTimeInterval)] = []
        var movingSaid = false
        while !Task.isCancelled, next < parts.count {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let host = model.host, let window = host.view.window else { continue }
            let quietWatch = watch ?? QuietWatch.install(on: window)
            watch = quietWatch
            let now = CACurrentMediaTime()
            if window.bounds.size != size {
                size = window.bounds.size
                sizeSince = now
            }
            let still = min(quietWatch.quietFor, now - sizeSince)
            guard model.pageReady, still >= quiet, UIApplication.shared.applicationState == .active,
                  readerOnTop(host, in: window), let scene = window.windowScene else { continue }
            if let moving = animating(window.layer) {
                if !movingSaid, still >= 10 {
                    movingSaid = true
                    readerLog.notice("sheet warm: waiting, \(String(format: "%.0f", still), privacy: .public) s quiet but \(moving, privacy: .public) still animating")
                }
                continue
            }
            let part = parts[next]
            let from = CACurrentMediaTime()
            build(part.view, size: size, in: scene)
            built.append((part.name, from, CACurrentMediaTime()))
            next += 1
        }
        guard next == parts.count else { return }
        searchBuilt = true
        // A touch that landed while a part held main is handed over once main is free, so look a moment later.
        try? await Task.sleep(for: .milliseconds(250))
        let ms = built.map { "\($0.name) \(Int(($0.to - $0.from) * 1000)) ms" }.joined(separator: ", ")
        let waited = built.compactMap { part in
            watch?.touchesBegan.first { $0 >= part.from && $0 < part.to }.map { Int((part.to - $0) * 1000) }
        }
        let touched = waited.isEmpty ? "no touch waited" : "a touch waited \(waited.map(String.init).joined(separator: ", ")) ms"
        readerLog.notice("sheet warm: Search built off screen in parts (\(ms, privacy: .public)), \(touched, privacy: .public)")
    }

    /// Builds `view` in a window of its own beside the screen, laid out once at `size` and taken down in the same turn
    /// of main: SwiftUI builds a hosting view's graph only in a window, and a window of its own gives it a whole
    /// controller tree without touching the reader's. Nothing is drawn: the window is gone before the frame commits.
    private static func build(_ view: some View, size: CGSize, in scene: UIWindowScene) {
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: CGPoint(x: size.width * 2, y: 0), size: size)
        window.rootViewController = UIHostingController(rootView: view)
        window.isUserInteractionEnabled = false
        window.isHidden = false
        window.layoutIfNeeded()
        window.rootViewController?.view.layoutIfNeeded()
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Whether nothing is presented over the reader: the topmost presented controller is the one it is in.
    private static func readerOnTop(_ host: UIViewController, in window: UIWindow) -> Bool {
        var top = window.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top else { return false }
        return host.view.isDescendant(of: top.view)
    }

    /// The first layer under `layer` with an animation on it, named by its view's class and the animations' keys; nil
    /// when nothing in the tree is animating.
    private static func animating(_ layer: CALayer) -> String? {
        if let keys = layer.animationKeys(), !keys.isEmpty {
            let owner = layer.delegate.map { String(describing: type(of: $0)) } ?? String(describing: type(of: layer))
            return "\(owner) (\(keys.joined(separator: ", ")))"
        }
        for sublayer in layer.sublayers ?? [] {
            if let found = animating(sublayer) { return found }
        }
        return nil
    }
}

/// Search's frame without its results: its bar, and with `field` its search field, laid out as `SearchSheet` lays them.
private struct SearchFrame: View {
    let field: Bool

    var body: some View {
        NavigationStack {
            if field {
                list.searchable(text: .constant(""), placement: .navigationBarDrawer(displayMode: .always),
                                prompt: "Words in this book")
            } else {
                list
            }
        }
    }

    private var list: some View {
        List { Text(" ") }
            .listStyle(.plain)
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) {} } }
    }
}

/// When the window last had a finger on it: a recognizer that sees every touch and never recognizes, never delays
/// one and never cancels one, so every other gesture goes on as before.
@MainActor
final class QuietWatch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var lastTouch = CACurrentMediaTime()
    private var down = 0
    /// When each of the newest touches went down, by the touch's own time: a touch that lands while main is held is
    /// handed over after, with the time it landed.
    private(set) var touchesBegan: [TimeInterval] = []

    /// Seconds since a finger last moved on the window; none while one is down.
    var quietFor: TimeInterval { down > 0 ? 0 : CACurrentMediaTime() - lastTouch }

    static func install(on window: UIWindow) -> QuietWatch {
        if let watch = window.gestureRecognizers?.lazy.compactMap({ $0 as? QuietWatch }).first { return watch }
        let watch = QuietWatch(target: nil, action: nil)
        watch.cancelsTouchesInView = false
        watch.delaysTouchesBegan = false
        watch.delaysTouchesEnded = false
        watch.delegate = watch
        window.addGestureRecognizer(watch)
        return watch
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        down += touches.count
        lastTouch = CACurrentMediaTime()
        touchesBegan = Array((touchesBegan + touches.map(\.timestamp)).suffix(8))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        lastTouch = CACurrentMediaTime()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

    private func lift(_ touches: Set<UITouch>) {
        down = max(0, down - touches.count)
        lastTouch = CACurrentMediaTime()
        if down == 0 { state = .failed }
    }

    override func reset() {
        super.reset()
        down = 0
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

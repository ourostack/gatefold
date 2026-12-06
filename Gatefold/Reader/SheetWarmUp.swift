import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Search's first open in a launch held the screen 520 to 903 ms on CI's iPad and its repeats 132 to 289 ms,
/// whichever sheet came first (probe run 47688605866). A profile of the first open spent 204 ms of main's own time in
/// Swift's protocol conformance lookups, which the process makes once for each of the sheet's view types, and none in
/// the repeat. So once a launch, when the reader has been left alone a while, Search is built once in a window beside
/// the screen and thrown away, and his first open costs what a repeat does. Built in no window, it cost nothing and
/// changed nothing (0 to 7 ms; the first open still held 715 ms, run 47694822170).
///
/// The build holds main, so it waits for quiet: the reader's page up, no finger down and none for `quiet` seconds, the
/// window's size unchanged as long, the app in front, and nothing presented over the reader. Nothing on screen moves while it runs; a
/// touch that lands in it waits for it, which is the one cost it can have (it logs how long it took).
@MainActor
enum SheetWarmUp {
    /// Seconds with no touch, no size change and nothing over the reader before the build may run.
    static let quiet: TimeInterval = 1.5
    private static var searchBuilt = false

    /// Builds Search off screen once this launch, at the first quiet moment with `model`'s page up.
    static func warmSearch(_ model: ReaderModel) async {
        guard !searchBuilt, !LaunchOptions.noSheetWarm else { return }
        var watch: QuietWatch?
        var size = CGSize.zero
        var sizeSince = CACurrentMediaTime()
        while !Task.isCancelled, !searchBuilt {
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
                  readerOnTop(host, in: window) else { continue }
            guard let scene = window.windowScene else { continue }
            searchBuilt = true
            let started = CACurrentMediaTime()
            build(SearchSheet(model: model), size: size, in: scene)
            let ms = Int((CACurrentMediaTime() - started) * 1000)
            readerLog.notice("sheet warm: Search built off screen in \(ms, privacy: .public) ms, \(String(format: "%.1f", still), privacy: .public) s after the last touch")
        }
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
}

/// When the window last had a finger on it: a recognizer that sees every touch and never recognizes, never delays
/// one and never cancels one, so every other gesture goes on as before.
@MainActor
final class QuietWatch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var lastTouch = CACurrentMediaTime()
    private var down = 0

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

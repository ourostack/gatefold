import SwiftUI
import UIKit

/// Draws the page curl once per process, in the app's first frame, beneath everything.
///
/// SwiftUI's renderer builds a layer effect's Metal pipelines the first time it draws one, on the main thread inside
/// that frame's commit, and keeps them for the life of the process. Undrawn, the first turn of every launch built them
/// in its first frames: a profile on CI's iPad held main 2.2 s, about 770 ms of it in
/// `RB::Device::render_pipeline_state`, and the turns after it built none.
/// - `Shader.compile(as:)` builds the function, not those pipelines (probe run 46339883673).
/// - A 2x2 stand-in drawn alone built some of them, not all (probe run 46346464495). So the curl is drawn as a turn
///   draws it: a page-sized picture, once as the leaf alone and once over a page beneath, both in the same frame.
/// - Drawn in the reader instead, it held main where a touch could wait on it: after the page came up, about 440 ms
///   on CI's iPad (probe run 46434313548), and in a book opened behind the shelf, while the shelf took his touches.
///
/// The first frame is the one iOS holds the launch screen for, so nothing can be touched while it draws, and the
/// shelf, the welcome or his reopened page lies over it. It calls `done` a few frames after it reached the window,
/// and its owner takes it away then. With Reduce Motion on every turn fades, so there is nothing to draw.
struct CurlPrimer: UIViewRepresentable {
    let size: CGSize
    /// Called once the curls have been on screen for `frames` frames, or at once if there's nothing to draw.
    let done: @MainActor () -> Void

    /// Whether this process has drawn it: it draws once, whatever the root view does later.
    @MainActor static var drawn = false
    /// Frames the curls stay after reaching the window: their own commit, with room to spare.
    static let frames = 3

    /// Whether this launch should draw it at all.
    @MainActor static var wanted: Bool { !drawn && !UIAccessibility.isReduceMotionEnabled }

    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        holder.isUserInteractionEnabled = false
        holder.accessibilityElementsHidden = true
        Self.place(in: holder, size: size, done: done)
        return holder
    }

    /// A first layout can come with no size; the curls go in with the first update that has one.
    func updateUIView(_ holder: UIView, context: Context) {
        Self.place(in: holder, size: size, done: done)
    }

    /// Whether the launch's primer may draw. (Not yet decided: always.)
    @MainActor static var mayDrawUnderTheShelf: Bool { true }

    /// A turn has begun. (Not yet heard.)
    @MainActor static func turnBegan() {}

    /// Puts the curls in `holder` at `size` unless this process has drawn them, or there is no size yet. (`may` is not
    /// yet heard.)
    @MainActor static func place(in holder: UIView, size: CGSize, may: Bool = true, done: @escaping @MainActor () -> Void) {
        guard holder.subviews.isEmpty, let view = view(size: size, done: done) else { return }
        holder.addSubview(view)
    }

    /// The two curls at `size`, the leaf alone and the leaf over a page beneath, or nil once this process has drawn
    /// them (or with no size yet, which doesn't count as drawn).
    @MainActor static func view(size: CGSize, done: @escaping @MainActor () -> Void = {}) -> UIView? {
        guard !drawn, size.width >= 1, size.height >= 1 else { return nil }
        drawn = true
        return PrimerView(size: size, done: done)
    }

    private final class PrimerView: UIView {
        private var hosts: [UIHostingController<CurlOverlay>] = []
        private var done: (@MainActor () -> Void)?
        private var link: CADisplayLink?
        private var ticks = 0

        init(size: CGSize, done: @escaping @MainActor () -> Void) {
            self.done = done
            super.init(frame: CGRect(origin: .zero, size: size))
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            let format = UIGraphicsImageRendererFormat.preferred()
            format.opaque = true
            let paper = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                UIColor.white.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
            }
            for beneath in [false, true] {
                // A turn at rest: the corner where the finger is, so the leaf lies flat.
                let model = CurlModel()
                model.size = size
                model.style = .curl
                model.top = paper
                model.beneath = beneath ? paper : nil
                model.corner = CGPoint(x: size.width, y: size.height)
                model.finger = model.corner
                model.isActive = true
                let host = UIHostingController(rootView: CurlOverlay(model: model))
                host.view.backgroundColor = .clear
                host.view.frame = bounds
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                host.view.isUserInteractionEnabled = false
                host.sizingOptions = []
                host.safeAreaRegions = []
                addSubview(host.view)
                hosts.append(host)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, link == nil, done != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick() {
            ticks += 1
            guard ticks >= CurlPrimer.frames else { return }
            link?.invalidate()
            link = nil
            let done = self.done
            self.done = nil
            done?()
        }
    }
}

/// The primer, taken away once it says it has been drawn, or after 5 s in case it never had a size to draw at. (`may`
/// is not yet heard.)
struct CurlPrimerLayer: View {
    let may: Bool
    @State private var on = CurlPrimer.wanted

    var body: some View {
        if on {
            GeometryReader { CurlPrimer(size: $0.size) { on = false } }
                .task {
                    try? await Task.sleep(for: .seconds(5))
                    on = false
                }
        }
    }
}

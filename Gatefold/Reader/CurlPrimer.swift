import GatefoldCore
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
/// - It never starts once the shelf can be touched (`mayDrawUnderTheShelf`, read as it draws). One already drawing
///   finishes its few frames: its build is in its first commit, under the first frame. Books open behind the shelf
///   (`WarmPage`) have no primer. A launch that missed it (no size in time, or a new size before it had been drawn)
///   leaves it to the next book opened whose cover is still up (`mayDrawInReader`), under that reader's own paper. A
///   book already up behind the shelf has lifted its cover, so it builds the curl at its first turn.
/// - A curl turn that begins while it draws takes it away (`turnBegan`): the turn builds the curl itself.
struct CurlPrimer: UIViewRepresentable {
    let size: CGSize
    /// Whether it may draw now (`CurlPrimerLayer`).
    var may: @MainActor () -> Bool = { true }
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
        Self.place(in: holder, size: size, may: may, done: done)
        return holder
    }

    /// A first layout can come with no size; the curls go in with the first update that has one.
    func updateUIView(_ holder: UIView, context: Context) {
        Self.place(in: holder, size: size, may: may, done: done)
    }

    /// The one drawing now, if any, so a turn can take it away.
    @MainActor private static weak var live: PrimerView?

    /// Whether the launch's primer may draw: only under the app's first frame. Once that frame is up the shelf can be
    /// touched, and the curl's first build would hold it; a reader opened later draws it under its own paper.
    @MainActor static var mayDrawUnderTheShelf: Bool { !LaunchClock.firstFrameShown }

    /// Whether an opened reader may draw it: only while its cover is up, so the page can't be touched yet, and only
    /// when its turns are curls (a slide, a scroll or a fade builds none).
    @MainActor static func mayDrawInReader(style: PageTurnStyle, coverLifted: Bool) -> Bool { style == .curl && !coverLifted }

    /// A turn has begun in `style`. Only a curl builds the curl; any other leaves the primer be.
    @MainActor static func turnBegan(style: PageTurnStyle) {
        guard style == .curl else { return }
        turnBegan()
    }

    /// A curl turn has begun, and builds the curl itself: a primer still drawing is taken away at once (two curls'
    /// first builds would hold the turn's frames), and none is drawn after it.
    @MainActor static func turnBegan() {
        drawn = true
        guard let primer = live else { return }
        readerLog.notice("curl primer: taken away by a turn before it had been drawn")
        primer.finish()
    }

    /// Puts the curls in `holder` at `size` unless this process has drawn them, or there is no size yet.
    /// A new size before they have been drawn (a rotation, or a fold opened) takes them away; they are drawn again at
    /// the new size if `may`, and otherwise left for the next reader to draw, and `done` is called so the owner takes
    /// its layer away. Nothing is drawn where `may` is false. `may` is read here, as it draws: the owner's view isn't
    /// built again when the gate closes.
    @MainActor static func place(in holder: UIView, size: CGSize, may gate: @MainActor () -> Bool = { true },
                                 done: @escaping @MainActor () -> Void) {
        let may = gate()
        if let primer = holder.subviews.first as? PrimerView {
            guard primer.isDrawing, primer.bounds.size != size else { return }
            readerLog.notice("curl primer: a new size before it had been drawn; \(may ? "drawn again at it" : "left for the reader", privacy: .public)")
            primer.cancel()
            primer.removeFromSuperview()
            drawn = false
            guard may else { return done() }
        }
        guard holder.subviews.isEmpty, may, let view = view(size: size, done: done) else { return }
        holder.addSubview(view)
    }

    /// The two curls at `size`, the leaf alone and the leaf over a page beneath, or nil once this process has drawn
    /// them (or with no size yet, which doesn't count as drawn).
    @MainActor static func view(size: CGSize, done: @escaping @MainActor () -> Void = {}) -> UIView? {
        guard !drawn, size.width >= 1, size.height >= 1 else { return nil }
        drawn = true
        let primer = PrimerView(size: size, done: done)
        live = primer
        return primer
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

        /// Until it has been in a window for its frames, or been taken away.
        var isDrawing: Bool { done != nil }

        /// Takes the curls away without saying it has been drawn: it is to be drawn again.
        func cancel() {
            link?.invalidate()
            link = nil
            done = nil
            for host in hosts { host.view.removeFromSuperview() }
            hosts = []
        }

        /// Takes the curls away and says it is done: nothing more is to be drawn.
        func finish() {
            let done = self.done
            cancel()
            done?()
        }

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

/// The primer, where it is wanted and unseen (under the shelf's first frame, or a reader's paper), taken away once it
/// says it has been drawn, or after 5 s in case it never had a size to draw at.
struct CurlPrimerLayer: View {
    /// Whether it may draw now, read as it draws: never behind a shelf that can be touched, or over a reader's page.
    let may: @MainActor () -> Bool
    @State private var on = CurlPrimer.wanted

    var body: some View {
        if on {
            GeometryReader { CurlPrimer(size: $0.size, may: may) { on = false } }
                .task {
                    try? await Task.sleep(for: .seconds(5))
                    on = false
                }
        }
    }
}

import QuartzCore
import SwiftUI
import UIKit

/// RenderBox's Metal pipelines, built once after the shelf's first frame, so the first page turn doesn't build them on
/// main (gatefold#1047). SwiftUI draws the page curl through RenderBox, which builds a pipeline the first time it draws
/// a kind of thing in a process. While every shelf cover was a `drawingGroup`, the shelf's own first draw built them.
/// Since covers became compositing groups (#1042, for the iPad's turn under a reopened book), nothing drew through
/// RenderBox before the curl, and the first turn built them on main: 488 to 848 ms of Metal compiling in its longest
/// frame on CI's iPad and Duo, none with drawing groups (probe run 47548677808, 3 cold launches each way on one
/// runner). Here one tiny cover, drawn as a drawing group, builds them once the shelf is up: after its first frame, so
/// the shelf comes up no later, and then it leaves. On a device the shader cache keeps what was built, so only the
/// first turn after an install or update would pay without it (inference: UI tests clear that cache before each
/// launch, `ShaderCache`).
///
/// Goes away when the curl is drawn with Metal of its own (gatefold#1048): nothing on the turn then draws through
/// RenderBox.
struct PipelineWarmup: View {
    /// Once per process: the pipelines stay built.
    @MainActor private static var drawn = false

    @State private var showing = false

    var body: some View {
        ZStack {
            if showing { Self.drawing }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard !Self.drawn, !LaunchOptions.noPipelineWarmup else { return }
            Self.drawn = true
            // The shelf's first frame, committed and on screen.
            let before = await NextFrame.wait()
            showing = true
            // The frame that drew it, then one more: its pipelines are built in the first commit after it shows.
            let drew = await NextFrame.wait()
            let after = await NextFrame.wait()
            showing = false
            let held = Int(((max(drew - before, after - drew)) * 1_000).rounded())
            readerLog.notice("launch: RenderBox's pipelines built after the shelf's first frame, main held \(held, privacy: .public) ms (gatefold#1047)")
        }
    }

    /// A cover as the shelf drew one in a drawing group: a picture filled into its shape, with the spine's gradient
    /// over it. One picture as a page's is made (`ReaderHostController.screenCopy`), one as a cover's JPEG decodes.
    private static var drawing: some View {
        ZStack {
            Image(uiImage: board(range: nil)).resizable().scaledToFill()
            Image(uiImage: board(range: .standard)).resizable().scaledToFill().opacity(0.5)
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.18), location: 0),
                    .init(color: .black.opacity(0.06), location: 0.7),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .frame(width: 8, height: 12)
        .clipShape(CoverShape())
        .drawingGroup()
        // Drawn, though not to be seen: a layer at no opacity isn't drawn at all.
        .opacity(0.02)
    }

    /// A few points of paper, in the screen's own range (as a page's picture) or in the standard range.
    @MainActor private static func board(range: UIGraphicsImageRendererFormat.Range?) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        if let range { format.preferredRange = range }
        return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 6), format: format).image { context in
            UIColor(Color.paper).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 6))
        }
    }
}

/// The next frame of the display, once: when it comes, every commit before it has been drawn.
@MainActor
final class NextFrame: NSObject {
    private var link: CADisplayLink?
    private var arrived: CheckedContinuation<CFTimeInterval, Never>?

    /// Waits for the display's next frame, and says when it came (`CACurrentMediaTime`).
    static func wait() async -> CFTimeInterval {
        let waiter = NextFrame()
        return await withCheckedContinuation { continuation in
            waiter.arrived = continuation
            // The display link keeps its target until it is invalidated.
            let link = CADisplayLink(target: waiter, selector: #selector(frame(_:)))
            link.add(to: .main, forMode: .common)
            waiter.link = link
        }
    }

    @objc private func frame(_ link: CADisplayLink) {
        link.invalidate()
        self.link = nil
        arrived?.resume(returning: CACurrentMediaTime())
        arrived = nil
    }
}

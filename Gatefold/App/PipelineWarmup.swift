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
            guard !Self.drawn else { return }
            Self.drawn = true
            // Off (UI tests only): the same window is timed with nothing drawn, the shelf's own work in it.
            let draws = !LaunchOptions.noPipelineWarmup
            // The shelf's first frame, committed and on screen.
            let before = await NextFrame.wait()
            let turns = MainTurns()
            let interval = launchSignposts.beginInterval("Pipeline warm-up")
            if draws { showing = true }
            // The frame that drew it, then one more: its pipelines are built in the first commit after it shows.
            let drew = await NextFrame.wait()
            let after = await NextFrame.wait()
            showing = false
            launchSignposts.endInterval("Pipeline warm-up", interval)
            let longest = turns.stop()
            let apart = Int(((max(drew - before, after - drew)) * 1_000).rounded())
            readerLog.notice("launch: \(draws ? "RenderBox's pipelines built" : "no pipeline warm-up (off)", privacy: .public) after the shelf's first frame: main's longest turn \(longest.wall, privacy: .public) ms (main's CPU \(longest.cpu, privacy: .public) ms), frames \(apart, privacy: .public) ms apart (gatefold#1047)")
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

/// Main's turns of its run loop from now until `stop`, each from its wake to its next wait, Core Animation's commit
/// included: that is where RenderBox builds a pipeline, in `-[RBLayer display]`. The longest, in wall time and in
/// main's CPU time (which a CPU-short machine doesn't stretch).
@MainActor
final class MainTurns {
    private final class Longest {
        var woke = CACurrentMediaTime(), cpu = MainTurns.threadCPU()
        var wall = 0.0, used = 0.0
    }

    /// This thread's CPU time so far, in seconds (`OwnLaunchWork.threadCPU`, read from the run loop's observer).
    private nonisolated static func threadCPU() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
    }

    private let longest = Longest()
    private var observer: CFRunLoopObserver?

    init() {
        let longest = longest
        // After Core Animation's commit, whose observer's order is 2_000_000, so a turn's commit is in it.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                          true, 3_000_000) { _, activity in
            let now = CACurrentMediaTime(), cpu = MainTurns.threadCPU()
            if activity == .afterWaiting {
                longest.woke = now
                longest.cpu = cpu
            } else {
                longest.wall = max(longest.wall, now - longest.woke)
                longest.used = max(longest.used, cpu - longest.cpu)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    /// Stops timing: the longest turn, wall and CPU, in ms.
    func stop() -> (wall: Int, cpu: Int) {
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
        return (Int((longest.wall * 1_000).rounded()), Int((longest.used * 1_000).rounded()))
    }
}

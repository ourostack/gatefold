import GatefoldCore
import ReadiumShared
import SwiftUI
import UIKit
import WebKit

/// The page as the reader left it, kept so that coming back to Gatefold after iOS has ended it opens
/// straight onto his page, as a printed book left open would be: the picture is up from the first
/// frame, and the live page takes its place, pixel for pixel the same, once it has laid out.
///
/// One picture per book and window size (so per posture: the folded Duo, the spread, the iPad either
/// way up), taken as the app goes to the background, in the Caches folder.
@MainActor
enum ReopenSnapshot {
    struct Meta: Codable, Equatable {
        var book: String
        var width: Double
        var height: Double
        var theme: String
        var savedAt: Date
        /// The page's frame when pictured (x, y, width, height): the live page matches it only if it
        /// lays out the same way.
        var page: [Double]?
        /// The reading view's frame (x, y, width, height): the leaf a turn asked of the picture lifts.
        var navigator: [Double]?
        /// 2 for a spread.
        var columns: Int?
        /// The place the library held for the book when pictured (its Readium locator JSON).
        var place: String?

        var navigatorFrame: CGRect? { navigator.flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil } }
        var pageFrame: CGRect? { page.flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil } }
    }

    /// A picture that fits this launch.
    struct Picture {
        let image: UIImage
        let meta: Meta
        /// Made from a picture taken in another paper or window (recoloured, or its page set into this
        /// window): his page, but not pixel for pixel the live one, which fades in over it.
        var adapted = false
    }

    private static var directory: URL {
        URL.cachesDirectory.appending(path: "Reopen", directoryHint: .isDirectory)
    }

    private static func name(book: String, size: CGSize) -> String {
        let safe = book.map { $0.isLetter || $0.isNumber || $0 == "-" ? String($0) : "_" }.joined()
        return "\(safe)-\(Int(size.width.rounded()))x\(Int(size.height.rounded()))"
    }

    private static func read(_ base: URL, book: String) -> Picture? {
        guard let data = try? Data(contentsOf: base.appendingPathExtension("json")),
              let meta = try? JSONDecoder().decode(Meta.self, from: data), meta.book == book,
              let file = UIImage(contentsOfFile: base.appendingPathExtension("png").path), let cg = file.cgImage, meta.width > 0 else { return nil }
        // Read from disk a picture has scale 1; it was drawn at the screen's scale.
        return Picture(image: UIImage(cgImage: cg, scale: CGFloat(cg.width) / meta.width, orientation: .up), meta: meta)
    }

    /// The saved picture of `book` for a window of `size` in `theme`. Taken in another paper (the
    /// system turned dark) it is recoloured; taken in a window of another size (the iPad turned, the
    /// Duo opened or closed) its page is set into this one. Only the cover is left when there is none.
    ///
    /// `place` is the place the library holds for the book now: a picture kept at another place is of
    /// an earlier page (the last leave ended before its picture was kept) and is not shown.
    static func load(book: String, size: CGSize, theme: ReaderTheme, place: String? = nil) -> Picture? {
        let began = Date()
        var exact = read(directory.appending(path: name(book: book, size: size)), book: book)
        if let kept = exact, !samePlace(kept.meta.place, place) { exact = nil }
        if let exact, exact.meta.theme == theme.rawValue { return exact }
        // Leaving keeps one picture per book (`take` empties the others), so any other is his page.
        let found = exact ?? otherSize(book: book, size: size).flatMap { samePlace($0.meta.place, place) ? $0 : nil }
        guard let found, let from = ReaderTheme(rawValue: found.meta.theme) else {
            if place != nil { readerLog.notice("reopen: no picture of the page he left (none kept, or one of an earlier page)") }
            return nil
        }
        let sameSize = abs(found.meta.width - size.width) < 1 && abs(found.meta.height - size.height) < 1
        guard let image = adapt(found, to: size, sameSize: sameSize, from: from, to: theme) else { return nil }
        readerLog.notice("reopen: picture adapted from \(Int(found.meta.width), privacy: .public)x\(Int(found.meta.height), privacy: .public) \(from.rawValue, privacy: .public) to \(Int(size.width), privacy: .public)x\(Int(size.height), privacy: .public) \(theme.rawValue, privacy: .public) in \(Date().timeIntervalSince(began), privacy: .public) s")
        var meta = found.meta
        meta.theme = theme.rawValue
        if !sameSize { meta.width = size.width; meta.height = size.height; meta.page = nil; meta.navigator = nil; meta.columns = nil }
        return Picture(image: image, meta: meta, adapted: true)
    }

    /// `picture`, as kept at launch, in a window of `size`: the iPad turned while it still shows. Its image stays his
    /// page as pictured, which the view shows at its own shape in any frame (`ReopenPictureView`), with no leaf to lift
    /// and the live page faded in over it. Not redrawn for the new window: the new image showed at once while its frame
    /// still moved from the upright window's, his page squeezed to 0.56 of its width for a frame of the turn (verify
    /// run 47346237893). `picture` itself when the window is its size again.
    static func refit(_ picture: Picture, to size: CGSize) -> Picture {
        let sameSize = abs(picture.meta.width - size.width) < 1 && abs(picture.meta.height - size.height) < 1
        guard !sameSize else { return picture }
        var meta = picture.meta
        meta.width = size.width; meta.height = size.height; meta.page = nil; meta.navigator = nil; meta.columns = nil
        return Picture(image: picture.image, meta: meta, adapted: true)
    }

    /// The same place: the same file, the same words opening the page, the same progression. A picture
    /// kept without a place (by build 15) can't be shown to be of his page, so it is shown only when
    /// the library holds no place either.
    static func samePlace(_ kept: String?, _ now: String?) -> Bool {
        guard let now else { return true }
        guard let kept else { return false }
        guard let a = try? Locator(jsonString: kept), let b = try? Locator(jsonString: now) else { return kept == now }
        return a.href.string == b.href.string && a.text.highlight == b.text.highlight
            && abs((a.locations.progression ?? 0) - (b.locations.progression ?? 0)) < 0.0005
    }

    private static func otherSize(book: String, size: CGSize) -> Picture? {
        let prefix = name(book: book, size: .zero).replacingOccurrences(of: "-0x0", with: "-")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .compactMap { read(directory.appending(path: String($0.dropLast(5))), book: book) }
            .max { $0.meta.savedAt < $1.meta.savedAt }
    }

    /// The picture redrawn for this window and paper.
    private static func adapt(_ found: Picture, to size: CGSize, sameSize: Bool, from: ReaderTheme, to theme: ReaderTheme) -> UIImage? {
        var image = found.image
        if !sameSize {
            let source = CGSize(width: found.meta.width, height: found.meta.height)
            let page = found.meta.navigatorFrame ?? found.meta.pageFrame ?? CGRect(origin: .zero, size: source)
            let column = ReopenFit.firstColumn(page: page, columns: found.meta.columns ?? 1)
            let target = ReopenFit.place(column: column, from: source, in: size)
            let scale = image.scale
            guard let cg = image.cgImage?.cropping(to: CGRect(x: column.minX * scale, y: column.minY * scale, width: column.width * scale, height: column.height * scale)) else { return nil }
            let format = UIGraphicsImageRendererFormat.preferred()
            format.opaque = true
            format.scale = scale
            let paper = from.uiBackground
            image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                paper.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                UIImage(cgImage: cg, scale: scale, orientation: .up).draw(in: target)
            }
        }
        return from == theme ? image : recolor(image, from: from.palette, to: theme.palette)
    }

    private static func recolor(_ image: UIImage, from: ThemePalette, to: ThemePalette) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let table = PictureRecolor.table(from: from, to: to)
        pixels.withUnsafeMutableBufferPointer { p in
            var i = 0
            while i < p.count {
                let c = table[PictureRecolor.luma(p[i], p[i + 1], p[i + 2])]
                p[i] = c.r; p[i + 1] = c.g; p[i + 2] = c.b
                i += 4
            }
        }
        guard let out = ctx.makeImage() else { return nil }
        return UIImage(cgImage: out, scale: image.scale, orientation: .up)
    }

    private static var taking: Task<Void, Never>?
    /// The picture on disk is of the page as it was when the app last stopped being active.
    private static var keptFor: URL?

    /// He may be leaving (the app has stopped being active, and can still draw): picture the page now
    /// and keep it. iOS may end Gatefold any time once it is in the background. Not left until then: in the
    /// background the window drew its page black, and the page's own snapshot came back bare (probe run 47014510718).
    static func keep(model: ReaderModel, place: String?) {
        taking?.cancel()
        // Asks iOS for the moments the picture takes to draw and write, so it is kept before Gatefold is suspended.
        let app = UIApplication.shared
        var background = UIBackgroundTaskIdentifier.invalid
        background = app.beginBackgroundTask(withName: "Keep the reopen picture") {
            app.endBackgroundTask(background)
            background = .invalid
        }
        taking = Task {
            await take(model: model, place: place)
            if background != .invalid { app.endBackgroundTask(background); background = .invalid }
        }
    }

    /// Back in the app: the page will move on, so the kept picture no longer shows where he is.
    /// A new one is taken the next time he leaves.
    static func setAside() {
        taking?.cancel()
        taking = nil
        if let keptFor { forget(keptFor) }
        keptFor = nil
    }

    /// Takes the picture of the whole window as it is now: the page, its running head and footer.
    /// Nothing is kept over a moment the page will not reopen to (an end leaf, a slip, the controls
    /// up); a stale picture for this size is set aside instead.
    private static func take(model: ReaderModel, place: String?) async {
        guard let host = model.hostController, let window = host.navigator.view.window else { return }
        let size = window.bounds.size
        let base = directory.appending(path: name(book: model.bookID, size: size))
        guard model.pageReady, model.endLeaf == nil, model.slip == nil, !model.chromeVisible, !model.isClosed else {
            forget(base)
            readerLog.notice("reopen: no picture kept (page ready \(model.pageReady, privacy: .public), end leaf \(model.endLeaf != nil, privacy: .public), slip \(model.slip != nil, privacy: .public), controls \(model.chromeVisible, privacy: .public))")
            return
        }
        let began = Date()
        let drawn = windowPicture(of: window)
        let mainMs = Int(Date().timeIntervalSince(began) * 1000)
        let nav = host.navigator.view.convert(host.navigator.view.bounds, to: window)
        // A page drawn black (the window no longer drawn on screen) is no picture of his page.
        let paper = PageSignature.rgb(model.theme.uiBackground)
        let page = drawn.flatMap { image in
            image.cgImage?.cropping(to: CGRect(x: nav.minX * image.scale, y: nav.minY * image.scale,
                                               width: nav.width * image.scale, height: nav.height * image.scale))
        }
        var black = false
        if let page { black = await Task.detached(priority: .userInitiated) { PageSignature(page)?.isBlack(paper: paper) ?? false }.value }
        GatefoldTelemetry.shared.captureReopenPictureLater(mainMs: mainMs, kept: drawn != nil && !black)
        guard let image = drawn, !black else {
            forget(base)
            readerLog.notice("reopen: no picture kept (the window \(drawn == nil ? "could not be drawn" : "was drawn black", privacy: .public), in \(mainMs, privacy: .public) ms)")
            return
        }
        guard !Task.isCancelled else { return }
        let frame = model.layout.pageFrame
        let meta = Meta(book: model.bookID, width: size.width, height: size.height, theme: model.theme.rawValue, savedAt: Date(),
                        page: [frame.minX, frame.minY, frame.width, frame.height],
                        navigator: [nav.minX, nav.minY, nav.width, nav.height],
                        columns: model.layout.columns == .two ? 2 : 1, place: place)
        let pictured = Date().timeIntervalSince(began)
        keptFor = base
        // Encoding and writing off the main thread; the picture itself had to be drawn on it.
        let directory = directory
        await Task.detached(priority: .userInitiated) {
            do {
                guard let png = image.pngData() else { return }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try png.write(to: base.appendingPathExtension("png"), options: .atomic)
                try JSONEncoder().encode(meta).write(to: base.appendingPathExtension("json"), options: .atomic)
                // One picture per book: one kept for another window size is of an older page now.
                let mine = base.lastPathComponent
                let prefix = String(mine[..<(mine.lastIndex(of: "-") ?? mine.endIndex)]) + "-"
                for file in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
                where file.hasPrefix(prefix) && file.hasSuffix(".json") && file != mine + ".json" {
                    try? Data().write(to: directory.appending(path: file))
                }
            } catch {
                readerLog.notice("reopen: couldn't keep the picture: \(error.localizedDescription, privacy: .public)")
            }
        }.value
        readerLog.notice("reopen: kept a picture of the page \(Int(size.width), privacy: .public)x\(Int(size.height), privacy: .public) (drawn in \(pictured, privacy: .public) s, \(mainMs, privacy: .public) ms of it on main; kept in \(Date().timeIntervalSince(began), privacy: .public) s)")
    }

    private static func forget(_ base: URL) {
        // Emptied rather than deleted: a later save overwrites it, and an empty file never loads.
        try? Data().write(to: base.appendingPathExtension("json"))
    }

    /// The window as it is on screen, the page's words with it, in one drawing: what the screen last showed, so
    /// nothing on screen changes for it (no page hidden, nothing committed). Standard range, 8 bits a channel: the paper
    /// and the words need no more, and extended range doubled the drawing's work. Nil if it could not be drawn.
    /// It replaced drawing the window's layer tree here (`layer.render`), which left the page's web view bare, so the
    /// page was also snapshotted and laid in, and which drew the shelf still under the reader's cover with its
    /// shadows blurred on the CPU: 3.4 to 6 s on main on CI's iPad, against 0.2 to 0.6 s for this (gatefold#850).
    static func windowPicture(of window: UIWindow) -> UIImage? {
        let bounds = window.bounds
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = true
        format.scale = window.screen.scale
        format.preferredRange = .standard
        var drawn = false
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            drawn = window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        return drawn ? image : nil
    }
}

/// The picture as its layer's own image, fitted to the layer's frame by the render server in every frame. A turn of the
/// iPad animates that frame from the upright window's shape to the turned one's; drawn into its layer at one size (as
/// SwiftUI's `Image` is), the picture was stretched to each frame in between until the drawing at the new size landed,
/// his page 1.279 times as wide to tall in main run 47424842351.
private struct FittedPicture: UIViewRepresentable {
    let image: UIImage
    let paper: UIColor

    func makeUIView(context: Context) -> UIImageView {
        let view = StretchProbeImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.backgroundColor = paper
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        // Its frame is SwiftUI's to set, never the image's own size.
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image { view.image = image }
        if view.backgroundColor != paper { view.backgroundColor = paper }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: image.size)
    }
}

/// probe/reopen-stretch: each frame for 4 s after the picture's size changes, where the screen shows it.
final class StretchProbeImageView: UIImageView {
    private var link: CADisplayLink?
    private var until: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var lastSize: CGSize = .zero
    private static var serial = 0
    private let id: Int = { StretchProbeImageView.serial += 1; return StretchProbeImageView.serial }()

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        readerLog.notice("PROBE stretch v\(self.id, privacy: .public): layout \(Int(self.lastSize.width), privacy: .public)x\(Int(self.lastSize.height), privacy: .public) -> \(Int(self.bounds.width), privacy: .public)x\(Int(self.bounds.height), privacy: .public) image \(Int(self.image?.size.width ?? 0), privacy: .public)x\(Int(self.image?.size.height ?? 0), privacy: .public) gravity \(self.layer.contentsGravity.rawValue, privacy: .public) mode \(self.contentMode.rawValue, privacy: .public)")
        lastSize = bounds.size
        until = CACurrentMediaTime() + 4
        if link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
            last = CACurrentMediaTime()
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        defer { last = now }
        guard now < until, let window else { link?.invalidate(); link = nil; return }
        let p = layer.presentation() ?? layer
        let wp = window.layer.presentation() ?? window.layer
        let inWindow = p.convert(p.bounds, to: wp)
        let t = wp.transform
        let fit: CGSize = {
            guard let s = image?.size, s.width > 0, s.height > 0 else { return .zero }
            let k = min(p.bounds.width / s.width, p.bounds.height / s.height)
            return CGSize(width: s.width * k, height: s.height * k)
        }()
        let sx = (image?.size.width ?? 1) > 0 ? fit.width / (image?.size.width ?? 1) : 0
        let sy = (image?.size.height ?? 1) > 0 ? fit.height / (image?.size.height ?? 1) : 0
        readerLog.notice("PROBE stretch v\(self.id, privacy: .public): frame gap \(Int((now - self.last) * 1000), privacy: .public) ms, layer \(Int(p.bounds.width), privacy: .public)x\(Int(p.bounds.height), privacy: .public) transform \(String(format: "%.3f,%.3f,%.3f,%.3f", p.transform.m11, p.transform.m12, p.transform.m21, p.transform.m22), privacy: .public), in window \(Int(inWindow.width), privacy: .public)x\(Int(inWindow.height), privacy: .public), window \(Int(wp.bounds.width), privacy: .public)x\(Int(wp.bounds.height), privacy: .public) transform \(String(format: "%.3f,%.3f,%.3f,%.3f", t.m11, t.m12, t.m21, t.m22), privacy: .public), picture drawn \(String(format: "%.3f/%.3f", sx, sy), privacy: .public) alpha \(String(format: "%.2f", p.opacity), privacy: .public) hidden \(self.isHidden, privacy: .public)")
    }
}

/// The saved page, full-window, while the live one lays out beneath it.
struct ReopenPictureView: View {
    let image: UIImage
    /// Where the reading view was when pictured: the leaf a turn lifts. Nil lifts nothing (the turn
    /// still plays when the live page lands).
    var leaf: CGRect? = nil
    var isSpread = false
    var theme: ReaderTheme = .vellum
    /// The lifted leaf, shared with the reader so it can land the turn on the live page.
    var curl: CurlModel? = nil
    /// A turn asked for on the picture (forward or back); returns whether it was kept (only the first is).
    var onTurn: (Bool) -> Bool = { _ in false }
    @State private var width: CGFloat = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            // At its own shape whatever the frame: a frame of another shape (the iPad turned under it) shows it smaller
            // on its paper, never stretched (gatefold#970), in every frame of the turn too (gatefold#1018).
            FittedPicture(image: image, paper: theme.uiBackground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let curl, let leaf, curl.isActive {
                CurlOverlay(model: curl)
                    .frame(width: leaf.width, height: leaf.height)
                    .offset(x: leaf.minX, y: leaf.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("reader.reopenPicture")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // The picture can't turn yet, but it answers the finger at once: the leaf's corner lifts
        // (the same leaf as the live page's), and the turn lands when the live page is up beneath
        // (`ReaderHostController.landLiftedTurn`).
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onEnded { value in
                    readerLog.notice("reopen: touch on the picture at x \(Int(value.startLocation.x), privacy: .public) moved \(Int(value.translation.width), privacy: .public),\(Int(value.translation.height), privacy: .public) of width \(Int(width), privacy: .public)")
                    if let forward = ReopenTurn.forward(start: value.startLocation, translation: value.translation, width: width, spread: isSpread), onTurn(forward) {
                        lift(forward: forward)
                    }
                }
        )
    }

    private func lift(forward: Bool) {
        guard let curl, let leaf, !curl.isActive, leaf.width > 1, leaf.height > 1 else { return }
        let scale = image.scale
        guard let cg = image.cgImage?.cropping(to: CGRect(x: leaf.minX * scale, y: leaf.minY * scale, width: leaf.width * scale, height: leaf.height * scale)) else { return }
        let top = UIImage(cgImage: cg, scale: scale, orientation: .up)
        let size = leaf.size
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            curl.size = size
            curl.style = .curl
            curl.isSpread = isSpread
            curl.mirrored = !forward
            curl.paper = theme.background
            curl.ink = theme.text
            curl.isDark = theme.palette.isDark
            curl.top = top
            // Beneath, for now, the page itself: the corner lifts off a stack of them.
            curl.beneath = top
            curl.beneathFrame = nil
            curl.fade = 0
            curl.corner = CGPoint(x: forward ? size.width : 0, y: size.height)
            curl.finger = curl.corner
            curl.isActive = true
        }
        let leafWidth = isSpread ? size.width / 2 : size.width
        let lifted = CGPoint(x: forward ? size.width - leafWidth * 0.2 : leafWidth * 0.2, y: size.height - size.height * 0.15)
        Task { @MainActor in
            await Task.yield()
            withAnimation(.easeOut(duration: 0.18)) { curl.finger = lifted }
            readerLog.notice("reopen: lifted the leaf's corner at \(LaunchClock.sinceLaunch, privacy: .public) s after launch")
            // Held between finger and thumb while the live page comes up: the corner settles a little
            // and rises again, slowly, so it reads as waiting rather than stuck. Still with Reduce Motion.
            guard !UIAccessibility.isReduceMotionEnabled else { return }
            curl.holding = true
            try? await Task.sleep(for: .milliseconds(220))
            let settled = ReopenTurn.breath(lifted: lifted, corner: curl.corner, leafWidth: leafWidth, height: size.height)
            var low = true
            var breaths = 0
            while curl.holding, curl.isActive, curl.top === top {
                withAnimation(.easeInOut(duration: 1.3)) { curl.finger = low ? settled : lifted }
                low.toggle()
                breaths += 1
                readerLog.debug("reopen: held corner breath \(breaths, privacy: .public) at \(LaunchClock.sinceLaunch, privacy: .public) s")
                try? await Task.sleep(for: .milliseconds(1300))
            }
            readerLog.notice("reopen: held corner breathed \(breaths, privacy: .public) times")
        }
    }
}

/// Which way a touch on the reopen picture turns, by the live page's rules: a horizontal swipe turns
/// against its direction; a tap in the outer quarter turns that way; anything else turns nothing.
enum ReopenTurn {
    /// Where a corner lifted at `lifted` settles to as it breathes: a little back towards the edge it
    /// came from (15% of the way), never down onto it.
    static func breath(lifted: CGPoint, corner: CGPoint, leafWidth: CGFloat, height: CGFloat) -> CGPoint {
        CGPoint(x: lifted.x + (corner.x - lifted.x) * 0.15, y: lifted.y + (corner.y - lifted.y) * 0.15)
    }

    static func forward(start: CGPoint, translation: CGSize, width: CGFloat, spread: Bool = false) -> Bool? {
        if abs(translation.width) > 30, abs(translation.width) > abs(translation.height) {
            return translation.width < 0
        }
        guard abs(translation.width) < 12, abs(translation.height) < 12, width > 0 else { return nil }
        // The live page's own turn zones (`TapZones`): a margin, never the text tapped to wake the controls.
        let edge = TapZones.edge(viewWidth: width, spread: spread)
        if start.x < edge { return false }
        if start.x > width - edge { return true }
        return nil
    }
}

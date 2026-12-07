import GatefoldCore
import SwiftUI

/// The reading screen: the page, laid out for the posture, with chrome that stays out of the way.
struct ReaderScreen: View {
    let model: ReaderModel
    var onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app
    /// "Later" on the sign-in slip: it stays down until the book is opened again.
    @State private var signInLater = false
    @State private var reconnecting = false
    /// Opaque at the top to clear at the foot, drawn once by Core Graphics (which doesn't dither), so a
    /// pushed page's fade is the same pixels every time.
    private static let footFade: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard  // 8-bit everywhere, never a wide or float bitmap
        return UIGraphicsImageRenderer(size: CGSize(width: 1, height: 256), format: format).image { context in
            let colors = [UIColor.black.cgColor, UIColor.black.withAlphaComponent(0).cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
            context.cgContext.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0.5), end: CGPoint(x: 0, y: 255.5), options: [])
        }
    }()
    @State private var hinge: HingeState = .none
    @State private var showAppearance = LaunchOptions.sheet == "appearance" || LaunchOptions.sheet == "customize"
    @State private var showContents = LaunchOptions.sheet == "contents"
    @State private var showSearch = LaunchOptions.sheet == "search"
    #if DEBUG
    /// UI tests only: a sheet with nothing in it, which a test opens first so the launch's first presentation, a cost
    /// every sheet's first open shares, is paid before the sheet it times (`SheetFirstOpenUITests`).
    @State private var showPlainSheet = false
    @State private var showFieldSheet = false
    @State private var showListSheet = false
    @State private var showTextFieldSheet = false
    @State private var probeWords = ""
    #endif
    /// A posture forced for screenshots and UI tests; nil follows the device.
    @State private var forced: Posture? = LaunchOptions.forcedPosture
    /// The unfold leaf: its angle about the spine, and how much of it shows.
    @State private var leafAngle = 0.0
    @State private var leafOpacity = 0.0
    @State private var leafFolding = false
    /// On the cover screen the status column sits on the page's trailing edge; it stays hidden there.
    @State private var coverScreen = false
    /// A status column sat under the controls as last seen (a frame behind the report, unlike `coverScreen`, which
    /// remembers one per size). Only a page with none is bare: the folded Duo's column changes height as sheets come
    /// and go, and a page that followed it reflowed under him (`ReaderScreen.placed`).
    @State private var columnTaken = false
    /// The status bar as last drawn, for the UI tests' stand-in status column (`LaunchOptions.fakeStatusColumn`),
    /// which, like the system's own report, follows the status bar a frame behind.
    @State private var statusBarDrawn = false
    @State private var slipHeight: CGFloat = 0
    /// Where the line the bottom paper would reach begins (global points), when there is one.
    @State private var footerLine: CGFloat?
    /// UI tests only (`reader.lineFrames`): every line of text on screen, in window points, and its measuring pass.
    @State private var lineFrames = ""
    /// The screen's safe area, read beside the reader, which ignores it (see `.ignoresSafeArea()` below).
    @State private var screenSafeArea = EdgeInsets()
    /// The window's size, as the reader last measured it.
    @State private var room = CGSize.zero
    /// The size the reader keeps while the app is in the background: the window's as he left (`body`).
    @State private var heldAway: CGSize?

    /// In the background iOS lays the app out again for the app switcher's pictures: in dark appearance and, on a phone
    /// or a Duo, at the other orientation. The folded Duo's reader followed it into a spread and back, two posture
    /// reflows and two resizes on main as he left, and main held 1.1 to 2 s (probe run 47620339567). Away from the app
    /// the book keeps the size it had as he left, so the pictures show his page at that size and nothing reflows. Back
    /// in the foreground it takes the window's size again, and a turn of the device made while he was away reflows
    /// then. The appearance is left as it was: the page takes it from `colorScheme` below, away or not.
    var body: some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                screen.frame(width: heldAway?.width, height: heldAway?.height, alignment: .topLeading)
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { room = $0 }
            .onChange(of: scenePhase, initial: true) { _, phase in
                heldAway = phase == .background && room != .zero ? room : nil
            }
            .ignoresSafeArea()
    }

    private var screen: some View {
        GeometryReader { proxy in
            let input = LayoutInput(
                containerSize: proxy.size,
                division: FoldReader.division(in: proxy),
                hinge: hinge,
                forced: forced,
                // Shut, the inner screen keeps what it shows until the app moves to the cover (no unfold as it closes).
                shown: model.layout.posture
            )
            let clearance = ChromeClearance.resolve(container: proxy.size, occlusions: occlusions(in: proxy))
            // Bare: the controls are down and no status column was under them as last seen (`columnTaken`). The
            // remembered column (`StatusColumn`) keeps the status bar down but doesn't stop the open screen's page
            // settling its top; the folded Duo's page settles on its first frame, before its column is seen, and
            // holds there when the column grows under Contents and shrinks again (gatefold#415's CI).
            let layout = Self.placed(input, fontScale: model.preferences.fontScale, proxy: proxy, occlusions: occlusions(in: proxy), bare: !model.chromeVisible && !columnTaken, scrolling: model.scrollsReflowable)
            let safeTop = ReaderChrome.safeTop(proxy.safeAreaInsets)
            // Where the top bar starts: below a band across the window's top, as ReaderChrome sets it.
            let barTop = max(safeTop, clearance.top)
            // An open "ahead" offer gets its own band: the page slides down below it, its foot fading
            // at the screen's edge, and slides back when the offer folds. No line sits under the slip.
            let aheadOpen = model.slip != nil && model.slipKind == .ahead && !model.slipFolded && !model.chromeVisible
            // A slip hangs below the camera as well as the status bar's room: with the status bar hidden,
            // a Dynamic Island leaves the safe area but stays among the occlusions (the 6.9" iPhone's
            // island sat on the catch-up offer). On an iPhone the island isn't an occlusion, so the slip
            // also keeps below the status bar's room as last seen in portrait.
            let slipWidth = min(proxy.size.width - 32 - clearance.leading - clearance.trailing, 460)
            let slipX = layout.gutter.map { g in g.maxX + (proxy.size.width - g.maxX - slipWidth) / 2 } ?? (proxy.size.width - slipWidth) / 2
            let slipTop = PageSafeArea.slipTop(safeTop: ReaderChrome.StatusRoom.slipSafeTop(safeTop, size: proxy.size), occlusions: occlusions(in: proxy), span: slipX...(slipX + max(1, slipWidth)))
            let push: CGFloat = aheadOpen
                ? max(0, slipTop + slipHeight + 14 - (layout.pageFrame.minY + pageTopClearance(layout, clearance: clearance)))
                : 0
            // The page steps back while a slip is up, so nothing sits on its text. Never for the controls: they stand
            // in the bands beside it, over a page that holds still (gatefold build 53).
            let lifted = model.slip != nil && !model.slipFolded && push == 0
            // The opening cover is up or fading (no reopen picture over it): the controls sit above it.
            let controlsOverCover = !model.coverLifted && model.reopenPicture == nil
            // The Cloud's offer sits above the opening cover with the controls, so his tap on it is never
            // taken for the cover's. Not above the reopen picture: a landing taken there would jump under a
            // picture whose lift doesn't wait for it, and the picture covers the offer whole meanwhile.
            let slipOverCover = controlsOverCover
            ZStack(alignment: .topLeading) {
                model.theme.background

                page(layout, clearance: clearance)
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .scaleEffect(lifted && !reduceMotion ? 0.96 : 1)
                    .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.25), value: lifted)
                    .offset(y: push)
                    .mask {
                        // A pushed page fades out over its last 44 pt. A bitmap, not a LinearGradient: with the
                        // gradient, the faded line came out up to 2 levels apart between two launches, as even
                        // noise, which looks like dithering (gatefold#319).
                        VStack(spacing: 0) {
                            Color.black
                            Image(uiImage: Self.footFade).resizable()
                                .frame(height: push > 0 ? 44 : 0)
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                    .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.1), value: push)

                scrims(proxy: proxy, layout: layout, safeTop: safeTop, barTop: barTop)
                    .task(id: "\(footerNeed(proxy: proxy, layout: layout))-\(model.totalProgression)-\(model.location?.href.string ?? "")-\(model.location?.locations.progression ?? -1)-\(proxy.size.width)x\(proxy.size.height)-\(model.pageReady)") {
                        // Let a turn or a reflow settle before reading where the lines are; then again
                        // as a jump's veil lifts and its page settles on the words (the lines move, or
                        // were hidden at the first look), so the paper never ends across a line.
                        for (pass, wait) in [120, 600, 1400].enumerated() {
                            try? await Task.sleep(for: .milliseconds(wait))
                            guard !Task.isCancelled else { return }
                            await measureFooterLine(proxy: proxy, layout: layout, pass: pass + 1)
                        }
                    }

                runningHead(layout: layout, proxy: proxy, clearance: clearance, hidden: aheadOpen || model.chromeVisible)
                    .task(id: headState(layout: layout, proxy: proxy, clearance: clearance, hidden: aheadOpen || model.chromeVisible)) {
                        readerLog.notice("running head: \(headState(layout: layout, proxy: proxy, clearance: clearance, hidden: aheadOpen || model.chromeVisible), privacy: .public)")
                    }

                ReaderChrome(
                    model: model,
                    layout: layout,
                    insets: proxy.safeAreaInsets,
                    screenSafeArea: screenSafeArea,
                    occlusions: occlusions(in: proxy),
                    onClose: onClose,
                    showAppearance: $showAppearance,
                    showContents: $showContents,
                    showSearch: $showSearch
                )
                .frame(width: proxy.size.width, height: proxy.size.height)
                // Above the opening cover while the first page loads: a tap on the cover brings them up,
                // and Close works however long the load takes (#104; a stuck load took every tap for a minute).
                // They stay above it through its fade, so controls already up don't blink under it.
                .zIndex(controlsOverCover ? 3.5 : 0)

                if showAppearance {
                    // A tap anywhere off the panel closes it, and nothing else: it never reaches the page,
                    // where a tap in a margin would turn it (the M4 iPad review's tap above the panel).
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { showAppearance = false }
                        .accessibilityHidden(true)
                        .zIndex(4)
                    // Low over the page (or the spread), inside the safe area, the top of the page in view.
                    SettingsPanel(model: model, width: proxy.size.width) { showAppearance = false }
                        .frame(maxWidth: 560)
                        // A height cap takes all the room it's offered, so its own alignment decides
                        // where the panel sits in it: the foot (build 14 centred it, mid-screen on the
                        // folded Duo, 120 pt above the screen's foot).
                        .frame(maxHeight: max(200, proxy.size.height - max(proxy.safeAreaInsets.top, 16) - max(proxy.safeAreaInsets.bottom, 16) - 16),
                               alignment: .bottom)
                        .padding(.leading, 16 + max(proxy.safeAreaInsets.leading, clearance.leading))
                        .padding(.trailing, 16 + max(proxy.safeAreaInsets.trailing, clearance.trailing))
                        .padding(.bottom, max(proxy.safeAreaInsets.bottom, 16))
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
                        // It grows out of the pill's corner, where Your Page was tapped.
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.3, anchor: .bottomTrailing).combined(with: .opacity))
                        .zIndex(5)
                }

                if let tab = model.aheadTab, model.slipFolded, model.slip != nil {
                    // Hangs from the page's top edge in its margin, beside the binding: never on a line.
                    AheadTab(label: tab, theme: model.theme) { model.unfoldSlip() }
                        .offset(x: layout.pageFrame.minX + 16, y: layout.pageFrame.minY + pageTopClearance(layout, clearance: clearance) - 22)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        // The offer can come while the first page loads: the cover took his tap on it as a
                        // call for the controls, and the offer was never taken (#46 at c8d3084).
                        .zIndex(slipOverCover ? 3.6 : 2)
                }

                if let slip = model.slip, let kind = model.slipKind, !model.slipFolded {
                    let width = slipWidth
                    SyncSlipView(slip: slip, kind: kind, theme: model.theme) {
                        Task { await model.acceptSuggestion() }
                    } onStay: {
                        model.dismissSuggestion()
                    }
                    .frame(width: width)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { slipHeight = $0 }
                    // "Ahead" sits in the top band, under the title when the controls are up. "Landed" sits
                    // at the foot, so the passage it underlines (the top line of the page) stays in view.
                    .offset(
                        x: slipX,
                        y: kind == .landed
                            ? proxy.size.height - slipBottomBand(proxy) - slipHeight
                            : (model.chromeVisible ? barTop + 8 + ReaderChrome.topBarHeight : slipTop)
                    )
                    .animation(Motion.chrome, value: model.chromeVisible)
                    .transition(reduceMotion ? .opacity : .move(edge: kind == .landed ? .bottom : .top).combined(with: .opacity))
                    // Catch up over the opening cover takes his tap, as the tab does.
                    .zIndex(slipOverCover ? 3.6 : 2)
                }

                if signInAsked, model.chromeVisible {
                    // Ari, build 53: the Cloud wanted him to sign in again while he read, and only the shelf said so.
                    // His places stayed on the phone. The reader says it too: the whole notice under the top bar while
                    // the controls are up, and while he reads a tab in the top margin (`signInTab`), never on a line
                    // (gatefold#654: the notice stood over the first line of every page).
                    SignInSlipView(theme: model.theme) { reconnecting = true } onLater: { signInLater = true }
                        .frame(width: slipWidth)
                        .offset(x: slipX, y: barTop + 8 + ReaderChrome.topBarHeight)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .zIndex(2)
                }
                if signInAsked, !model.chromeVisible {
                    let at = signInTabPlace(layout: layout, proxy: proxy, clearance: clearance, slipTop: slipTop)
                    SignInTab(theme: model.theme) { reconnecting = true } onLater: { signInLater = true }
                        .frame(width: at.frame.width, height: at.frame.height, alignment: at.alignment)
                        .offset(x: at.frame.minX, y: at.frame.minY)
                        .transition(.opacity)
                        .zIndex(2)
                }

                if let picture = model.reopenPicture {
                    // Reopened at launch: his page as he left it, until the live one is laid out beneath.
                    ReopenPictureView(image: picture, leaf: model.reopenLeaf, isSpread: model.reopenSpread, theme: model.theme,
                                      curl: model.reopenCurl) { model.queueReopenTurn(forward: $0) }
                        .transition(model.reopenFades ? .opacity : .identity)
                        .zIndex(3)
                } else if !model.pageReady {
                    OpeningPlaceholder(model: model)
                        .transition(.opacity)
                        .zIndex(3)
                }

                if let leaf = model.endLeaf {
                    EndLeafView(model: model, leaf: leaf, onLibrary: onClose)
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                        .zIndex(4)
                }

                postureSwitches(layout)
                    .zIndex(10)

                probes(layout)
                    .task(id: "\(model.chromeVisible)-\(model.location?.locations.progression ?? -1)-\(model.pageReady)-\(proxy.size.width)x\(proxy.size.height)") {
                        guard LaunchOptions.lineFramesProbe else { return }
                        lineFrames = ""
                        for (pass, wait) in [300, 900, 1500].enumerated() {
                            try? await Task.sleep(for: .milliseconds(wait))
                            guard !Task.isCancelled, let host = model.host else { return }
                            let lines = await host.textLines(in: proxy.frame(in: .global))
                            lineFrames = "pass \(pass + 1): " + lines.map {
                                "\(Int($0.minX.rounded())),\(Int($0.minY.rounded())),\(Int($0.width.rounded())),\(Int($0.height.rounded()))"
                            }.joined(separator: ";")
                        }
                    }
            }
            .sensoryFeedback(.success, trigger: model.slipCount) { _, _ in model.slipKind == .landed }
            // Once as the ask comes, whichever of its forms shows (a tab or the whole notice).
            .onChange(of: signInAsked) { _, asked in
                if asked { AccessibilityNotification.Announcement(SignInSlipView.title).post() }
            }
            // Once a status column has sat under the controls at this size, the status bar stays hidden with
            // the controls up there. Without the memory, hiding it took the column away, which brought the
            // status bar back, which brought the column back, several times a second (Ari, build 39).
            .onChange(of: StatusColumn.Reading(taken: clearance.bookmarkLeading, size: proxy.size), initial: true) { _, now in
                if now.taken { StatusColumn.saw(at: now.size) }
                columnTaken = now.taken
                coverScreen = now.taken || StatusColumn.seen(at: now.size)
            }
            .onChange(of: occlusions(in: proxy), initial: true) { _, new in
                readerLog.notice("occlusions \(LogText.rects(new), privacy: .public) safe top \(proxy.safeAreaInsets.top, privacy: .public) status bar \(statusBarHidden ? "hidden" : "shown", privacy: .public) size \(proxy.size.width, privacy: .public)x\(proxy.size.height, privacy: .public)")
            }
            .onChange(of: input, initial: true) { _, new in
                // The fold as the reader reads it: telemetry's device class, should the root not have seen it yet.
                if new.division != nil || new.hinge != .none { GatefoldTelemetry.shared.noteFold() }
                readerLog.notice("layout input \(new.containerSize.width, privacy: .public)x\(new.containerSize.height, privacy: .public) fold \(new.division.map { "\(LogText.rect($0.frame)) active \($0.isActive)" } ?? "none", privacy: .public) hinge \(LogText.hinge(new.hinge), privacy: .public)")
            }
            .onChange(of: layout, initial: true) { old, new in
                // Set from the input this very layout came from, before anything reads it (gatefold#537).
                model.hasFold = input.hasFold
                // A pass that measured nothing (the zoom from the shelf gives one on some opens, gatefold#742) places
                // no page: the first real size is the page's first. Nothing animates before the page shows, so the
                // page is sized once, at the layout it opens in, never on its way there (`ReaderLayout.animates`).
                guard new.isMeasured else { return }
                let reason: ReflowReason = old.posture != new.posture ? .posture : .rotation
                if new.animates(from: old, pageShown: model.pageReady) {
                    withAnimation(Motion.reflow) { model.updateLayout(new, reason: reason) }
                } else {
                    var placed = Transaction()
                    placed.disablesAnimations = true
                    withTransaction(placed) { model.updateLayout(new, reason: reason) }
                }
                if old.posture != .spread, new.posture == .spread { unfold() }
                // Folding shuts the right page over the left; a turned iPad has no leaf to shut (gatefold#537), and
                // neither has a spread bending half open, nor a scrolling page (`PostureLeaf`).
                if model.postureLeaf == .fold, old.posture == .spread, new.posture != .spread { fold() }
            }
            .onChange(of: pillRoom(proxy: proxy, layout: layout), initial: true) { _, room in model.setFootRoom(room) }
        }
        .ignoresSafeArea()
        // Behind the reader and not ignoring the safe area, so it reads the screen's own (the controls stand in it).
        .background {
            GeometryReader { screen in
                Color.clear.onChange(of: screen.safeAreaInsets, initial: true) { _, insets in screenSafeArea = insets }
            }
        }
        .observingHinge($hinge)
        .onChange(of: hinge) { old, new in
            // The hinge moving opens or shuts the book, and only that plays a leaf (`PostureLeaf`). Its first report
            // (from none, as the screen appears) is no movement.
            if old != .none, old != new { model.noteHingeMoved() }
            // The hinge has started to move: hold a picture of the page before a Duo moves the app
            // to its other screen, so the unfold swings from the page he was reading.
            if model.layout.posture != .spread, old != new { model.host?.holdPageForUnfold() }
        }
        .preferredColorScheme(model.theme.colorScheme)
        // The catch-up tab hangs in the page's top margin, where the status bar prints: while it's up
        // the status bar stays hidden, chrome or not, the way Apple Books keeps its page top clear
        // (build 14 printed the time over "InkPad +56" on the iPad).
        .statusBarHidden(statusBarHidden)
        .onChange(of: statusBarHidden, initial: true) { _, hidden in
            if LaunchOptions.fakeStatusColumn { statusBarDrawn = !hidden }
        }
        .persistentSystemOverlays(model.chromeVisible ? .automatic : .hidden)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.open, value: showAppearance)
        .onChange(of: showAppearance, initial: true) { _, open in model.tuning = open }
        .sheet(isPresented: $reconnecting) {
            NavigationStack { SignInFlow(prefilledEmail: app.needsReconnect, onDone: { reconnecting = false }) }
        }
        .sheet(isPresented: $showSearch) {
            SearchSheet(model: model)
        }
        // A jump still on its way with no veil over the page gives way to him opening Contents (gatefold#254).
        .onChange(of: showContents) { _, shown in if shown { model.contentsOpened() } }
        .sheet(isPresented: $showContents) {
            ContentsSheet(model: model)
        }
        .highlightLayer(model)
        .onChange(of: colorScheme, initial: true) { _, scheme in
            let dark = scheme == .dark
            if model.systemIsDark != dark {
                model.systemIsDark = dark
                model.applyPreferences(reflow: false)
            }
        }
        .onChange(of: reduceMotion, initial: true) { _, reduce in
            model.reduceMotion = reduce
        }
        .task { await model.load() }
        .task { await flipForFilming() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: PostureBell.rang)) { _ in turnPosture() }
        // UI tests only: a sheet opened as its button would, without XCTest reading the app (`FrameLogNames.sheets`).
        .onReceive(NotificationCenter.default.publisher(for: FrameLog.openSheet)) { note in
            switch note.object as? String {
            case "contents": showContents = true
            case "search":
                model.host?.panelOpening()
                showSearch = true
            case "appearance": showAppearance = true
            case "plain": showPlainSheet = true
            case "plainfield": showFieldSheet = true
            case "plainlist": showListSheet = true
            case "plaintf": showTextFieldSheet = true
            default: break
            }
        }
        .sheet(isPresented: $showFieldSheet) {
            VStack {
                Button("Close") { showFieldSheet = false }.accessibilityIdentifier("plainfield.close")
                ProbeSearchField().frame(height: 44)
                Spacer()
            }
            .padding(20)
        }
        .sheet(isPresented: $showTextFieldSheet) {
            VStack {
                Button("Close") { showTextFieldSheet = false }.accessibilityIdentifier("plaintf.close")
                TextField("Words in this book", text: $probeWords).frame(height: 44)
                Spacer()
            }
            .padding(20)
        }
        .sheet(isPresented: $showListSheet) {
            VStack {
                Button("Close") { showListSheet = false }.accessibilityIdentifier("plainlist.close")
                List { ForEach(0..<3, id: \.self) { Text("Row \($0)") } }.listStyle(.plain)
            }
            .padding(20)
        }
        .sheet(isPresented: $showPlainSheet) {
            Button("Close") { showPlainSheet = false }
                .accessibilityIdentifier("plain.close")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(20)
        }
        .task { await turnPostureOnTimer() }
        #endif
        .alert("Something went wrong", isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    /// The page, the spine, the unfold leaf and the ribbon: everything that steps back together.
    private func page(_ layout: ReaderLayout, clearance: ChromeClearance) -> some View {
        ZStack(alignment: .topLeading) {
            if let host = model.hostController {
                // A single page on a wide screen is inset to a book's measure (`measured`), and a tap in the margin
                // beside it reached nothing: taps at 3% and 97% of the iPad's portrait width did nothing at all
                // (gatefold#536). Each side's margin takes the tap and gives it to the page as a tap beside it.
                if layout.posture == .single, layout.pageFrame.minX > 0 {
                    let margin = layout.pageFrame.minX
                    ForEach([false, true], id: \.self) { right in
                        Color.clear
                            .frame(width: margin, height: layout.pageFrame.height)
                            .contentShape(Rectangle())
                            .onTapGesture { at in
                                host.marginTapped(at: CGPoint(x: right ? layout.pageFrame.width + at.x : at.x - margin, y: at.y))
                            }
                            .accessibilityHidden(true)
                            .offset(x: right ? layout.pageFrame.maxX : 0, y: layout.pageFrame.minY)
                    }
                }
                ReaderHostView(controller: host)
                    .frame(width: layout.pageFrame.width, height: layout.pageFrame.height)
                    .offset(x: layout.pageFrame.minX, y: layout.pageFrame.minY)
                    // Placed at once until the page shows: under the zoom from the shelf, its frame animated from the
                    // size before the Duo's camera band was known, and each step on the way was a reflow (gatefold#742).
                    .transaction { if !model.pageReady { $0.animation = nil } }
                    .accessibilityIdentifier("reader.page")
            }

            // The spread is plain paper: the two pages meet with nothing between them but their margins.
            if layout.gutter == nil, leafFolding, leafOpacity > 0 {
                UnfoldLeaf(theme: model.theme, angle: leafAngle, opacity: leafOpacity)
                    .frame(width: layout.pageFrame.width / 2, height: layout.pageFrame.height)
                    .offset(x: layout.pageFrame.midX, y: layout.pageFrame.minY)
                    .onAppear { if LaunchOptions.isUITest { model.foldLeafUp = true } }
                    .onDisappear { if LaunchOptions.isUITest { model.foldLeafUp = false } }
            }

            Ribbon(isOn: model.isBookmarked, color: model.theme.accent) {
                Task { await model.toggleBookmark() }
            }
            .offset(x: ribbonX(layout, clearance: clearance), y: layout.pageFrame.minY)
        }
    }

    /// Space below a slip at the foot of the page: the home indicator, and the controls when up.
    private func slipBottomBand(_ proxy: GeometryProxy) -> CGFloat {
        max(proxy.safeAreaInsets.bottom, 12) + 8 + (model.chromeVisible ? ReaderChrome.bottomBarHeight : 0)
    }

    /// The theme's own paper under a slip, so it never sits on text: at the top under an "ahead" offer shown with the
    /// controls up, fading to clear over 24 pt, and at the foot under a "landed" slip. Never for the Back pill or the
    /// controls themselves: they stand in the bands beside the page, and the page shows whole under them
    /// (gatefold build 53, where this paper hid half the page).
    @ViewBuilder
    private func scrims(proxy: GeometryProxy, layout: ReaderLayout, safeTop: CGFloat, barTop: CGFloat) -> some View {
        let fade: CGFloat = 24
        let paper = model.theme.background
        // Without the controls the page moves out of the ahead slip's way (see `push`), so it needs no paper.
        let aheadSlip = model.slip != nil && model.slipKind == .ahead && !model.slipFolded && model.chromeVisible
        if aheadSlip {
            let top = barTop + ReaderChrome.topBarHeight + 8 + slipHeight + 16
            LinearGradient(stops: [.init(color: paper, location: 0), .init(color: paper, location: top / (top + fade)), .init(color: paper.opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(width: proxy.size.width, height: top + fade)
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
        let bottom = footerNeed(proxy: proxy, layout: layout)
        if bottom > 0 {
            // The paper ends in the gap above the first line it would reach, so no line is ever half
            // covered or half faded beside the Back pill. Until that line is measured
            // (a moment, while the footer fades in) it ends where it must.
            let need = proxy.size.height - bottom
            let top = footerLine.map { min(need, $0 - proxy.frame(in: .global).minY) } ?? need
            paper
                .frame(width: proxy.size.width, height: proxy.size.height - top)
                .offset(y: top)
                .allowsHitTesting(false)
                .transition(.opacity)
                .accessibilityHidden(true)
        }
    }

    /// How much of the screen's foot the bottom paper must cover (0: none): only under a "landed" slip, itself paper.
    /// Never under the Back pill: it is Liquid Glass, floating over the page, and the words run on under it and show
    /// around it. Paper laid under it took the page's last lines away (Ari, 2026-11-27).
    private func footerNeed(proxy: GeometryProxy, layout: ReaderLayout) -> CGFloat {
        guard model.slip != nil, model.slipKind == .landed else { return 0 }
        return slipBottomBand(proxy) + slipHeight + 16
    }

    /// The room a scrolling page keeps at its foot while the Back pill stands alone over it, so its last line can
    /// scroll up clear of the pill: from the screen's foot to a gap above the pill (`ReaderChrome.backButton`).
    private func pillRoom(proxy: GeometryProxy, layout: ReaderLayout) -> CGFloat {
        // Not under a pill moved to the top, clear of a search match low on the page (gatefold#652).
        let backAlone = model.pillUp && !model.chromeVisible && model.backEdge == .foot
        guard backAlone, model.scrollsReflowable else { return 0 }
        return max(proxy.safeAreaInsets.bottom, 12) + 8 + 44 + 8
    }

    /// Measures the line the bottom paper would reach, whenever the paper or the page changes.
    private func measureFooterLine(proxy: GeometryProxy, layout: ReaderLayout, pass: Int = 0) async {
        let bottom = footerNeed(proxy: proxy, layout: layout)
        guard bottom > 0 else { footerLine = nil; return }
        let global = proxy.frame(in: .global)
        let need = global.minY + proxy.size.height - bottom
        let line = await model.host?.lineTop(crossing: (need - 1)...(need + 1))
        readerLog.notice("footer paper: needs \(need, privacy: .public), line measured at \(line.map { "\($0)" } ?? "none", privacy: .public)")
        withAnimation(.easeOut(duration: 0.15)) { footerLine = line }
    }

    @ViewBuilder
    private func probes(_ layout: ReaderLayout) -> some View {
        if LaunchOptions.isUITest {
            Text("visible text")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.visibleText")
                .accessibilityValue(model.visibleTextProbe)
                .allowsHitTesting(false)
            // Which reader this is, counted from launch: a book opened twice shows its second (main run 46317221335).
            Text("reader number")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.number")
                .accessibilityValue(String(model.readerNumber))
                .allowsHitTesting(false)
            Text("words beneath")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.wordsBeneath")
                .accessibilityValue(model.wordsBeneathProbe)
                .allowsHitTesting(false)
            Text("page count")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.pageCount")
                .accessibilityValue(model.screenPages?.total.map(String.init) ?? "")
                .allowsHitTesting(false)
            // The layout that count is of, so a test waits for the new layout's total after a rotation (#210).
            Text("page count layout")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.pageCountLayout")
                .accessibilityValue(model.screenPages?.layout.key ?? "")
                .allowsHitTesting(false)
            Text("number delay")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.numberDelay")
                .accessibilityValue(model.firstNumberDelay.map { String(format: "%.2f", $0) } ?? "")
                .allowsHitTesting(false)
            Text("columns")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.columns")
                .accessibilityValue(model.columnsProbe)
                .allowsHitTesting(false)
            Text("line frames")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.lineFrames")
                .accessibilityValue(lineFrames)
                .allowsHitTesting(false)
            Text("turn wait")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.turnWait")
                .accessibilityValue(model.turnWaitProbe)
                .allowsHitTesting(false)
            Text("turning")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.turning")
                .accessibilityValue(model.turningProbe ? "1" : "0")
                .allowsHitTesting(false)
            // Whether a bookmark marks the page shown, with the controls down (gatefold#855).
            Text("bookmarked")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.bookmarked")
                .accessibilityValue(model.isBookmarked ? "1" : "0")
                .allowsHitTesting(false)
            #if DEBUG
            if LaunchOptions.animationCensus { AnimationCensusProbe().frame(width: 1, height: 1).allowsHitTesting(false) }
            #endif
            Text("counting shown")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.countingShown")
                .accessibilityValue(model.countingShownProbe ? "1" : "0")
                .allowsHitTesting(false)
            Text("slot blank")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.slotBlankFrames")
                .accessibilityValue(String(model.slotBlankProbe))
                .allowsHitTesting(false)
            Text("leaf stood")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.leafStoodFrames")
                .accessibilityValue(String(model.leafStoodFramesProbe))
                .allowsHitTesting(false)
            Text("posture leaves")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.postureLeaves")
                .accessibilityValue(String(model.postureLeavesProbe))
                .allowsHitTesting(false)
            Text("turn frames")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.turnFrames")
                .accessibilityValue(model.turnFramesProbe)
                .allowsHitTesting(false)
            Text("fresh pages")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.reflowFreshPages")
                .accessibilityValue(String(model.reflowFreshPagesProbe))
                .allowsHitTesting(false)
            Text("counters replaced")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.countersReplaced")
                .accessibilityValue(String(model.countersReplacedProbe))
                .allowsHitTesting(false)
            Text("ready")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.pageReady")
                .accessibilityValue(model.pageReady ? "1" : "0")
                .allowsHitTesting(false)
            Text("shown unsettled")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.shownUnsettled")
                .accessibilityValue(String(model.shownUnsettledProbe))
                .allowsHitTesting(false)
            Text("reflow")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.reflow")
                .accessibilityValue(model.reflowProbe)
                .allowsHitTesting(false)
            Text("underline")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.underline")
                .accessibilityValue(model.underlineProbe)
                .allowsHitTesting(false)
            Text("page web view")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.pageWebView")
                .accessibilityValue(model.pageWebViewProbe)
                .allowsHitTesting(false)
            Text("jump probe")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.jumpProbe")
                .accessibilityValue(model.jumpProbe)
                .allowsHitTesting(false)
            Text("deferred swipe")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.deferredSwipe")
                .accessibilityValue(model.deferredSwipeProbe)
                .allowsHitTesting(false)
            Text("his jumps")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.hisJumps")
                .accessibilityValue(model.hisJumpsProbe)
                .allowsHitTesting(false)
            Text("jump landing")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.jumpLanding")
                .accessibilityValue(model.jumpLandingProbe)
                .allowsHitTesting(false)
            Text("match frame")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.matchFrame")
                .accessibilityValue(model.matchProbe)
                .allowsHitTesting(false)
            Text("saved words")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.savedWords")
                .accessibilityValue(model.savedWordsProbe)
                .allowsHitTesting(false)
            Text("saved place")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.savedPlace")
                .accessibilityValue(model.savedPlaceProbe)
                .allowsHitTesting(false)
            Text("shelf beneath")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.shelfBeneath")
                .accessibilityValue(app.shelfSizeProbe)
                .allowsHitTesting(false)
            #if DEBUG
            ShelfBuildsProbe()
            #endif
            Text(model.aheadCountProbe)
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.aheadCount")
                .accessibilityLabel(model.aheadCountProbe)
                .allowsHitTesting(false)
            Text("shown place")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.shownPlace")
                .accessibilityValue(model.shownPlaceProbe)
                .allowsHitTesting(false)
            Text(model.anchorCheck)
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.anchorCheck")
                .accessibilityLabel(model.anchorCheck)
                .accessibilityValue(model.anchorDetail)
                .allowsHitTesting(false)
            Text("turn placement")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.turnPlacement")
                .accessibilityLabel(model.turnPlacement)
                .allowsHitTesting(false)
            Text("standby")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.standby")
                .accessibilityLabel(model.standbyProbe)
            Text("turn zone taps")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.turnZoneTaps")
                .accessibilityLabel(model.turnZoneProbe)
                .accessibilityValue(model.turnZoneLinkProbe)
                .allowsHitTesting(false)
            Text("status bar")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.statusBar")
                .accessibilityLabel(statusBarHidden ? "hidden" : "shown")
                .allowsHitTesting(false)
            Text("turn settle")
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.turnSettle")
                .accessibilityLabel(model.turnSettle)
                .allowsHitTesting(false)
            Text(layout.posture.rawValue)
                .font(.system(size: 1))
                .opacity(0.01)
                .accessibilityIdentifier("reader.posture")
                .accessibilityLabel(layout.posture.rawValue)
                .allowsHitTesting(false)
        }
    }

    /// UI tests switch posture at runtime, so one test can walk every posture. Top-centre, at the top of the page
    /// frame: never in a turn zone, where they swallowed a test's edge taps on a short spread (the unfolded Duo's
    /// mid-height sat inside them). Only for a test that asks: anywhere else they took a tap in the page's top margin
    /// (gatefold#303). They stand in for the hinge, which nothing on screen holds, so they sit above everything,
    /// the opening cover included: under it, a test's tap as the cover faded brought nothing (main's run 46217287486).
    @ViewBuilder
    private func postureSwitches(_ layout: ReaderLayout) -> some View {
        if LaunchOptions.postureSwitches {
            let switches = TestPostureSwitches.frame(pageFrame: layout.pageFrame, count: Posture.allCases.count)
            HStack(spacing: 0) {
                ForEach(Posture.allCases, id: \.self) { posture in
                    Button {
                        readerLog.notice("debug posture \(posture.rawValue, privacy: .public)")
                        model.noteHingeMoved()
                        forced = posture
                    } label: {
                        Color.clear.frame(width: TestPostureSwitches.button, height: TestPostureSwitches.button).contentShape(Rectangle())
                    }
                    .accessibilityLabel(posture.rawValue)
                    .accessibilityIdentifier("debug.posture.\(posture.rawValue)")
                }
            }
            .offset(x: switches.minX, y: switches.minY)
        }
    }

    /// What the system covers, as `FoldReader` reports it; in UI tests that ask, the open Duo's status column.
    private func occlusions(in proxy: GeometryProxy) -> [CGRect] {
        Self.occlusions(in: proxy, statusBarDrawn: statusBarDrawn)
    }

    static func occlusions(in proxy: GeometryProxy, statusBarDrawn: Bool) -> [CGRect] {
        guard LaunchOptions.fakeStatusColumn else { return FoldReader.occlusions(in: proxy) }
        // In place of the screen's own report, so a test on the closed Duo (whose cover screen reports its
        // status column with the status bar hidden too) sees the open screen's.
        return statusBarDrawn ? [CGRect(x: proxy.size.width - 144, y: 0, width: 144, height: 82)] : []
    }

    /// A single page on a wide screen keeps a book's measure (about 66 characters) with side margins.
    static func measured(_ layout: ReaderLayout, fontScale: Double) -> ReaderLayout {
        guard layout.posture == .single else { return layout }
        let inset = Measure.sideInset(width: layout.pageFrame.width, fontScale: fontScale)
        guard inset > 0 else { return layout }
        var out = layout
        out.pageFrame = layout.pageFrame.insetBy(dx: inset, dy: 0)
        return out
    }

    /// How far down the page its first line sits: Readium's inset, pushed below anything the system
    /// covers at the top (the folded Duo's camera).
    /// The cover screen keeps a band above the text clear of the camera. A printed book's head margin
    /// carries its running head; so does this band: the chapter in small capitals, beside the camera,
    /// never under it.
    /// Why the running head is or isn't up, for the log.
    private func headState(layout: ReaderLayout, proxy: GeometryProxy, clearance: ChromeClearance, hidden: Bool) -> String {
        let camera = CameraBand.camera(in: occlusions(in: proxy))
        let textTop = layout.pageFrame.minY + pageTopClearance(layout, clearance: clearance)
        if model.pageTurn == .scroll { return "none (scrolling)" }
        guard let camera else { return "none (no camera band)" }
        if textTop - camera.maxY < -camera.height / 2 || textTop < 40 { return "none (text top \(Int(textTop)), camera \(Int(camera.minY))-\(Int(camera.maxY)))" }
        if headRoom(layout: layout, camera: camera) == nil {
            return "in the page's band (no room beside the band \(Int(camera.minX)),\(Int(camera.minY)) \(Int(camera.width))x\(Int(camera.height)) on a \(Int(proxy.size.width))x\(Int(proxy.size.height)) screen)"
        }
        if hidden { return "hidden (chrome or slip)" }
        if !model.pageReady { return "hidden (page not ready)" }
        let f = layout.pageFrame
        return "shown beside the camera band \(Int(camera.minX)),\(Int(camera.minY)) \(Int(camera.width))x\(Int(camera.height)) "
            + "on a \(Int(proxy.size.width))x\(Int(proxy.size.height)) screen, page \(Int(f.minX))-\(Int(f.maxX))"
    }

    @ViewBuilder
    private func runningHead(layout: ReaderLayout, proxy: GeometryProxy, clearance: ChromeClearance, hidden: Bool) -> some View {
        let camera = CameraBand.camera(in: occlusions(in: proxy))
        let textTop = layout.pageFrame.minY + pageTopClearance(layout, clearance: clearance)
        // Scrolling text runs up through the top band, so nothing is drawn over it there.
        if model.pageTurn == .scroll {
            EmptyView()
        } else if let camera, textTop - camera.maxY >= -camera.height / 2, textTop >= 40,
           let room = headRoom(layout: layout, camera: camera), let words = Optional(model.runningHeadWords) {
            // Whichever side of the camera has the more room. A band with none beside it (the iPad's, reported across
            // the whole top) is no camera: the head stands in the page's own band (`pageFurniture`).
            let (start, end) = (room.lowerBound, room.upperBound)
            Text(words)
                .font(.caption)
                .foregroundStyle(model.theme.head)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: max(0, end - start), height: camera.height, alignment: .leading)
                .offset(x: start, y: camera.minY)
                // The sign-in tab stands in its place while it is up (`signInTabFrame`).
                .opacity(hidden || !model.pageReady || signInTabShows ? 0 : 1)
                .animation(.easeOut(duration: 0.25), value: hidden)
                // Quick enough to finish as a riffle's last leaf does (`riffleLeaves`).
                .animation(.easeOut(duration: 0.18), value: words)
                .allowsHitTesting(false)
                .accessibilityIdentifier("reader.runningHead")
                .accessibilityLabel(words)
            pageNumbers(pages: [layout.pageFrame], hidden: hidden, shown: !hidden && model.pageReady)
        } else {
            pageFurniture(layout: layout, hidden: hidden)
        }
    }

    /// The room beside the camera's band for the running head (`CameraBand.room`), clear of the folded "read on" tab,
    /// which hangs at the page's leading edge in this band. Nil when there is none.
    private func headRoom(layout: ReaderLayout, camera: CGRect) -> ClosedRange<CGFloat>? {
        let tab: CGFloat = model.aheadTab != nil && model.slipFolded && model.slip != nil ? 16 + 112 : 0
        return CameraBand.room(pageFrame: layout.pageFrame, camera: camera, leadingClear: tab)
    }

    /// A page number centred in the band under each page's words: the pages he sees, numbered through
    /// the book at this layout (`ScreenPageMap`). Until they're counted the slot says "Counting pages…",
    /// and a blank page (the unfold's verso, a chapter's last right page) has none.
    @ViewBuilder
    private func pageNumbers(pages: [CGRect], hidden: Bool, shown: Bool) -> some View {
        let band = model.textBand.bottom
        // Numbers for a different count of pages (the page reflowed into a spread or out of one, and its numbers
        // aren't asked for yet) don't fit these pages: the slot says it's counting until they do, never blank (gatefold#262).
        let fitting = model.screenNumbers.flatMap { $0.count == pages.count ? $0 : nil }
        if model.preferences.showsPageNumbers, let numbers = fitting {
            ZStack(alignment: .topLeading) {
                ForEach(Array(pages.enumerated()), id: \.offset) { i, r in
                    if let n = numbers[i] {
                        Text("\(n)")
                            .font(model.tabletBands.map { .system(size: $0.folioSize).monospacedDigit() } ?? .caption.monospacedDigit())
                            .foregroundStyle(model.theme.head)
                            .frame(width: r.width, height: band)
                            .offset(x: r.minX, y: r.maxY - band)
                            .accessibilityIdentifier("reader.pageNumber")
                    }
                }
            }
            .opacity(hidden || !model.pageReady ? 0 : 1)
            .animation(.easeOut(duration: 0.25), value: hidden)
            .allowsHitTesting(false)
        } else if model.preferences.showsPageNumbers, model.awaitingNumber, let first = pages.first, let last = pages.last {
            // Where the number will be, in its face and grey, a little fainter: one line under the
            // page (or centred under the spread). Drawn over the band, so the words never move.
            let r = first.union(last)
            Text("Counting pages…")
                .font(model.tabletBands.map { .system(size: $0.folioSize) } ?? .caption)
                .foregroundStyle(model.theme.head.opacity(0.7))
                .lineLimit(1)
                .frame(width: r.width, height: band)
                .offset(x: r.minX, y: r.maxY - band)
                .opacity(hidden ? 0 : 1)
                .animation(.easeOut(duration: 0.25), value: hidden)
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityLabel("Counting pages")
                .accessibilityIdentifier("reader.pageCounting")
                // `shown`: whether he can see it, whichever layer does the hiding (the spread's is outside).
                .onChange(of: shown, initial: true) { _, shown in
                    if LaunchOptions.isUITest, shown { model.countingShownProbe = true }
                }
        } else if LaunchOptions.isUITest, model.preferences.showsPageNumbers, model.screenLayout != nil {
            #if DEBUG
            // UI tests: the slot drawn with neither in it. Counted each time it is drawn so on a page he can see.
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onChange(of: shown, initial: true) { _, shown in
                    if shown { model.slotBlankProbe += 1 }
                }
            #endif
        }
    }

    /// Running heads and page numbers, the way a printed page carries them: quiet grey SF centred in
    /// the bands above and below the words. On a spread the left page is headed with the book, the
    /// right with the chapter; a single page with the chapter. A spread's numbers are two in a row.
    @ViewBuilder
    private func pageFurniture(layout: ReaderLayout, hidden: Bool) -> some View {
        let band = model.textBand
        let frame = layout.pageFrame
        let pages: [CGRect] = layout.gutter.map { g in
            [CGRect(x: frame.minX, y: frame.minY, width: g.midX - frame.minX, height: frame.height),
             CGRect(x: g.midX, y: frame.minY, width: frame.maxX - g.midX, height: frame.height)]
        } ?? [frame]
        let chapter = model.runningHeadWords
        let heads = pages.count == 2 ? [model.title, chapter] : [chapter]
        ZStack(alignment: .topLeading) {
            ForEach(Array(pages.enumerated()), id: \.offset) { i, r in
                Text(heads[i])
                    // The sign-in tab stands in the last page's head while it is up (`signInTabFrame`).
                    .opacity(i == pages.count - 1 && signInTabShows ? 0 : 1)
                    .font(model.tabletBands.map { .system(size: $0.headSize) } ?? .caption)
                    .foregroundStyle(model.theme.head)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: max(0, r.width - 96), height: band.top)
                    .offset(x: r.minX + 48, y: r.minY)
                    .accessibilityIdentifier(i == pages.count - 1 ? "reader.runningHead" : "reader.runningHead.book")
                    .accessibilityLabel(heads[i])
            }
            pageNumbers(pages: pages, hidden: false, shown: !hidden && model.pageReady)
        }
        .opacity(hidden || !model.pageReady ? 0 : 1)
        .animation(.easeOut(duration: 0.25), value: hidden)
        .animation(.easeOut(duration: 0.18), value: chapter)
        .allowsHitTesting(false)
    }

    private var catchUpTabShowing: Bool { model.aheadTab != nil && model.slipFolded && model.slip != nil }

    /// The Cloud wants him to sign in again, and the reader says so (`showsSignInSlip`).
    private var signInAsked: Bool {
        Self.showsSignInSlip(needsReconnect: app.needsReconnect != nil, later: signInLater, offerUp: model.slip != nil,
                             pageReady: model.pageReady, atTheEnd: model.endLeaf != nil)
    }
    /// The ask stands as a tab in the top margin: while he reads, with the controls down.
    private var signInTabShows: Bool { signInAsked && !model.chromeVisible }

    /// Where the sign-in tab stands while he reads (`SignInTabPlace`).
    private func signInTabPlace(layout: ReaderLayout, proxy: GeometryProxy, clearance: ChromeClearance, slipTop: CGFloat) -> (frame: CGRect, alignment: Alignment) {
        let camera = CameraBand.camera(in: occlusions(in: proxy))
        let at = SignInTabPlace.place(
            layout: layout, camera: camera, textTop: layout.pageFrame.minY + pageTopClearance(layout, clearance: clearance),
            headBand: model.textBand.top, scrolling: model.pageTurn == .scroll, screenWidth: proxy.size.width,
            slipTop: slipTop, tabHeight: SignInTab.height)
        return (at.frame, at.alignment == .leading ? .leading : .center)
    }
    private var statusBarHidden: Bool { !model.chromeVisible || coverScreen || catchUpTabShowing }

    func pageTopClearance(_ layout: ReaderLayout, clearance: ChromeClearance) -> CGFloat {
        PageSafeArea.textTopInset + layout.textTopClearance
    }

    /// The resolved layout, measured, with its first line clear of the status bar and camera.
    /// `bare` is a page with the status bar hidden: only then does the system report the page's own
    /// clearance (with the status bar up, the folded Duo's status column reaches twice as far down).
    /// `scrolling`: a scrolling page stays at the screen's top and carries the clearance for its text inset instead,
    /// so the text runs up to the top as it scrolls (`PageSafeArea.placing`).
    static func placed(_ input: LayoutInput, fontScale: Double, proxy: GeometryProxy, occlusions: [CGRect], bare: Bool, scrolling: Bool) -> ReaderLayout {
        let layout = measured(ReaderLayoutResolver.resolve(input), fontScale: fontScale)
        // The status column's taller report belongs to the status bar, which a bare page hides.
        let occlusions = occlusions.filter { $0.height <= 120 }
        let fresh = PageSafeArea.clearingTop(layout, safeTop: proxy.safeAreaInsets.top, occlusions: occlusions).pageFrame.minY - layout.pageFrame.minY
        let shift = PageTop.settled(fresh, known: bare && !occlusions.isEmpty, size: proxy.size, posture: layout.posture)
        // Only where nothing but the camera sits above the text: under a phone's status bar and island the
        // scrolling page keeps its place below them.
        return PageSafeArea.placing(layout, shift: shift, scrolling: scrolling && proxy.safeAreaInsets.top < 1)
    }

    private func ribbonX(_ layout: ReaderLayout, clearance: ChromeClearance) -> CGFloat {
        if let gutter = layout.gutter {
            return gutter.maxX + 6
        }
        return clearance.ribbonX(pageMaxX: layout.pageFrame.maxX, ribbonWidth: Ribbon.width)
    }

    /// The unfold itself is the host's: it swings a picture of the laid-out right page open from the
    /// spine once the spread is ready (`ReaderHostController.swingOpen`).
    private func unfold() {
        leafFolding = false
        leafOpacity = 0
    }

    private func fold() {
        model.postureLeavesProbe += 1
        leafFolding = true
        leafAngle = 0
        leafOpacity = 1
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.3)) { leafOpacity = 0 }
        } else {
            withAnimation(.easeIn(duration: 0.45)) { leafAngle = -70 }
            withAnimation(.easeIn(duration: 0.2).delay(0.3)) { leafOpacity = 0 }
        }
    }

    #if DEBUG
    /// Filming without a hinge: each ring (`notifyutil -p \(PostureBell.name)` in the simulator, or the
    /// `GatefoldPostureEvery` timer) moves to the next posture, folded → spread → tabletop → folded,
    /// through the same layout change a real hinge drives.
    private func turnPosture() {
        let cycle: [Posture] = [.single, .spread, .tabletop]
        let now = forced ?? .single
        let next = cycle[((cycle.firstIndex(of: now) ?? 0) + 1) % cycle.count]
        readerLog.notice("posture bell: \(now.rawValue, privacy: .public) → \(next.rawValue, privacy: .public)")
        // A real hinge's first movement holds a picture of the page before the window moves; the bell
        // does the same, and lets the posture change only once the picture is held.
        Task {
            if next == .spread { await model.host?.holdPage() }
            hinge = next == .tabletop ? .partiallyOpen(angleDegrees: 110) : .none
            model.noteHingeMoved()
            forced = next
        }
    }

    private func turnPostureOnTimer() async {
        PostureBell.listen()
        guard let every = LaunchOptions.postureEvery else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(every))
            guard !Task.isCancelled else { return }
            turnPosture()
        }
    }
    #endif

    /// Screenshots and films: flip the posture on a timer, as if the phone were opened.
    private func flipForFilming() async {
        if LaunchOptions.showEnd {
            try? await Task.sleep(for: .seconds(3))
            model.reachedEnd()
        }
        guard let after = LaunchOptions.flipAfter else { return }
        let before = forced
        try? await Task.sleep(for: .seconds(after))
        model.noteHingeMoved()
        forced = LaunchOptions.flipTo
        guard let back = LaunchOptions.flipBackAfter else { return }
        try? await Task.sleep(for: .seconds(back))
        model.noteHingeMoved()
        forced = before ?? .single
    }
}

/// A silk ribbon that drops onto the page when it's bookmarked: a two-step bounce and one sway,
/// and a light tap as it settles. Swipe it up to take it out.
extension ReaderScreen {
    /// The sign-in slip shows while the Cloud wants him to sign in again, once the page is up, unless he chose
    /// Later for this open, the InkPad's offer is up (one slip at a time) or the book is finished.
    static func showsSignInSlip(needsReconnect: Bool, later: Bool, offerUp: Bool, pageReady: Bool, atTheEnd: Bool) -> Bool {
        needsReconnect && !later && !offerUp && pageReady && !atTheEnd
    }
}

struct Ribbon: View {
    static let width: CGFloat = 20
    let isOn: Bool
    let color: Color
    var onRemove: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drops = 0
    @State private var lift: CGFloat = 0

    private struct Fall {
        var y: CGFloat = 0
        var sway: Double = 0
    }

    var body: some View {
        RibbonShape()
            .fill(color.gradient)
            .frame(width: Self.width, height: 46)
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            .keyframeAnimator(initialValue: Fall(), trigger: drops) { ribbon, fall in
                ribbon
                    .rotationEffect(.degrees(fall.sway), anchor: .top)
                    .offset(y: fall.y)
            } keyframes: { _ in
                KeyframeTrack(\.y) {
                    if reduceMotion {
                        LinearKeyframe(0, duration: 0.01)
                    } else {
                        LinearKeyframe(-60, duration: 0.01)
                        SpringKeyframe(6, duration: 0.22, spring: .snappy)
                        SpringKeyframe(-2, duration: 0.14)
                        SpringKeyframe(0, duration: 0.16)
                    }
                }
                KeyframeTrack(\.sway) {
                    if reduceMotion {
                        LinearKeyframe(0, duration: 0.01)
                    } else {
                        LinearKeyframe(0, duration: 0.2)
                        CubicKeyframe(3, duration: 0.16)
                        CubicKeyframe(-2, duration: 0.16)
                        CubicKeyframe(0, duration: 0.18)
                    }
                }
            }
            .offset(y: isOn ? min(0, lift) : -60)
            .opacity(isOn ? 1 : 0)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.3), value: isOn)
            .frame(width: 44, height: 60, alignment: .top)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { g in if abs(g.translation.height) > abs(g.translation.width) { lift = g.translation.height } }
                    .onEnded { g in
                        if g.translation.height < -24 { onRemove() }
                        withAnimation(.spring(duration: 0.3)) { lift = 0 }
                    },
                isEnabled: isOn
            )
            .allowsHitTesting(isOn)
            .offset(x: -12)
            .onChange(of: isOn) { _, on in if on { drops += 1 } }
            .accessibilityHidden(true)
    }
}

struct RibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.45))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// A book opened ahead of the tap: its page laid out exactly where the reader will show it, behind the
/// shelf, so the web view has loaded and painted by the time the cover is tapped.
struct WarmPage: View {
    let model: ReaderModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var hinge: HingeState = .none

    var body: some View {
        GeometryReader { proxy in
            let input = LayoutInput(containerSize: proxy.size, division: FoldReader.division(in: proxy), hinge: hinge, forced: LaunchOptions.forcedPosture,
                                    shown: model.layout.posture)
            let layout = ReaderScreen.placed(input, fontScale: model.preferences.fontScale, proxy: proxy, occlusions: FoldReader.occlusions(in: proxy), bare: false, scrolling: model.scrollsReflowable)
            ZStack(alignment: .topLeading) {
                if let host = model.hostController {
                    ReaderHostView(controller: host)
                        .frame(width: layout.pageFrame.width, height: layout.pageFrame.height)
                        .offset(x: layout.pageFrame.minX, y: layout.pageFrame.minY)
                }
            }
            .onChange(of: layout, initial: true) { _, new in
                model.hasFold = input.hasFold
                model.updateLayout(new, reason: .rotation)
            }
        }
        .ignoresSafeArea()
        .observingHinge($hinge)
        .onChange(of: colorScheme, initial: true) { _, scheme in
            let dark = scheme == .dark
            if model.systemIsDark != dark {
                model.systemIsDark = dark
                model.applyPreferences(reflow: false)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where a status column has been seen under the reader's controls (the open Duo held upright reports one only
/// while the status bar is up). Remembered per screen size across launches, so the status bar stays hidden with
/// the controls up there from the first frame, and never comes and goes with the column.
@MainActor
enum StatusColumn {
    struct Reading: Equatable {
        var taken: Bool
        var size: CGSize
    }
    /// What it remembers: the app's own; a test's own, for the test's task, so no suite reads another's (gatefold#989).
    final class Memory: @unchecked Sendable { // read and written on main only, through this main-actor enum
        let store: UserDefaults
        var seenSizes: Set<String>?
        init(store: UserDefaults) { self.store = store }
    }
    @TaskLocal static var memory = Memory(store: .standard)
    private static let defaultsKey = "GatefoldStatusColumnSizes"

    private static func key(_ size: CGSize) -> String { "\(Int(size.width))x\(Int(size.height))" }
    private static var sizes: Set<String> {
        if let seen = memory.seenSizes { return seen }
        let stored = Set(memory.store.stringArray(forKey: defaultsKey) ?? [])
        memory.seenSizes = stored
        return stored
    }

    static func seen(at size: CGSize) -> Bool { sizes.contains(key(size)) }

    /// Only while Gatefold is in front: iOS lays it out again at passing sizes for the app switcher (`PageTop`).
    static func saw(at size: CGSize, active: Bool = UIApplication.shared.applicationState == .active) {
        guard active, size.width > 0, size.height > 0, !seen(at: size) else { return }
        var all = sizes
        all.insert(key(size))
        memory.seenSizes = all
        memory.store.set(all.sorted(), forKey: defaultsKey)
    }

    /// A clean start (`-GatefoldReset`).
    static func forgetEverything() {
        memory.seenSizes = []
        memory.store.removeObject(forKey: defaultsKey)
    }
}

/// The system reports the camera a moment after the first frame, and moving the page then repaginates
/// the book mid-open. The clearance for each screen size is remembered across launches and settled once
/// per launch, so the page is placed right on its first frame and never moves under the reader.
@MainActor
enum PageTop {
    /// What it remembers: the app's own; a test's own, for the test's task, so no suite reads another's (gatefold#989).
    final class Memory: @unchecked Sendable { // read and written on main only, through this main-actor enum
        let store: UserDefaults
        var settledShift: [String: CGFloat] = [:]
        init(store: UserDefaults) { self.store = store }
    }
    @TaskLocal static var memory = Memory(store: .standard)
    private static let defaultsKey = "GatefoldPageTopShift"

    /// The clearance a bare page last reported at this size, settled once per launch.
    static func settled(_ fresh: CGFloat, known: Bool, size: CGSize, posture: Posture,
                        active: Bool = UIApplication.shared.applicationState == .active) -> CGFloat {
        let key = "\(Int(size.width))x\(Int(size.height))-\(posture.rawValue)"
        var stored = memory.store.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        let remembered = stored[key]
        // Only a reading he could be looking at is remembered: once Gatefold leaves, iOS lays it out
        // again for the app switcher (status bar up, transient sizes), and remembering that cut the next
        // launch's pages a line shorter than the ones he read, so a reopen landed before his page.
        if known, active, remembered != Double(fresh) {
            stored[key] = Double(fresh)
            memory.store.set(stored, forKey: defaultsKey)
        }
        if let done = memory.settledShift[key] { return done }
        if let remembered {
            memory.settledShift[key] = CGFloat(remembered)
            return CGFloat(remembered)
        }
        if known { memory.settledShift[key] = fresh }
        return fresh
    }

    /// A new launch: what this one settled on is forgotten, what it remembered is kept.
    static func forgetLaunch() { memory.settledShift = [:] }

    /// A clean start (`-GatefoldReset`): nothing settled and nothing remembered.
    static func forgetEverything() {
        memory.settledShift = [:]
        memory.store.removeObject(forKey: defaultsKey)
    }
}

extension LayoutInput {
    /// A device with a hinge or a fold (or a posture the bell or a test forces) opens and shuts like a book; one
    /// without only turns, and a turn fades between whole pages (gatefold#537).
    var hasFold: Bool { hinge != .none || division != nil || forced != nil }
}

#if DEBUG
/// UI tests only: how many times the shelf's scrolling content was built (`ShelfBuilds`), read under the reader by
/// `ReopenPictureTurnUITests`. Its own view, so the count changing updates only this.
private struct ShelfBuildsProbe: View {
    var body: some View {
        Text("shelf builds")
            .font(.system(size: 1))
            .opacity(0.01)
            .accessibilityIdentifier("reader.shelfBuilds")
            .accessibilityValue("\(ShelfBuilds.shared.count)")
            .allowsHitTesting(false)
    }
}
#endif

#if DEBUG
/// Probe only: a bare UISearchTextField.
private struct ProbeSearchField: UIViewRepresentable {
    func makeUIView(context: Context) -> UISearchTextField { UISearchTextField() }
    func updateUIView(_ field: UISearchTextField, context: Context) {}
}
#endif

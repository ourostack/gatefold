import GatefoldCore
import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let c = ThemePalette.components(hex)
        self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: opacity)
    }

    /// The ribbon: Gatefold's one accent, the colour of a silk bookmark.
    static let ribbon = Color("AccentColor")
    /// Labels on a ribbon-coloured fill: white on the light ribbon, ink on the dark one (4.5:1 both).
    static let onRibbon = Color(light: Brand.light.onRibbon, dark: Brand.dark.onRibbon)
    /// The room: plain white by day, true black by night, so the covers are the only colour on screen.
    static let paper = Color(light: 0xFFFFFF, dark: 0x000000)
    static let ink = Color(light: 0x1D1D1F, dark: 0xF5F5F7)
    /// Secondary words: neutral grey (5.1:1 light, 7.3:1 dark; deeper under Increase Contrast).
    static let secondaryInk = Color(light: 0x6E6E73, dark: 0x98989D, highContrastLight: 0x515154, highContrastDark: 0xAEAEB2)
    /// A step of structure without a warm pixel: inset fields, empty-cover cloth, grouped rows.
    static let surface = Color(light: 0xF2F2F7, dark: 0x1C1C1E)
    /// A line instead of a box.
    static let hairline = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.08) })

    init(light: UInt32, dark: UInt32, highContrastLight: UInt32? = nil, highContrastDark: UInt32? = nil) {
        self.init(uiColor: UIColor { traits in
            let high = traits.accessibilityContrast == .high
            let isDark = traits.userInterfaceStyle == .dark
            let hex = isDark ? (high ? highContrastDark ?? dark : dark) : (high ? highContrastLight ?? light : light)
            let c = ThemePalette.components(hex)
            return UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
        })
    }
}

/// Quiet words (`QuietInk`): black by day and white by night at the least opacity that reads at 4.5:1 on every panel's
/// glass and on the shelf, and more under Increase Contrast. In place of `.secondary`, which read 2.9:1 to 3.9:1 there.
struct QuietStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> some ShapeStyle {
        let dark = environment.colorScheme == .dark
        return (dark ? Color.white : Color.black)
            .opacity(QuietInk.opacity(dark: dark, increased: environment.colorSchemeContrast == .increased))
    }
}

extension ShapeStyle where Self == QuietStyle {
    static var quiet: QuietStyle { QuietStyle() }
}

extension UIColor {
    /// A field's prompt in quiet words: on the field's own fill, which is lighter than the glass by night.
    static let quietPrompt = UIColor { traits in
        let dark = traits.userInterfaceStyle == .dark, high = traits.accessibilityContrast == .high
        let opacity = dark ? (high ? QuietInk.nightIncreased : QuietInk.nightPrompt) : QuietInk.opacity(dark: false, increased: high)
        return UIColor(white: dark ? 1 : 0, alpha: opacity)
    }
}

extension ReaderTheme {
    var background: Color { Color(hex: palette.background) }
    var text: Color { Color(hex: palette.text) }
    var accent: Color { Color(hex: palette.accent) }
    /// Running heads and page numbers.
    var head: Color { Color(hex: palette.head) }
    var uiBackground: UIColor {
        let c = ThemePalette.components(palette.background)
        return UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
    }
    var colorScheme: ColorScheme { palette.isDark ? .dark : .light }
    /// Labels on an accent-filled button: white or ink, whichever reads better on this accent.
    var onAccent: Color { Color(hex: palette.onAccent) }
}

extension EnvironmentValues {
    /// The reader's glass is tinted with the page colour, so it stays calm over text.
    @Entry var glassTint: Color? = nil
}

extension View {
    /// Liquid Glass, tinted when the reader asks for it.
    func readerGlass<S: Shape>(_ tint: Color?, interactive: Bool = false, in shape: S) -> some View {
        let base: Glass = tint.map { Glass.regular.tint($0) } ?? .regular
        return glassEffect(interactive ? base.interactive() : base, in: shape)
    }
}

/// A square button's or badge's squircle, never a circle (Ari, 2026-11-20: "squircle ONLY"). A continuous corner
/// reaches 1.528 times its radius along each edge, so one of half the side closes the square into a circle; this one
/// reaches half the side, as web's `corner-shape: squircle` box does (Ouro UI for Apple's `OuroChoiceMetrics.boxRadius`).
struct Squircle: Shape {
    static let continuousCornerReach: CGFloat = 1.528
    /// The corner radius of a squircle `side` points square.
    static func radius(side: CGFloat) -> CGFloat { side / 2 / continuousCornerReach }

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: Self.radius(side: min(rect.width, rect.height)), style: .continuous).path(in: rect)
    }
}

/// A book's cover, a squircle: continuous corners, tighter at the spine (the leading edge) than at the fore-edge, as a
/// bound book's are. Every cover Gatefold shows, made or real, is clipped to it: on the shelf, in a catalog row, and on
/// the reader's opening and end leaf. Ouro UI has no cover radius of its own, so this is the one.
struct CoverShape: Shape {
    static let spine: CGFloat = 3
    static let foreEdge: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let (spine, fore) = (Self.spine, Self.foreEdge)
        return UnevenRoundedRectangle(topLeadingRadius: spine, bottomLeadingRadius: spine, bottomTrailingRadius: fore, topTrailingRadius: fore, style: .continuous)
            .path(in: rect)
    }
}

extension Font {
    /// Chrome titles: SF, like the rest of the room. Serif lives in the book.
    static func display(_ style: Font.TextStyle, weight: Font.Weight = .bold) -> Font {
        .system(style, design: .default, weight: weight)
    }
    /// The one serif moment: the Gatefold wordmark and titles printed on generated covers (New York).
    static func wordmark(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

/// Timing shared by every transition, so the app moves with one hand.
enum Motion {
    static let open = Animation.spring(duration: 0.35, bounce: 0)
    static let chrome = Animation.easeOut(duration: 0.2)
    static let reflow = Animation.easeInOut(duration: 0.25)
    static let banner = Animation.spring(duration: 0.45, bounce: 0.18)
}

/// The UI-test and screenshot switches. All DEBUG-only except reading defaults that are harmless.
enum LaunchOptions {
    private static var defaults: UserDefaults { .standard }

    static var isUITest: Bool { defaults.bool(forKey: "GatefoldUITest") }
    /// UI tests only: the page's selection reaches Readium's script late, after the finger has lifted, as on a loaded
    /// runner (`ReaderJS.lateSelection`; gatefold run 46503733158): never with `-GatefoldLateSelection YES`, or this many
    /// ms late with `-GatefoldLateSelectionMs`. Nil: on time.
    static var lateSelectionMs: Int? {
        guard isUITest else { return nil }
        let ms = defaults.integer(forKey: "GatefoldLateSelectionMs")
        return ms > 0 ? ms : defaults.bool(forKey: "GatefoldLateSelection") ? 0 : nil
    }
    /// UI tests only: WebKit's long press as a loaded runner's first press met it (main run 47035371719). With
    /// `-GatefoldDropLongPress YES` it is dropped: the page's selection recognizers (the loupe and its refinement) are
    /// switched off, so a press selects nothing while the glass still times it. With `-GatefoldDropLongPress late`
    /// they stay on and main is held `droppedPressHoldMs` as WebKit's press begins, past the lift, as WebKit's take of
    /// first responder held it (probe run 47082982285). With `-GatefoldDropLongPress unheard` it is dropped and the
    /// reader finds none of the recognizers, as on an iOS that renamed them. With `-GatefoldDropLongPress lateUnstamped`
    /// main is held as with `late`, and the reader doesn't note that WebKit's press began: its selection comes with no
    /// menu and the reader's own decision leaves it, as on main run 47317088908 (`PressRecovery.postcheck`). Nil, the
    /// default: WebKit's recognizers are left alone.
    enum DroppedPress { case dropped, unheard, late, lateUnstamped }
    static var dropLongPress: DroppedPress? {
        guard isUITest else { return nil }
        switch defaults.string(forKey: "GatefoldDropLongPress") {
        case "late": return .late
        case "lateUnstamped": return .lateUnstamped
        case "unheard": return .unheard
        case "YES", "1", "true": return .dropped
        default: return nil
        }
    }
    /// How long the late press holds main: 900 ms, or `-GatefoldDroppedPressHoldMs <ms>` (UI tests only).
    static var droppedPressHoldMs: Int {
        let ms = isUITest ? defaults.integer(forKey: "GatefoldDroppedPressHoldMs") : 0
        return ms > 0 ? ms : 900
    }

    /// UI tests only: the hidden posture switches at the page's top centre. Only a test that walks the
    /// postures asks for them: anywhere else a tap in the page's top margin (a review driver's, gatefold#303)
    /// landed on the spread switch and laid a one-page screen out as two columns for the rest of the open.
    static var postureSwitches: Bool { isUITest && defaults.bool(forKey: "GatefoldPostureSwitches") }
    /// Tests only: an element listing every animation running in the app's windows (`app.animations`), on the shelf
    /// and in the reader, read as the test reads it.
    static var animationCensus: Bool { isUITest && defaults.bool(forKey: "GatefoldAnimationCensus") }
    /// UI tests only: a second after the test's first touch the app strands XCTest's count of open UIKit animations as UIKit did in the Search
    /// sheet in main runs 46643836298 and 46676547102: one block animation started twice, stopped once, and its layer
    /// freed (`ViewAnimationLedger.strandOne`, gatefold#856).
    static var strandAnIdleCount: Bool { isUITest && defaults.bool(forKey: "GatefoldStrandAnIdleCount") }
    /// UI tests only: the Cloud's covers never arrive, so every cloud book on the shelf shows its pending cover.
    static var holdCovers: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldCovers") }
    /// UI tests only: main's stack is profiled from launch until the launch's 5 s after the first frame are over, and
    /// `launch.mainDecode` says how long of it main spent decoding a JPEG (`OwnLaunchWork`, `WarmLaunchCoversUITests`).
    static var launchProfile: Bool { isUITest && defaults.bool(forKey: "GatefoldLaunchProfile") }
    /// UI tests only: the shelf's sync line says it is checking the Cloud for as long as the app runs.
    static var holdSyncCheck: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldSyncCheck") }
    /// UI tests only: `reader.columns` reports the web view's own count of the text columns on screen.
    static var columnsProbe: Bool { isUITest && defaults.bool(forKey: "GatefoldColumnsProbe") }
    /// UI tests only: the reader is told of a status column at its top trailing corner (144 x 82 pt) while the status
    /// bar is up, and of nothing covered while it is hidden, in place of the screen's own report: what the open Duo
    /// held upright reports, so the reader's answer to it is tested without a hinge (`DuoLayoutUITests`).
    static var fakeStatusColumn: Bool { isUITest && defaults.bool(forKey: "GatefoldStatusColumn") }
    /// UI tests only: `reader.lineFrames` lists where every line of text on screen stands, in window points.
    static var lineFramesProbe: Bool { isUITest && defaults.bool(forKey: "GatefoldLineFramesProbe") }
    /// UI tests only: the app ends itself this many seconds after it first comes to the front
    /// (`-GatefoldEndAfterSeconds`), as a crash would, without a crash report: `DeadAppUITests` checks that a wait on
    /// the reader stops at once when the app is gone. Nil: it never does.
    static var endsAfterSeconds: Double? {
        let seconds = isUITest ? defaults.double(forKey: "GatefoldEndAfterSeconds") : 0
        return seconds > 0 ? seconds : nil
    }
    static var resetState: Bool { defaults.bool(forKey: "GatefoldReset") }
    static var skipWelcome: Bool { defaults.bool(forKey: "GatefoldSkipWelcome") }
    /// Measure a cold open: no book is opened ahead of the tap and WebKit isn't started early. Also the
    /// shelf's screenshot, whose CI simulator stopped answering under the hidden pages' WebKit (gatefold#150).
    static var noWarm: Bool { defaults.bool(forKey: "GatefoldNoWarm") }
    /// UI tests only: when the web warm-up starts (`WebWarmup.Start`): `launch`, `quiet` or `none`; the app's own
    /// choice otherwise. For measuring the launch's holds against the first chapter's wait (`LaunchWarmupUITests`).
    static var webWarmup: WebWarmup.Start? {
        guard isUITest else { return nil }
        return defaults.string(forKey: "GatefoldWebWarmup").flatMap(WebWarmup.Start.init(rawValue:))
    }
    /// UI tests only: an open doesn't wait for the warm page after its parse (`WebWarmup.untilUpForOpen`): its first
    /// spread takes the warm web view as it is. One arm of the measurement that chose the wait (gatefold#94).
    static var openTakesWarmEarly: Bool { isUITest && defaults.bool(forKey: "GatefoldOpenTakesWarmEarly") }
    /// UI tests only: no chapter is kept ready beside the page (`ReaderHostController.prepareNextChapter`), as before
    /// it, so `HitchUITests` can time crossings and frames both ways on one runner.
    static var noChapterKeptReady: Bool { isUITest && defaults.bool(forKey: "GatefoldNoChapterKeptReady") }
    /// UI tests only: no book opens behind the shelf, as on a shelf with no book of Reading Now on the device; the
    /// web warm-up still runs.
    static var noWarmReaders: Bool { isUITest && defaults.bool(forKey: "GatefoldNoWarmReaders") }
    /// UI tests only: the shelf's index is decoded this many ms late (`IndexLoad`), as on a library large enough that a
    /// reopen reads his book's record before the decode is done (`LibraryStore.record`).
    static var holdIndexDecodeMs: Int? {
        guard isUITest else { return nil }
        let ms = defaults.integer(forKey: "GatefoldHoldIndexDecodeMs")
        return ms > 0 ? ms : nil
    }
    /// UI tests only: the app's Metal shader cache is cleared before anything draws, as after an install, so the curl's
    /// pipelines are built again (`ShaderCache`, `FirstTurnUITests`).
    static var clearMetalCache: Bool { isUITest && defaults.bool(forKey: "GatefoldClearMetalCache") }
    /// UI tests only: a name for this launch in the log's launch lines.
    static var launchLabel: String? { isUITest ? defaults.string(forKey: "GatefoldLaunchLabel") : nil }
    /// ` (launch <label>)`, or nothing.
    static var launchLabelSuffix: String { launchLabel.map { " (launch \($0))" } ?? "" }
    /// Films only: the spread's pages stay unpainted for this many seconds as the unfold swings, as on
    /// a busy device, to show the old page holding until they paint.
    /// Tests only: every reflow's restore hangs after laying out, as a cold iPad's could; the page must still show.
    static var stallReflow: Bool { defaults.bool(forKey: "GatefoldStallReflow") }
    /// Tests only: with `stallReflow`, the 12 s watchdog leaves the held page under its cover, so a test's tap meets the
    /// hidden page however long XCTest takes to deliver it. Main's App run 46632243878 (ipad-taps-rest) delivered its tap
    /// 8 s after the hold, and the watchdog had shown the page 0.9 s before it arrived.
    static var holdReflowWatchdog: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldReflowWatchdog") }
    /// Tests only: the first new look's reflow (the switch to Scroll) never has its first script back, so the 12 s
    /// watchdog shows the page and starts the reflow again; the restart's script answers. As on main's starved iPad
    /// (run 46300269134), where six swipes after that restart moved nothing.
    static var stallFirstScript: Bool { isUITest && defaults.bool(forKey: "GatefoldStallFirstScript") }
    /// Tests only: once the 12 s watchdog first starts a reflow again, the page on screen stops answering its scripts, as
    /// if its web content process were suspended, until that page leaves the reader. Gatefold#1037: the restart's first
    /// script never came back, and the reader sat silent under it for 7 minutes.
    static var mutePageOnRestart: Bool { isUITest && defaults.bool(forKey: "GatefoldMutePageOnRestart") }
    /// Tests only: the first reflow after his first move waits 120 s for its page to answer its first script, as
    /// CI's landscape spread did while its chapter loaded (gatefold#94, #133); every restore of it waits.
    static var slowRestorePage: Bool { isUITest && defaults.bool(forKey: "GatefoldSlowRestorePage") }
    /// Tests only: each jump of a reflow's restore lands on the page before his, as on the starved Duo whose text-size
    /// change left the restore's budget spent on the page before his (gatefold#686). The landing after the budget
    /// (`RestoreLanding.landLate`) is not made short.
    static var restoreLandsShort: Bool { isUITest && defaults.bool(forKey: "GatefoldRestoreLandsShort") }
    /// Tests only: a new column count reaches Readium only once the reflow's restore has finished, so Readium lays
    /// the page out again after the restore's verdict every time, as CI's loaded iPad did turned back upright: it
    /// kept its own place, a page before or after his (merge-queue runs 44355208879, 44371614305 and 44378147938,
    /// gatefold#482).
    static var lateColumns: Bool { isUITest && defaults.bool(forKey: "GatefoldLateColumns") }
    /// Tests only, with `lateColumns`: the held columns reach Readium 3 s after their release, not at once, and the
    /// reader takes his place from the page as they are on their way, as a reopen's first capture did in round 2 of
    /// main's App run 46525758732 (ReopenAfterControlsUITests:223): it read the first words of the page still laid out
    /// in one column, 963 characters before his, and kept them as his place.
    static var captureWhileColumnsLate: Bool { isUITest && defaults.bool(forKey: "GatefoldCaptureWhileColumnsLate") }
    /// Tests only: once a launch, just after a restore has placed the page, the page goes to its file's start, as a
    /// reopen's did in gatefold#780's reds (main's App run 46428376091: put back on his spread, then on the file's first).
    static var slipToFileStart: Bool { isUITest && defaults.bool(forKey: "GatefoldSlipToFileStart") }
    /// Tests only: after each restore's moves on a spread, the scroll view is left a spread before his, as Real unfold's
    /// scroll view lagged the page's script at 0.47 (main run 47455350788).
    static var screenLagsPlace: Bool { isUITest && defaults.bool(forKey: "GatefoldScreenLagsPlace") }
    /// Tests only, with `slowRestorePage`: the page shown unsettled is noted as Readium names it and never by
    /// its words, as on a device whose page scripts wait on the stalled install too (gatefold#133).
    static var shownPageWithoutWords: Bool { isUITest && defaults.bool(forKey: "GatefoldShownPageWithoutWords") }
    /// Tests only, with `shownPageWithoutWords`: the page shown unsettled is noted at the place his last write
    /// kept, as when Readium reports no new location while the restore stalls (CI 43075159905, gatefold#133);
    /// otherwise the runner's layout decides whether it is that place or the boundary before it.
    static var shownPageAtHisPlace: Bool { shownPageWithoutWords && defaults.bool(forKey: "GatefoldShownPageAtHisPlace") }
    /// Tests only: the page answers none of the app's scripts for this many looks (50 ms each) after the reader
    /// opens, as CI's starved iPad did for over 14 s after a reopen's chapter loaded (run 43291536110, gatefold#310).
    static var stallOpenScriptsLooks: Int? {
        guard isUITest, defaults.object(forKey: "GatefoldStallOpenScripts") != nil else { return nil }
        return defaults.integer(forKey: "GatefoldStallOpenScripts")
    }
    /// Tests only: the open's own reveal never comes, so only the cover's cap lifts it (OpenLiftUITests). A page that
    /// answers none of the app's scripts still answered the reveal's ready ask, and its load at 9.4 s beat the cap
    /// (main run 47324622017, ipad-place-rest).
    static var holdOpenReveal: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldOpenReveal") }
    /// Tests only: the reading order's chapter at this index never answers its counter's first look, as a counter
    /// on CI's starved iPad stopped hearing back mid-count and Emma was never counted at the larger size
    /// (run 43462511882, gatefold#378). It answers again once that counter is taken out of the reader.
    static var stallCounterChapter: Int? {
        guard isUITest, defaults.object(forKey: "GatefoldStallCounterChapter") != nil else { return nil }
        return defaults.integer(forKey: "GatefoldStallCounterChapter")
    }
    /// Tests only, with `shownPageWithoutWords`: at the watchdog the page's span on screen goes unread and Readium
    /// still names the page from before the rotation, his kept place, as on CI's runs 43321734349 and 43370826599
    /// (gatefold#346); unlike `shownPageAtHisPlace`, the screen can be read again as he leaves.
    static var shownSpanLate: Bool { shownPageWithoutWords && defaults.bool(forKey: "GatefoldShownSpanLate") }
    /// Tests only: a book opened on a place with no words opens on its chapter's start, as a reopen whose
    /// stalled restore settled there did on CI (gatefold#250); the saved place itself is unchanged.
    static var reopenOnChapterStart: Bool { isUITest && defaults.bool(forKey: "GatefoldReopenOnChapterStart") }
    /// Tests only: a book opened on a place with his words is handed to Readium at its chapter's start, so only the
    /// open's settle on his words can bring him back, as when CI's starved iPad put a reopen 6 pages before his
    /// words (gatefold#373); the saved place itself is unchanged.
    static var reopenOffHisWords: Bool { isUITest && defaults.bool(forKey: "GatefoldReopenOffHisWords") }
    /// Debug only: a jump's chapter counts as still loading (Readium's spinner up) for this many looks,
    /// so a test can hold the load open as a slow device does and watch the veil (#38).
    static var holdChapterLoadLooks: Int? { defaults.object(forKey: "GatefoldHoldChapterLoad") == nil ? nil : defaults.integer(forKey: "GatefoldHoldChapterLoad") }
    /// UI tests only: the first turn's page beneath counts as still loading (Readium's spinner up) for this many looks,
    /// as a new chapter's page process can take most of a minute to start on CI's simulator (gatefold#783, #94). A turn's
    /// wait reads it twice a look, so 2200 holds about 1100 of the turn's 1200 looks; past 2400 the hold outlasts that
    /// wait and spills into later reads of the load.
    static var holdFirstTurnLoadLooks: Int? {
        isUITest && defaults.object(forKey: "GatefoldHoldFirstTurnLoad") != nil ? defaults.integer(forKey: "GatefoldHoldFirstTurnLoad") : nil
    }
    /// UI tests only: a jump of his to a place (the scrubber) is never sent to the page, as a chapter that
    /// never finishes loading: Readium never reports it, and he leaves on the page before (gatefold#279).
    static var holdJumpSends: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldJumpSends") }
    /// UI tests only: a turn's place write never lands (it holds after reading his words, before it maps its
    /// position), as on a device that suspends or ends Gatefold a moment after he leaves, before the write it
    /// had under way lands (gatefold#301). Other writes (the launch jump's) land as ever.
    static var holdTurnWrites: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldTurnWrites") }
    /// UI tests only: once his first turn has landed, every chapter that loads lays its page out this many seconds
    /// after it has loaded (`BookStyle.layingOutLate`), as on CI's starved iPad, where a turn back into the chapter
    /// before went to its end while its columns were not laid out yet and landed on its first page (main's run
    /// 46211919223, gatefold#586). The open's own chapter lays out as ever.
    static var lateLayout: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldLateLayout") != nil else { return nil }
        return defaults.double(forKey: "GatefoldLateLayout")
    }
    /// UI tests only: as `lateLayout`, but each chapter lays out the first half of its paragraphs as it loads and the rest
    /// this many seconds after (`BookStyle.layingOutParagraphsLate`): the page is never bare, and a load sent to the
    /// chapter's end finds its first page there (gatefold#586).
    static var lateParagraphs: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldLateParagraphs") != nil else { return nil }
        return defaults.double(forKey: "GatefoldLateParagraphs")
    }
    /// UI tests only: the refused-jumps probe's steps, made by the app once the opened page shows. "0.3@0,0.7@0.15" is a
    /// scrubber jump to 0.3 at once and one to 0.7 0.15 s later, each made without waiting for the one before, as two quick
    /// scrubs are; "turn@0" is a tap's turn forward. A jump made while Readium is still busy with the one before, or with
    /// the turn, is refused (`RefusedJumps`).
    static var probeJumps: String? { isUITest ? defaults.string(forKey: "GatefoldProbeJumps") : nil }
    /// UI tests only: his jump with this number (1 for his first since the open, counting every jump of his Readium is
    /// sent) finds Readium busy until its limit: each send is refused, as Readium refuses a go while it loads, so the jump
    /// gives up (`RefusedJumps`) however fast the runner. Readium itself refuses only while busy, which a fast runner
    /// can leave no room for.
    static var readiumBusyForJump: Int? {
        guard isUITest, defaults.object(forKey: "GatefoldReadiumBusyForJump") != nil else { return nil }
        return defaults.integer(forKey: "GatefoldReadiumBusyForJump")
    }
    /// UI tests only: once the opened page shows, every chapter the page asks for is served this many seconds late, as on
    /// a starved runner, so a jump into another chapter keeps Readium busy that long.
    static var slowChapterSeconds: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldSlowChapterSeconds") != nil else { return nil }
        return defaults.double(forKey: "GatefoldSlowChapterSeconds")
    }
    /// UI tests only: each book's second chapter in its reading order (the first past the cover) is served only this
    /// many seconds after the reader's first turn has landed, so the first turn into it outlasts the turn's own wait and
    /// lands while it loads, as on CI's starved iPad, where that chapter's page had no words for over 3 minutes (App run
    /// 46504895029, gatefold#94).
    static var holdNextChapterSeconds: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldNextChapterSeconds") != nil else { return nil }
        return defaults.double(forKey: "GatefoldHoldNextChapterSeconds")
    }
    /// UI tests only, with `holdNextChapterSeconds`: only this many of the held chapter's requests are held, the first
    /// ones; the ones after are served at once, so a fresh page made for a request that was never answered loads.
    /// Absent, every request for it is held.
    static var holdNextChapterLoads: Int? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldNextChapterLoads") != nil else { return nil }
        return defaults.integer(forKey: "GatefoldHoldNextChapterLoads")
    }
    /// UI tests only: each book's second chapter in its reading order (the first past the cover) needs a picture the
    /// server holds for good, so its load stands still after its document was answered, as load 14 did for 15 minutes on
    /// main's iPad (run 46657121020, gatefold#858). This many of its loads are held: 1, its own, and its fresh page
    /// loads; 2, its fresh page's too (`BookOpener.FrozenPicture`).
    static var freezeNextChapterLoads: Int? {
        guard isUITest, defaults.object(forKey: "GatefoldFreezeNextChapterLoads") != nil else { return nil }
        return defaults.integer(forKey: "GatefoldFreezeNextChapterLoads")
    }
    /// UI tests only: a brush's leaf waits a second before it lays back, so Readium has reported the page beneath, and
    /// Readium's reports for the second after it lays back are lost: the report of the page put back never comes, as on
    /// main's starved iPad (run 46302878010: the place stayed on the page beneath while the page he sees was put back).
    static var loseLayBackReport: Bool { isUITest && defaults.bool(forKey: "GatefoldLoseLayBackReport") }
    /// UI tests only: for this many seconds after a brush's leaf begins to lay back, the page's words read as the page
    /// beneath's, and the web view's scroll view as still on that page. Main's iPad did that for 650 ms (run 46643836298):
    /// Readium reported his page put back, its words were read off the page beneath, and the scroll view came back with
    /// no report after it (gatefold#855).
    static var holdLayBackScroll: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldLayBackScroll") != nil else { return nil }
        return defaults.double(forKey: "GatefoldHoldLayBackScroll")
    }
    /// UI tests only, with `holdLayBackScroll`: for this many seconds after the scroll view is back on his page, the
    /// page's own script still sees itself on the page beneath, so its words read as that page's. Main's iPad did that
    /// (run 46805826419): the scroll view came back 593 ms after the lay-back, and the page, asked then, still answered
    /// that it was at 1800 pt, the page beneath, not at 900.
    static var holdLayBackPage: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldLayBackPage") != nil else { return nil }
        return defaults.double(forKey: "GatefoldHoldLayBackPage")
    }
    /// UI tests only: each page loses its script's first report to Readium of a place past the page's start, as main's
    /// iPad lost the report of a reopen's move after its load (App run 46643836298: the page on chapter XL, 0.78 into its
    /// file, and Readium still naming the file's start). "YES" drops it; a number reports that progression instead, so
    /// Readium names a stale place partway through the file. Nil when off.
    /// UI tests only: from his first tap's turn on, the page's reports of where it is never reach Readium, so Readium goes
    /// on naming the page he turned from while the page beneath is shown (gatefold#866: App run 46635087840's leave saved
    /// Readium's place, the page before the one his last turn showed).
    static var loseTurnReport: Bool { isUITest && defaults.bool(forKey: "GatefoldLoseTurnReport") }
    static var loseMoveReport: String? {
        guard isUITest, let value = defaults.string(forKey: "GatefoldLoseMoveReport"), value != "NO" else { return nil }
        return value
    }
    /// UI tests only, with `loseMoveReport`: the page's lost reports stay lost after the lift's stand-in asks again, so
    /// Readium names the file's start under his page until his next move, as it did until he moved in App run
    /// 46643836298 (gatefold#1177).
    static var moveReportLostForGood: Bool { isUITest && defaults.bool(forKey: "GatefoldMoveReportLostForGood") }
    /// UI tests only, with `loseMoveReport`'s stale place: the stale report is held from Readium until the restore's cover
    /// waits for it, so that wait always runs, and as it begins the open's cover is forced ready, as the forced reveal did
    /// on main run 47051996225 when the first chapter took 7.9 s. Without the hold, the stale report reached Readium
    /// before the restore laid out, there was no wait, and the order never came (verify run 47075089211).
    static var forceRevealDuringStaleWait: Bool { isUITest && defaults.bool(forKey: "GatefoldForceRevealDuringStaleWait") }
    /// UI tests only: the open's cover cap, in seconds, in place of its 11.5 s. CI's runner holds a chapter request 6 to
    /// 9.5 s before it reaches the server (gatefold#94), which puts the first page right at the cap: a test of the lift
    /// the page's ready answer makes (OpenLiftUITests) saw 5 of 6 upright opens forced at it (verify run 47300974360).
    static var coverCapSeconds: Double? {
        guard isUITest else { return nil }
        let seconds = defaults.double(forKey: "GatefoldCoverCap")
        return seconds > 0 ? seconds : nil
    }
    /// UI tests only, with `forceRevealDuringStaleWait`: the held stale report is let go this many seconds after the
    /// wait begins, so the open's forced cover has lifted well before Readium names any place. Main run 47094027092's
    /// test read `reader.namedAtLift` as that cover lifted, before the wait (402 ms on #967's verify) had set it.
    static var staleReportLetGoAfter: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldStaleReportLetGoAfter") != nil else { return nil }
        return defaults.double(forKey: "GatefoldStaleReportLetGoAfter")
    }
    /// UI tests only: the open's cover stays this many seconds after the page is ready, so the page's first place is
    /// taken (`reader.anchorCheck` reads "ready") well before the cover lifts, as on main run 47153574164, where the
    /// launch jump held the cover 7 s past that and a test's turn tap landed on the cover and brought up the controls.
    static var holdOpeningCover: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldOpeningCover") != nil else { return nil }
        return defaults.double(forKey: "GatefoldHoldOpeningCover")
    }
    /// UI tests only: the book's contents grow to this many entries, each chapter followed by sections of its own
    /// ("Section 2" ...), at the chapter's place, so a test can open the Contents of a long book from a short one
    /// (`ContentsOpenUITests`). Nil: the book's own contents.
    static var syntheticContents: Int? {
        guard isUITest else { return nil }
        let n = defaults.integer(forKey: "GatefoldSyntheticContents")
        return n > 0 ? n : nil
    }
    /// UI tests only: a reopen's picture of his page stays at least this many seconds after the page is ready, so a test
    /// that turns the iPad under it judges the picture through the turn. On main run 47626103402 (attempts 2 to 4) the
    /// turn came as the chapter finished loading: the page was ready 629 ms after the turn was asked and the live page
    /// took the picture's place 1043 ms after it, while `XCUIDevice.orientation` returned only after 840 ms, so no
    /// screenshot after the turn found the picture. The lift was right; the test's screenshots came too late for it.
    static var holdReopenPicture: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldReopenPicture") != nil else { return nil }
        return defaults.double(forKey: "GatefoldHoldReopenPicture")
    }
    /// UI tests only: a tap's turn holds this many seconds once Readium is on the page beneath, before its leaf
    /// falls and it lands, so a turn of the iPad straight after the tap always begins under the turn (gatefold#534).
    static var holdTapTurnLanding: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldTapTurnLanding") != nil else { return nil }
        return defaults.double(forKey: "GatefoldHoldTapTurnLanding")
    }
    /// UI tests only: a tap's turn reads the page it reaches only this many seconds after the tap, as a cold runner's
    /// page answered 2.3 s after the tap, the iPad already turning (#706's run 46244752711), so the turn of the iPad
    /// sent straight after the tap always begins before that read answers.
    static var holdTurnedToRead: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldHoldTurnedToRead") != nil else { return nil }
        return defaults.double(forKey: "GatefoldHoldTurnedToRead")
    }
    /// UI tests only: the leave's ordinary place write never lands (it holds before it maps its position), as
    /// when the jump's chapter still loading holds that write's read of the page until iOS has ended Gatefold
    /// (gatefold#309). Only what leaving writes at once reaches the reopen.
    static var holdLeaveWrites: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldLeaveWrites") }
    /// Debug only: Back's first this many sends are taken at their chapter's start, the chapter still
    /// loading meanwhile, as a web view still loading takes a jump (gatefold#170). Counted in sends, not
    /// looks, so a Back that stops sending stays short. Armed once per launch, by its first Back. The rest
    /// go once the trip has waited on the load past `JumpLanding.reads`, however that waiting came.
    static var holdBackSends: Int? {
        #if DEBUG
        defaults.object(forKey: "GatefoldHoldBackSends") == nil ? nil : defaults.integer(forKey: "GatefoldHoldBackSends")
        #else
        nil
        #endif
    }
    /// Tests only: a jump's old page is pictured this many seconds late, as on CI's starved iPad, where it took 2.3 s
    /// and the veil's 1 s limit passed before its cover went up (#747's App run 46447095565).
    static var slowOldPagePictureSeconds: Double? {
        isUITest && defaults.object(forKey: "GatefoldSlowOldPagePicture") != nil ? defaults.double(forKey: "GatefoldSlowOldPagePicture") : nil
    }
    /// UI tests only: a jump that has arrived keeps its veil up this many seconds more
    /// (`ReaderHostController.holdVeilAfterArrivalForTest`).
    static var veilHoldAfterArrival: Double? {
        guard isUITest, defaults.object(forKey: "GatefoldVeilHoldAfterArrival") != nil else { return nil }
        return defaults.double(forKey: "GatefoldVeilHoldAfterArrival")
    }
    /// Debug only: a veil's limit in seconds in place of `JumpLanding.veilLimit`, so a UI test can tap a
    /// veil still up however slow the runner is.
    static var veilLimitSeconds: Int? {
        #if DEBUG
        defaults.object(forKey: "GatefoldVeilLimitSeconds") == nil ? nil : defaults.integer(forKey: "GatefoldVeilLimitSeconds")
        #else
        nil
        #endif
    }
    /// Debug only: when a jump starts, the page it leaves counts as still loading (Readium's spinner
    /// up) for this many looks, as a page still loading on a slow device does (gatefold#73).
    static var holdOldPageLoadLooks: Int? {
        #if DEBUG
        defaults.object(forKey: "GatefoldHoldOldPageLoad") == nil ? nil : defaults.integer(forKey: "GatefoldHoldOldPageLoad")
        #else
        nil
        #endif
    }
    /// Tests only: how many counters count pages behind the page (0 counts none), for an A/B of what
    /// counting costs a turn.
    static var counters: Int? {
        #if DEBUG
        defaults.object(forKey: "GatefoldCounters") == nil ? nil : defaults.integer(forKey: "GatefoldCounters")
        #else
        nil
        #endif
    }
    /// UI tests: the first jump to another chapter makes the page's spread for it lose its script's load messages
    /// (`EPUBNavigatorViewController.losesSpreadLoadMessages`), so it loads but never places its page, as one did on CI's
    /// Duo (run 46322979529).
    static var loseChapterLoad: Bool {
        #if DEBUG
        defaults.bool(forKey: "GatefoldLoseChapterLoad")
        #else
        false
        #endif
    }
    /// UI tests: the chapter kept ready beside the page (`ReaderHostController.prepareNextChapter`) loses its script's
    /// load messages as `loseChapterLoad`'s jump does, so a jump that lands in it lands in a chapter that never placed.
    /// The reader replaces such a chapter 3 s after it stands still (`StalledLoads.replaceAfter`); under this flag it
    /// is left beside the page, so the test's jump, tens of seconds later, still finds it broken.
    static var loseKeptChapterLoad: Bool {
        #if DEBUG
        defaults.bool(forKey: "GatefoldLoseKeptChapterLoad")
        #else
        false
        #endif
    }
    /// UI tests: a Contents jump never comes back, a chapter load that never ends (gatefold#173).
    static var hangLinkJumps: Bool {
        #if DEBUG
        defaults.bool(forKey: "GatefoldHangLinkJumps")
        #else
        false
        #endif
    }
    /// Tests only: the first page counts as still loading, however long he takes, until Catch up is taken, so a
    /// tap over the opening cover is judged while the page loads (gatefold#277; a hold in looks is spent by
    /// every wait that reads it, and ran out before a slow runner's tap).
    static var holdOpeningLoadUntilCatchUp: Bool {
        #if DEBUG
        isUITest && defaults.bool(forKey: "GatefoldHoldOpeningLoadUntilCatchUp")
        #else
        false
        #endif
    }
    /// Tests only: the first page counts as still loading until the page beneath has reported its words, the
    /// test has read the screen a few times since, and for this many looks after, so the opening cover stays up
    /// as it does on a slow device or a stuck load (#94), and a test can tap through it (#104).
    /// Tests only: seconds after the open a standby page comes up under the page (`-GatefoldStandbyAfter 2`).
    static var standbyAfter: Double? { defaults.object(forKey: "GatefoldStandbyAfter") == nil ? nil : defaults.double(forKey: "GatefoldStandbyAfter") }
    /// UI tests only: a standby page put on its anchor has its scroll view back at its file's head straight after, as
    /// main's Duo had it (job 143287943078): the page's script said the anchor, 0.3828, while the scroll view stayed at 0
    /// until 755 ms after the put, and the swap 58 ms after the put showed the file's head (gatefold#847).
    static var standbyScrollAtHead: Bool { isUITest && defaults.bool(forKey: "GatefoldStandbyScrollAtHead") }
    /// Tests only: a standby page, once loaded, goes and comes back under the page, appearing again.
    static var standbyReappears: Bool { defaults.bool(forKey: "GatefoldStandbyReappears") }
    static var holdOpeningLoadLooks: Int? { defaults.object(forKey: "GatefoldHoldOpeningLoad") == nil ? nil : defaults.integer(forKey: "GatefoldHoldOpeningLoad") }
    /// Tests only: seconds an unanswered offer waits before it folds into its tab (10 by default), so
    /// a test on a slow host can tap Catch up without racing the fold.
    static var offerFoldSeconds: Double {
        #if DEBUG
        defaults.object(forKey: "GatefoldOfferFoldSeconds") == nil ? 10 : defaults.double(forKey: "GatefoldOfferFoldSeconds")
        #else
        10
        #endif
    }
    static var unfoldPaintDelay: Double? { defaults.object(forKey: "GatefoldUnfoldPaintDelay") == nil ? nil : defaults.double(forKey: "GatefoldUnfoldPaintDelay") }
    /// Book IDs to open and close one after another, as taps would (see `RootView.openTour`).
    /// Seconds an open tour rests on the shelf between books (the warm books reopen meanwhile).
    /// Seconds after launch before an open tour's first tap (default 8: the warm books are ready).
    static var tourDelay: Double { defaults.object(forKey: "GatefoldTourDelay") == nil ? 8 : defaults.double(forKey: "GatefoldTourDelay") }
    static var tourRest: Double { defaults.object(forKey: "GatefoldTourRest") == nil ? 3 : defaults.double(forKey: "GatefoldTourRest") }
    static var openTour: [String]? { defaults.string(forKey: "GatefoldOpenTour").map { $0.split(separator: ",").map(String.init) } }
    /// Use the in-memory `FakeSyncService` (bundled public-domain books) instead of PocketBook Cloud.
    /// For previews, UI tests and screenshots; a real launch always talks to the Cloud.
    /// `-GatefoldSignedIn` means "a fake account is already signed in", so it implies the fake too.
    static var fakeCloud: Bool { defaults.bool(forKey: "GatefoldFakeCloud") || signedIn }
    /// Fake Cloud only: start signed in.
    static var signedIn: Bool { defaults.bool(forKey: "GatefoldSignedIn") }
    static var openBook: String? { defaults.string(forKey: "GatefoldOpenBook") }
    /// Reopening the last book at launch. UI tests and the open tours start from the shelf unless they ask.
    static var allowsReopen: Bool {
        defaults.bool(forKey: "GatefoldAllowReopen") || (!isUITest && defaults.object(forKey: "GatefoldOpenTour") == nil)
    }
    /// Tests: the first launch's type size, in place of the one Dynamic Type gives.
    static var fontScale: Double? { defaults.object(forKey: "GatefoldFontScale") == nil ? nil : defaults.double(forKey: "GatefoldFontScale") }
    #if DEBUG
    /// The launch jump's key is this marker's first 12 bytes (`-GatefoldGoTo`). Swift keeps literals of
    /// 15 bytes or fewer inline, out of reach of `strings`, so the key alone can't be found in a binary;
    /// app.yml's Release check looks for this marker instead.
    private static let goToMarker = "GatefoldGoTo/test-only-launch-jump"
    #endif
    /// Tests only: a launch jump. Compiled out of Release, so a shipped app can never move his place by itself.
    static var goTo: Double? {
        #if DEBUG
        let key = String(goToMarker.prefix(12))
        return defaults.object(forKey: key) == nil ? nil : defaults.double(forKey: key)
        #else
        return nil
        #endif
    }
    static var forcedPosture: Posture? { defaults.string(forKey: "GatefoldForcePosture").flatMap(Posture.init(rawValue:)) }
    /// Tests: every book shows its page numbers, position and pages left (all off by default).
    static var pageFurniture: Bool { defaults.bool(forKey: "GatefoldPageFurniture") }
    /// UI tests: after his one tap, the reader turns forward by itself this many more times, each 1.5 s after the last
    /// landed, so a test can time turns with no test input or query under way (`-GatefoldQuietTurns N`). On CI's Duo
    /// the harness's own queries made about half of a turn's worst frame (the quiet method: desk evidence jank-rank,
    /// README; probe run 47407105810).
    static var quietTurns: Int { isUITest ? max(0, defaults.integer(forKey: "GatefoldQuietTurns")) : 0 }
    static var theme: ReaderTheme? { defaults.string(forKey: "GatefoldTheme").flatMap(ReaderTheme.init(rawValue:)) }
    /// UI tests: the app as if the system were set dark or light (`-GatefoldInterfaceStyle dark`), on its windows, as
    /// Settings would set it. `XCUIDevice.appearance` never reached the app on CI: the shelf stayed light (run 47721065393).
    static var interfaceStyle: UIUserInterfaceStyle? {
        guard isUITest else { return nil }
        switch defaults.string(forKey: "GatefoldInterfaceStyle") {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }
    @MainActor static func applyInterfaceStyle() {
        guard let style = interfaceStyle else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
    /// UI tests: a turn's picture kept as its web view gave it is checked against the same picture drawn again, once per
    /// theme (`reader.wholePageCheck`, gatefold#991).
    static var checksWholePage: Bool { isUITest && defaults.bool(forKey: "GatefoldCheckWholePage") }
    /// UI tests: a turn whose leaf picture was made before it, once the page had settled, also pictures the page as the
    /// turn starts and compares the two (`reader.leafChecks`), so a leaf that no longer shows the page can't go unseen.
    static var checksLeaf: Bool { isUITest && defaults.bool(forKey: "GatefoldCheckLeaf") }
    /// UI tests: a turn whose leaf is kept where its web view sits draws its curl's first frame, and a frame mid-curl,
    /// both ways, at its frame and as the whole page drawn on the paper, and compares their pixels (`reader.topFrameChecks`,
    /// gatefold#1044).
    static var checksTopFrame: Bool { isUITest && defaults.bool(forKey: "GatefoldCheckTopFrame") }
    /// The page curl is drawn on a Metal layer (`MetalCurl`, gatefold#1048), and by SwiftUI's shader only before the
    /// layer's pipeline is made. Tests draw every curl with SwiftUI's, as main did before, unless a UI test asks for
    /// Metal (`-GatefoldMetalCurl YES`, which then waits for the pipeline): whether a turn came before a 30 to 40 s cold
    /// compile finished would otherwise pick its renderer, and a test judging its frames could flip between runs. Unit
    /// tests run hosted in the app (`XCTestConfigurationFilePath`). Read once, at launch: off, a turn checks this constant
    /// and nothing else of the Metal curl's (`CurlOverlay.metalMayDraw`).
    static let metalCurl: Bool = {
        if isUITest { return defaults.bool(forKey: "GatefoldMetalCurl") }
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }()
    /// UI tests (gatefold#1048): the made Metal pipeline is kept back until this many turns have landed, so a launch's
    /// first turns come before it, as a first launch's do while it compiles (`-GatefoldMetalCurlHeldTurns`).
    static var metalCurlHeldTurns: Int { isUITest ? max(0, defaults.integer(forKey: "GatefoldMetalCurlHeldTurns")) : 0 }
    /// UI tests: each turn's frames are recorded and judged as a deferred swipe's are, with what drew it, its first
    /// leaf's edge and the frames no renderer had drawn (`reader.turnsJudged`; `-GatefoldJudgeTurns`).
    static let judgesTurns: Bool = { isUITest && defaults.bool(forKey: "GatefoldJudgeTurns") }()
    /// UI tests: each Metal curl's first frame and a frame mid-curl, drawn off screen, against `CurlOverlay`'s drawing of
    /// the same curl (`MetalCurlCheck`, `reader.metalCurlChecks`; `-GatefoldCheckMetalCurl`).
    static let checksMetalCurl: Bool = { isUITest && defaults.bool(forKey: "GatefoldCheckMetalCurl") }()
    /// UI tests: `RBTurnProbe` counts RenderBox layer displays on main in each turn (`-GatefoldRBTurnProbe`). Read once,
    /// at launch.
    static let rbTurnProbe: Bool = { isUITest && defaults.bool(forKey: "GatefoldRBTurnProbe") }()
    /// UI tests: a picture that arrives late. Once the opened page has settled, a 200-point image with no picture yet is
    /// placed in the text at the page's middle; once the page has settled again, its picture arrives, a red square: the
    /// page repaints and nothing on it moves (`reader.lateImage`).
    static var lateImage: Bool { isUITest && defaults.bool(forKey: "GatefoldLateImage") }
    /// UI tests: an arm of gatefold#991's A/B on one runner, `kept` or `redrawn` (`-GatefoldTurnPicturesArm`). The
    /// `redrawn` arm draws every picture of the page again on the paper, as before #991, so the two can be timed side
    /// by side on the same runner (`TurnPicturesABUITests`).
    static var turnPicturesArm: String? { isUITest ? defaults.string(forKey: "GatefoldTurnPicturesArm") : nil }
    static var redrawsPictures: Bool { turnPicturesArm == "redrawn" }
    /// Tests: every book turns its pages this way.
    static var pageTurn: PageTurnStyle? { defaults.string(forKey: "GatefoldPageTurn").flatMap(PageTurnStyle.init(rawValue:)) }
    static var showChrome: Bool { defaults.bool(forKey: "GatefoldShowChrome") }
    static var noLatency: Bool { defaults.bool(forKey: "GatefoldNoLatency") }
    static var downloadAll: Bool { defaults.bool(forKey: "GatefoldDownloadAll") }
    /// UI tests: sample books (resource names, comma-separated) arrive once the app has started, as if chosen in
    /// Files, so the shelf's arrival note shows without the picker.
    static var arrive: [String]? {
        guard isUITest, let names = defaults.string(forKey: "GatefoldArrive") else { return nil }
        return names.split(separator: ",").map(String.init)
    }
    /// UI tests: the arrival note stays until closed, so a slow runner still finds it.
    static var holdNotes: Bool { isUITest && defaults.bool(forKey: "GatefoldHoldNotes") }
    /// How long after the start they arrive (`GatefoldArriveAfter`, seconds), so a test can be watching first.
    static var arriveAfter: Double { defaults.double(forKey: "GatefoldArriveAfter") }
    /// UI tests: the shelf's on-device count never opens the book asked for, as it failed to on CI (gatefold#432), so
    /// only the library's word that the book landed can open it (`AskedBookOpensUITests`).
    static var missCountOpen: Bool { defaults.bool(forKey: "GatefoldMissCountOpen") }
    /// UI tests: the shelf's on-device count is heard inside the open of the book asked for, and opens it again, as it
    /// did on main run 46317221335: two parses, two readers, and a page that never came up (`AskedBookOpensUITests`).
    static var countInsideOpen: Bool { isUITest && defaults.bool(forKey: "GatefoldCountInsideOpen") }
    /// Fake Cloud only: each download takes this many seconds (a download under way, for tests and screenshots).
    static var downloadSeconds: Double? { defaults.object(forKey: "GatefoldDownloadSeconds") == nil ? nil : defaults.double(forKey: "GatefoldDownloadSeconds") }
    static var sheet: String? { defaults.string(forKey: "GatefoldSheet") }
    /// Screenshots and UI tests: switch the forced posture to `GatefoldFlipTo` (default spread) after
    /// this many seconds, and back after `GatefoldFlipBackAfter` more, to film the unfold.
    static var flipAfter: Double? { defaults.object(forKey: "GatefoldFlipAfter") == nil ? nil : defaults.double(forKey: "GatefoldFlipAfter") }
    static var flipTo: Posture { defaults.string(forKey: "GatefoldFlipTo").flatMap(Posture.init(rawValue:)) ?? .spread }
    /// DEBUG films: turn the posture every this many seconds (folded → spread → tabletop → folded).
    static var postureEvery: Double? { defaults.object(forKey: "GatefoldPostureEvery") == nil ? nil : defaults.double(forKey: "GatefoldPostureEvery") }
    static var flipBackAfter: Double? { defaults.object(forKey: "GatefoldFlipBackAfter") == nil ? nil : defaults.double(forKey: "GatefoldFlipBackAfter") }
    /// Screenshots: open the end leaf as if the last page had been turned.
    static var showEnd: Bool { defaults.bool(forKey: "GatefoldShowEnd") }
    /// Fake Cloud only: `empty`, `offline` or `expired`, for screenshots of those states.
    static var fakeScenario: FakeSyncService.Scenario {
        defaults.string(forKey: "GatefoldFakeScenario").flatMap(FakeSyncService.Scenario.init(rawValue:)) ?? .normal
    }
}

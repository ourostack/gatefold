import GatefoldCore
import OuroHX
import ReadiumShared
import SwiftUI
import UIKit

/// Your Page: a compact glass panel anchored low over the page, never a full-height sheet.
/// The top of the page stays in view above it and is never dimmed, so every theme, size and
/// brightness change shows on the page as it happens. Fine-Tune goes on, inside the same panel,
/// to the font and layout.
struct SettingsPanel: View {
    let model: ReaderModel
    /// The screen's width, for the tile grid: two rows of three on a narrow screen.
    let width: CGFloat
    let onClose: () -> Void
    @State private var customizing = LaunchOptions.sheet == "customize"
    @State private var confirmedDefault = false
    @State private var brightness = Double(Self.screen?.brightness ?? 0.5)

    private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }

    /// The pair "Match Light and Dark" follows: a light page by day, a dark one by night. A dark theme
    /// picked by hand is the night half, with Linen for the day.
    static func dayAndNight(_ prefs: ReaderPreferences) -> (day: ReaderTheme, night: ReaderTheme) {
        prefs.theme.palette.isDark ? (.vellum, prefs.theme) : (prefs.theme, prefs.darkTheme.palette.isDark ? prefs.darkTheme : .dusk)
    }

    /// Daylight, Dusk, Fog, Linen, Sage, Midnight: light and dark alternate along the row.
    static let tileOrder: [ReaderTheme] = [.daylight, .dusk, .fog, .vellum, .sage, .midnight]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            // Compact when it fits; on a short screen (landscape, the cover screen) the body scrolls
            // and Close stays in reach above it.
            ViewThatFits(in: .vertical) {
                content
                ScrollView(.vertical) { content }
                    .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 34, style: .continuous))
        .foregroundStyle(Color.primary)
        .tint(Color.primary)
        .animation(Motion.open, value: customizing)
        .sensoryFeedback(.selection, trigger: model.preferences)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appearance.panel")
    }

    @ViewBuilder private var content: some View {
        if customizing {
            customize
                .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .trailing)).combined(with: .opacity))
        } else {
            main
                .transition(.asymmetric(insertion: .move(edge: .leading), removal: .move(edge: .leading)).combined(with: .opacity))
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if customizing {
                RoundIcon(systemName: "chevron.backward", label: "Back", id: "appearance.back") { customizing = false }
            }
            Text(customizing ? "Fine-Tune" : "Your Page")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            // Closed the way every panel over the page is: an X at the top trailing corner. Fine-Tune goes back first.
            if !customizing {
                PanelCloseButton(id: "appearance.close", action: onClose)
            }
        }
        .frame(minHeight: 44)
    }

    // MARK: The first page

    private var main: some View {
        let prefs = model.preferences
        return VStack(spacing: 14) {
            HStack(spacing: 10) {
                SizeStepper(model: model)
                HStack(spacing: 0) {
                    Menu {
                        Picker("Page Turn", selection: Binding(
                            get: { prefs.pageTurn },
                            set: { style in model.setPreferences { $0.pageTurn = style } }
                        )) {
                            ForEach(PageTurnStyle.choices, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    } label: {
                        Image(systemName: "book.pages")
                            .font(.system(size: 17, weight: .medium))
                            .frame(width: 48, height: 44)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel("Page Turn")
                    .accessibilityValue(prefs.pageTurn.displayName)
                    .accessibilityIdentifier("appearance.pageTurn")
                    Button {
                        model.setPreferences {
                            let on = !$0.matchSystemAppearance
                            if on { ($0.theme, $0.darkTheme) = SettingsPanel.dayAndNight($0) }
                            $0.matchSystemAppearance = on
                        }
                    } label: {
                        Image(systemName: "circle.lefthalf.filled")
                            .font(.system(size: 17, weight: .medium))
                            .symbolRenderingMode(.hierarchical)
                            .frame(width: 48, height: 44)
                            .background(prefs.matchSystemAppearance ? Color.primary.opacity(0.12) : .clear, in: Capsule(style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Match Light and Dark")
                    .accessibilityValue(prefs.matchSystemAppearance ? "On" : "Off")
                    .accessibilityAddTraits(prefs.matchSystemAppearance ? .isSelected : [])
                    .accessibilityIdentifier("appearance.matchSystem")
                }
                .padding(.horizontal, 4)
                .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
            }

            HStack(spacing: 10) {
                Image(systemName: "sun.min").accessibilityHidden(true)
                Slider(value: $brightness, in: 0...1) { Text("Brightness") }
                    .onChange(of: brightness) { _, v in Self.screen?.brightness = CGFloat(v) }
                    .accessibilityIdentifier("appearance.brightness")
                Image(systemName: "sun.max").accessibilityHidden(true)
            }
            .font(.system(size: 15))
            .foregroundStyle(.quiet)

            let narrow = width < 500
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: narrow ? 3 : 6), spacing: 10) {
                ForEach(Self.tileOrder, id: \.self) { theme in
                    ThemeTile(theme: theme, font: prefs.font,
                              isSelected: prefs.matchSystemAppearance ? (theme == prefs.theme || theme == prefs.darkTheme) : theme == prefs.theme) {
                        model.setPreferences {
                            $0.theme = theme
                            $0.matchSystemAppearance = false
                        }
                    }
                }
            }
            if prefs.matchSystemAppearance {
                let pair = SettingsPanel.dayAndNight(prefs)
                Text("\(pair.day.displayName) while the sun's up, \(pair.night.displayName) once it sets")
                    .font(.footnote)
                    .foregroundStyle(.quiet)
                    .frame(maxWidth: .infinity)
            }

            Button {
                customizing = true
            } label: {
                Label("Fine-Tune", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: 360, minHeight: 44)
                    .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                    .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("appearance.customize")
        }
    }

    // MARK: Fine-Tune

    private func furnitureRow(_ symbol: String, _ title: String, _ id: String,
                              _ key: WritableKeyPath<ReaderPreferences, Bool>) -> some View {
        SwitchRow(symbol: symbol, title: title, id: id, isOn: Binding(
            get: { model.preferences[keyPath: key] },
            set: { v in model.setPreferences { $0[keyPath: key] = v } }
        ))
    }

    private var customize: some View {
        let prefs = model.preferences
        return VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ReaderFont.allCases, id: \.self) { font in
                        FontChip(font: font, isSelected: prefs.font == font) {
                            model.setPreferences { $0.font = font }
                        }
                    }
                }
            }
            // The chips scroll from one edge of the panel to the other, starting in line with the rows below: cut
            // off at the panel's inner margin, the last chip looked broken rather than scrollable.
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .padding(.horizontal, -16)
            .accessibilityIdentifier("appearance.fonts")
            SettingRow(symbol: "arrow.up.and.down.text.horizontal", title: "Line Spacing") {
                Picker("Line Spacing", selection: Binding(
                    get: { prefs.lineSpacing },
                    set: { v in model.setPreferences { $0.lineSpacing = v } }
                )) {
                    Text("Snug").tag(LineSpacing.compact).accessibilityLabel("Compact")
                    Text("Easy").tag(LineSpacing.normal).accessibilityLabel("Normal")
                    Text("Airy").tag(LineSpacing.relaxed).accessibilityLabel("Relaxed")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("appearance.lineSpacing")
            }
            SettingRow(symbol: "arrow.left.and.right.text.vertical", title: "Margins") {
                Picker("Margins", selection: Binding(
                    get: { prefs.margins },
                    set: { v in model.setPreferences { $0.margins = v } }
                )) {
                    Text("Slim").tag(PageMargins.narrow).accessibilityLabel("Narrow")
                    Text("Classic").tag(PageMargins.normal).accessibilityLabel("Normal")
                    Text("Roomy").tag(PageMargins.wide).accessibilityLabel("Wide")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("appearance.margins")
            }
            SwitchRow(symbol: "text.justify", title: "Justify", label: "Justify Text", id: "appearance.justify", isOn: Binding(
                get: { prefs.justify },
                set: { v in model.setPreferences { $0.justify = v } }
            ))
            // Page furniture: none of it moves the words, so each applies live.
            furnitureRow("number.square", "Page Numbers", "appearance.pageNumbers", \.showsPageNumbers)
            furnitureRow("location", "Position in Book", "appearance.positionLabel", \.showsPositionLabel)
            furnitureRow("hourglass", "Pages Left in Chapter", "appearance.pagesLeft", \.showsPagesLeft)
            Button {
                model.useAsDefault()
                confirmedDefault.toggle()
            } label: {
                Label(model.followsDefault ? "These Are Your Defaults" : "Use as Default for All Books",
                      systemImage: model.followsDefault ? "checkmark" : "books.vertical")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
                    .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(model.followsDefault)
            .sensoryFeedback(.success, trigger: confirmedDefault)
            .accessibilityIdentifier("appearance.useAsDefault")
        }
    }
}

/// A row in Fine-Tune: a symbol that shows the setting's own axis, its name, and its control.
private struct SettingRow<Control: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        OuroItem(title, systemImage: symbol, size: .sm) {
            control().frame(maxWidth: 240)
        }
        .frame(minHeight: 44)
    }
}

/// A Fine-Tune row with a switch: the whole row is the control. Every tap anywhere on it changes the
/// switch exactly once. The system switch acts only on a touch held long enough for its own press
/// recognizer to begin, so a quick tap (a few milliseconds) did nothing; a SwiftUI button acts on
/// every lift. The switch is drawn, not touched; VoiceOver hears one switch with the row's name.
private struct SwitchRow: View {
    let symbol: String
    let title: String
    var label: String? = nil
    let id: String
    let isOn: Binding<Bool>

    var body: some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            SettingRow(symbol: symbol, title: title) {
                Toggle(label ?? title, isOn: isOn)
                    .labelsHidden()
                    .tint(Color.ribbon)
                    .allowsHitTesting(false)
                    // The knob glides as it did under his finger; only the switch, not what it turns on.
                    .animation(.snappy, value: isOn.wrappedValue)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .contentShape(.rect)
        }
        .buttonStyle(StillRow())
        .hoverEffectDisabled()
        .accessibilityRepresentation { Toggle(label ?? title, isOn: isOn) }
        .accessibilityIdentifier(id)
    }
}

/// The row doesn't dim under his finger; a faint wash behind it says the touch landed, the way Apple
/// Books' rows do, for at least a tenth of a second even on a quick tap. Nothing at rest.
private struct StillRow: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PressedRow(configuration: configuration) }
}

private struct PressedRow: View {
    let configuration: ButtonStyleConfiguration
    @State private var lit = false
    @State private var litAt = Date.distantPast

    var body: some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(lit ? 0.08 : 0))
                    .padding(.horizontal, -8)
                    .allowsHitTesting(false)
            }
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed {
                    litAt = Date()
                    lit = true
                } else {
                    let press = litAt
                    let left = max(0, 0.1 - Date().timeIntervalSince(press))
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(left))
                        // A newer press holds the light (this view's copy of the press state is stale).
                        guard litAt == press else { return }
                        withAnimation(.easeOut(duration: 0.15)) { lit = false }
                    }
                }
            }
    }
}

/// Smaller and larger text: a small A and a large A in one wide capsule, a hairline between them.
private struct SizeStepper: View {
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 0) {
            step(up: false)
            Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 22)
            step(up: true)
        }
        .background(Color.primary.opacity(0.06), in: Capsule(style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text Size")
        .accessibilityValue("\(Int((model.preferences.fontScale * 100).rounded())) percent")
    }

    private func step(up: Bool) -> some View {
        Button {
            model.setPreferences { _ = $0.stepFont(up: up) }
        } label: {
            Text("A")
                .font(up ? .title3.weight(.medium) : .footnote.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(up ? "Larger Text" : "Smaller Text")
        .accessibilityIdentifier("appearance.\(up ? "larger" : "smaller")")
    }
}

/// A theme as a little page: its paper, "Aa" in its ink and in the font the page will use, and its
/// name beneath. The chosen one wears a ring; no checkmark, no accent.
private struct ThemeTile: View {
    let theme: ReaderTheme
    let font: ReaderFont
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("Aa").font(FontChip.preview(font, size: 24))
                Text(theme.displayName).font(.caption2)
            }
            .foregroundStyle(theme.text)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 66)
            .background(theme.background, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? Color.primary : Color.primary.opacity(0.12), lineWidth: isSelected ? 3 : 1)
            }
            .contentShape(.rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("theme.\(theme.rawValue)")
    }
}

/// A small glass button inside the panel (the panel is glass; this is a quiet squircle on it).
private struct RoundIcon: View {
    let systemName: String
    let label: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(Color.primary.opacity(0.08), in: Squircle())
                .contentShape(Squircle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// How the search sheet closes, on a result's tap or its X: editing ends first (the reader takes the keys), then the
/// sheet goes (gatefold#871).
/// Closed with the keyboard still up, the sheet laid itself out again, without animation, as the keyboard started down,
/// and SwiftUI then worked through trait changes down its views: main was held 1.2 to 1.4 s on CI's iPad before the
/// jump could move the page. With editing ended first, the hold's median over five search jumps fell from 1744 to
/// 1239 ms (probe run 46855634455).
@MainActor
enum SearchClose {
    /// UI tests: whether the newest close found the search field still editing ("editing") or done ("ended"), empty
    /// before the first (`reader.searchClose`).
    static var probe = ""

    /// `host`: the reader under the sheet, which takes the keys (`holdKeysThroughClose`); without it, editing just ends.
    static func close(_ dismiss: DismissAction, host: ReaderHostController?) {
        if host?.holdKeysThroughClose() != true {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        if LaunchOptions.isUITest { probe = editing() ? "editing" : "ended" }
        dismiss()
    }

    /// A text field in the app is editing (holds first responder).
    private static func editing() -> Bool {
        func walk(_ v: UIView) -> Bool {
            if let field = v as? UITextField, field.isFirstResponder { return true }
            return v.subviews.contains(where: walk)
        }
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).contains(where: walk)
    }
}

/// Search in the book: matches as you type, each with a little of the text around it; tap one to go there.
///
/// Its title, field and Close sit in a header above the list, as Contents' do, never in a navigation stack's bar. Built
/// in a `NavigationStack` with `.searchable` and a toolbar, its first open in a launch held the screen 520 to 903 ms on
/// CI's iPad and its repeats 132 to 289 ms (probe run 47688605866): the stack, its search drawer and its toolbar are
/// SwiftUI types the reader builds nowhere else, and the first build of each looks up its protocol conformances, 204 ms
/// of main in a profile of the first open. Search pushes nothing, so it needs none of them.
struct SearchSheet: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Locator] = []
    @State private var searching = false

    var body: some View {
        VStack(spacing: 0) {
            header
            List {
                if !query.isEmpty, !searching, results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                }
                ForEach(Array(results.enumerated()), id: \.offset) { index, locator in
                    Button {
                        Task { await model.go(to: locator, rememberBack: true, markingTheMatch: true) }
                        SearchClose.close(dismiss, host: model.host)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            // The last few words before the match, so the match shows in the first lines.
                            (Text(SearchSnippet.lead(locator.text.before ?? "")).foregroundStyle(.quiet)
                             + Text(locator.text.highlight ?? "").bold()
                             + Text(locator.text.after ?? "").foregroundStyle(.quiet))
                                .font(.subheadline)
                                .lineLimit(3)
                            if let n = model.screenPage(atTotal: locator.locations.totalProgression ?? 0) {
                                Text("Page \(n)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.quiet)
                            }
                        }
                    }
                    .foregroundStyle(Color.primary)
                    .accessibilityIdentifier("search.result")
                    // UI tests: the result's file and its place in the list, to pick one in the chapter he reads or another.
                    .accessibilityValue(LaunchOptions.isUITest ? "\(locator.href.string)#\(index)" : "")
                }
            }
            .listStyle(.plain)
            .overlay { if searching && results.isEmpty { ProgressView() } }
        }
        .task(id: query) { await search() }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// The title and Close, then the field: nothing scrolls beneath them.
    private var header: some View {
        VStack(spacing: 12) {
            ZStack {
                Text("Search")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    Spacer()
                    PanelCloseButton(id: "search.close") { SearchClose.close(dismiss, host: model.host) }
                }
            }
            // As tall as the search bar it replaces.
            SearchWordsField(text: $query, prompt: "Words in this book")
                .frame(height: 44)
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        results = await model.search(q, limit: 60)
    }
}

/// The system's search field, without a search controller: a magnifier, the prompt, and a clear button while it holds
/// words. Return ends editing.
private struct SearchWordsField: UIViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeUIView(context: Context) -> UISearchTextField {
        let field = UISearchTextField()
        // The prompt in quiet words: the field's own grey read 1.5:1 to 1.9:1 by night (run 47721065393).
        field.attributedPlaceholder = NSAttributedString(string: prompt, attributes: [.foregroundColor: UIColor.quietPrompt])
        field.returnKeyType = .search
        // While it holds words, editing or not, as the search bar's did: he empties it after Return put the keys away.
        field.clearButtonMode = .always
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // A search field to VoiceOver, as the one in a search bar is: outside a bar, UIKit's says it is a text field.
        field.accessibilityTraits.insert(.searchField)
        return field
    }

    func updateUIView(_ field: UISearchTextField, context: Context) {
        context.coordinator.text = $text
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        @objc func changed(_ field: UITextField) { text.wrappedValue = field.text ?? "" }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return false
        }
    }
}

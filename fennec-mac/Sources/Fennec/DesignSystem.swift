import AppKit
import FennecKit
import SwiftUI

// Design 2.0's tokens and shared components, as the style guide describes them
// (docs/style-guide.md). Screens use these instead of their own literals.

// MARK: Tokens

/// Fennec's own colours (style guide › Colour). Everything else is a system colour.
enum Palette: ShapeStyle {
    case accent, accentSoft, onAccent, success, danger, warning, secondaryLabel

    /// 0xRRGGBBAA in sRGB.
    func rgba(dark: Bool, increased: Bool) -> UInt32 {
        switch self {
        case .accent: dark ? (increased ? 0xF0BC86FF : 0xE0A262FF) : (increased ? 0x7A4519FF : 0x9A5B25FF)
        case .accentSoft: dark ? 0x3B2B1AFF : 0xF6E7D2FF
        case .onAccent: dark ? 0x1C1208FF : 0xFFFFFFFF
        case .success: dark ? 0x30D158FF : 0x248A3DFF
        case .danger: dark ? 0xFF6961FF : 0xD70015FF
        case .warning: dark ? 0xFFB340FF : 0xB25000FF
        // Replaces the system's secondaryLabelColor, whose 50% black is about 4:1 on white.
        case .secondaryLabel: dark ? (increased ? 0xFFFFFFD9 : 0xFFFFFFB3) : (increased ? 0x000000D9 : 0x000000A6)
        }
    }
    func color(dark: Bool, increased: Bool = false) -> Color {
        let v = rgba(dark: dark, increased: increased)
        return Color(.sRGB, red: Double(v >> 24 & 255) / 255, green: Double(v >> 16 & 255) / 255, blue: Double(v >> 8 & 255) / 255, opacity: Double(v & 255) / 255)
    }
    func resolve(in environment: EnvironmentValues) -> Color {
        color(dark: environment.colorScheme == .dark, increased: environment.colorSchemeContrast == .increased || environment.increasedContrast)
    }
    /// For AppKit views: resolves from the drawing appearance.
    var nsColor: NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let dark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let increased = match?.rawValue.contains("HighContrast") == true || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let v = rgba(dark: dark, increased: increased)
            return NSColor(srgbRed: Double(v >> 24 & 255) / 255, green: Double(v >> 16 & 255) / 255, blue: Double(v >> 8 & 255) / 255, alpha: Double(v & 255) / 255)
        }
    }
}
extension EnvironmentValues {
    /// Increase Contrast where the system's can't be set, as in the gallery.
    @Entry var increasedContrast = false
    /// Set inside a primary button, so its key caps take `onAccent`.
    @Entry var onAccent = false
    /// The gallery stops Ruby's clock on its first frame, so its PNGs are the same on every run.
    @Entry var stillRuby = false
}
/// The 4-point grid.
enum Spacing {
    static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 24, xxl: CGFloat = 32
}
/// Concentric corners: the panel's 28 less its 16 padding is the text field's 12.
enum Radius {
    static let keyCap: CGFloat = 4, chip: CGFloat = 8, row: CGFloat = 8, textField: CGFloat = 12, panel: CGFloat = 28
}
/// Text size (Settings) changes only the suggestion and the choices.
enum TextSize {
    static func suggestion(_ size: String) -> CGFloat { ["S": 18, "L": 26, "XL": 32][size] ?? 22 }
    static func choice(_ size: String) -> CGFloat { ["S": 15, "L": 20, "XL": 24][size] ?? 17 }
}
extension Font {
    static let status = Font.system(size: 15, weight: .semibold).monospacedDigit()
    static let windowTitle = Font.system(size: 22, weight: .semibold)
    static let cardTitle = Font.system(size: 17, weight: .semibold)
    static let bigFigure = Font.system(size: 32, weight: .semibold).monospacedDigit()
    static let meta = Font.system(size: 11)
}

// MARK: Buttons and key caps

struct KeyCap: View {
    let key: String
    @Environment(\.onAccent) private var onAccent
    @Environment(\.controlSize) private var size
    var body: some View {
        // On the accent the text stays opaque, so it keeps 4.5:1; only the border is at 80%.
        let text = onAccent ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(Palette.secondaryLabel)
        let border = onAccent ? AnyShapeStyle(Palette.onAccent.opacity(0.8)) : AnyShapeStyle(Palette.secondaryLabel)
        Text(key).font(.system(size: size >= .large ? 13 : 11, weight: .medium)).fixedSize().padding(.horizontal, size >= .large ? 5 : Spacing.xs)
            .frame(minWidth: size >= .large ? 20 : nil, minHeight: size >= .large ? 20 : 16).foregroundStyle(text)
            .overlay(RoundedRectangle(cornerRadius: Radius.keyCap).strokeBorder(border, lineWidth: 1))
    }
}
/// A button's title and its key cap, as in "Paste ↩". The shortcut reaches VoiceOver through `keyboardShortcut`.
struct KeyLabel: View {
    let title: String
    let key: String
    var body: some View { HStack(spacing: Spacing.s) { Text(title); KeyCap(key: key).accessibilityHidden(true) }.fixedSize(horizontal: true, vertical: false) }
}
/// A button with its key cap, on the key it shows.
@MainActor func keyButton(_ title: String, _ key: String, _ kind: FennecButtonStyle.Kind = .secondary, shortcut: KeyboardShortcut, action: @escaping () -> Void) -> some View {
    Button(action: action) { KeyLabel(title: title, key: key) }.buttonStyle(FennecButtonStyle(kind)).keyboardShortcut(shortcut)
}
/// Primary (one per state), secondary, destructive and plain. `.controlSize(.large)` gives the wizards' size.
struct FennecButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive, plain }
    var kind: Kind
    init(_ kind: Kind = .secondary) { self.kind = kind }
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, kind: kind) }
    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size
        var body: some View {
            let large = size >= .large, shape = RoundedRectangle(cornerRadius: large ? 10 : Radius.chip)
            configuration.label
                .font(.system(size: large ? 15 : 13, weight: large && kind == .primary ? .medium : .regular))
                .foregroundStyle(foreground).environment(\.onAccent, kind == .primary)
                .padding(.horizontal, kind == .plain ? Spacing.s : large ? Spacing.l : Spacing.m)
                .frame(minWidth: large ? 72 : nil, minHeight: large ? 36 : 28)
                .background {
                    if kind == .primary { shape.fill(Palette.accent) }
                    else if kind != .plain { shape.fill(Color(nsColor: .controlBackgroundColor)); shape.strokeBorder(Color(nsColor: large ? .tertiaryLabelColor : .separatorColor)) }
                }
                .overlay { if configuration.isPressed { shape.fill(Color(nsColor: .separatorColor)) } }
                .contentShape(shape).opacity(enabled ? 1 : 0.4)
        }
        private var foreground: AnyShapeStyle {
            switch kind { case .primary: AnyShapeStyle(Palette.onAccent); case .destructive: AnyShapeStyle(Palette.danger); case .plain: AnyShapeStyle(Palette.accent); case .secondary: AnyShapeStyle(.primary) }
        }
    }
}

/// A link: accent text (style guide › Colour), dimmed while pressed or disabled, the pointing hand over it.
struct FennecLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }
    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label.foregroundStyle(Palette.accent).opacity(!enabled ? 0.4 : configuration.isPressed ? 0.6 : 1).contentShape(.rect)
                .onHover { inside in if inside && enabled { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
                .accessibilityAddTraits(.isLink)
        }
    }
}
extension ButtonStyle where Self == FennecLinkStyle {
    static var fennecLink: FennecLinkStyle { FennecLinkStyle() }
}
/// A web link in the link style, opened in the browser; with a `shortcut`, its key cap shows beside it.
struct WebLink: View {
    let title: String
    let url: URL
    var shortcut: (cap: String, key: KeyboardShortcut)?
    var body: some View {
        Button { NSWorkspace.shared.open(url) } label: {
            if let shortcut { KeyLabel(title: title, key: shortcut.cap) } else { Text(title) }
        }
        .buttonStyle(.fennecLink).help(url.absoluteString).keyboardShortcut(shortcut?.key)
    }
}
// MARK: Status

/// A status shape; colour only reinforces it, so it always sits beside a word or carries one for VoiceOver.
struct Glyph: View {
    enum Kind: CaseIterable { case waiting, running, done, failed, warning, up, down, record }
    let kind: Kind
    var body: some View {
        Group {
            switch kind {
            case .running: ProgressView().controlSize(.small)
            case .record: Circle().fill(Palette.accent).frame(width: 10, height: 10)
            default: Image(systemName: symbol).foregroundStyle(tint)
            }
        }.frame(width: 16, height: 16).accessibilityLabel(kind.word)
    }
    private var symbol: String {
        switch kind {
        case .waiting: "circle"; case .done: "checkmark.circle.fill"; case .failed: "xmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"; case .up: "arrow.up"; case .down: "arrow.down"; case .running, .record: ""
        }
    }
    private var tint: Palette { kind == .done ? .success : kind == .failed ? .danger : kind == .warning ? .warning : .secondaryLabel }
}
extension Glyph.Kind {
    var word: String {
        switch self { case .waiting: "Waiting"; case .running: "Running"; case .done: "Done"; case .failed: "Failed"; case .warning: "Warning"; case .up: "Moved up"; case .down: "Moved down"; case .record: "Recording" }
    }
}
/// A glyph and its word, which stays in the label colour.
struct StatusLine: View {
    let kind: Glyph.Kind
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Glyph(kind: kind).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(text).font(.system(size: 15)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}
/// ⓘ, or "?" in Setup: an explanation that isn't needed to use the screen, its paragraphs a line apart. Opens on click or
/// focus, closes on Esc.
struct InfoButton<Content: View>: View {
    var label = "More about this"
    var help = false
    @ViewBuilder var content: Content
    @State private var shown = false
    @FocusState private var focused: Bool
    var body: some View {
        Button { shown.toggle() } label: {
            if help {
                Text("?").font(.system(size: 13, weight: .semibold)).frame(width: 20, height: 20)
                    .background(Color(nsColor: .controlBackgroundColor), in: .circle).overlay(Circle().strokeBorder(Color(nsColor: .tertiaryLabelColor)))
            } else {
                Image(systemName: "info.circle").font(.system(size: 14)).foregroundStyle(shown ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Palette.secondaryLabel)).frame(width: 20, height: 20)
            }
        }
        .buttonStyle(.plain).contentShape(.circle).focused($focused).accessibilityLabel(label).help(label)
        .onChange(of: focused) { _, now in if now { shown = true } }
        .onHover { if $0 { shown = true } }
        .onKeyPress(.escape) { guard shown else { return .ignored }; shown = false; return .handled }
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: Spacing.s) { content }.font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).frame(width: 300, alignment: .leading).padding(.vertical, Spacing.m).padding(.horizontal, Spacing.l)
        }
    }
}
extension InfoButton where Content == Text {
    init(_ text: String, label: String = "More about this", help: Bool = false) { self.init(label: label, help: help) { Text(text) } }
}

// MARK: Measures

/// A label, a count with monospaced digits and an accent fill. No percentages.
struct ProgressBar: View {
    let label: String
    let count: String
    let value: Double
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack { Text(label); Spacer(); Text(count).foregroundStyle(Palette.secondaryLabel).monospacedDigit() }.font(.system(size: 13))
            Capsule().fill(Color(nsColor: .separatorColor)).frame(height: 6)
                .overlay(alignment: .leading) { GeometryReader { Capsule().fill(Palette.accent).frame(width: $0.size.width * clamp(value)) } }
        }.accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(count)
    }
}
/// How far a measure has come toward a goal: a 10 pt track, an accent fill and a goal mark.
struct Meter: View {
    let label: String
    let text: String
    let value: Double
    var goal: Double?
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.primary.opacity(0.05)).overlay(Capsule().strokeBorder(Color(nsColor: .tertiaryLabelColor)))
                Capsule().fill(Palette.accent).frame(width: width * clamp(value))
                if let goal { Capsule().fill(.primary).frame(width: 2, height: 16).offset(x: width * clamp(goal) - 1, y: -3) }
            }.frame(height: 10)
        }.frame(height: 10)
            .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(text)
    }
}
/// Phrases being scored, oldest first: an outlined pill each, filled with the accent in steps as the phrase's models
/// answer, time out or fail, at most five and then "+N". One VoiceOver element, never announced.
struct ScoringQueue: View {
    let queue: [LiveRanking.Pending]
    /// What a pill is, for VoiceOver.
    var noun = "phrase"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(queue.prefix(5).enumerated()), id: \.element.id) { place, item in
                let pill = Capsule().fill(Color(nsColor: .textBackgroundColor))
                    .overlay(alignment: .leading) { Rectangle().fill(Palette.accent).frame(width: 26 * clamp(item.fill)).animation(nil, value: item.fill) }
                    .clipShape(Capsule()).overlay(Capsule().strokeBorder(Palette.secondaryLabel))
                    .frame(width: 26, height: 8).transition(.opacity)
                // With Reduce Motion a pill that changes place is drawn afresh, so it fades in where it now is.
                if reduceMotion { pill.id("\(item.id)-\(place)") } else { pill }
            }
            if queue.count > 5 { Text("+\(queue.count - 5)").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).monospacedDigit() }
        }
        .animation(.easeOut(duration: reduceMotion ? 0.2 : 0.3), value: queue.map(\.id))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(queue.count == 1 ? "1 \(noun) being scored" : "\(queue.count) \(noun)s being scored")
        .accessibilityHidden(queue.isEmpty)
    }
}
/// One score on a shared scale from `floor` to 100: a dot, and a band for where it could still land.
/// Decorative: the figure beside it is what VoiceOver reads.
struct ScorePlot: View {
    let value: Double?
    var low: Double?
    var high: Double?
    var floor = 50.0
    var accent = false
    var width: CGFloat = 96
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color(nsColor: .tertiaryLabelColor)).frame(height: 2)
            if let low, let high {
                Capsule().fill(accent ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Palette.secondaryLabel.opacity(0.75)))
                    .frame(width: max(0, x(high) - x(low)), height: 6).offset(x: x(low))
            }
            if let value {
                Circle().fill(.primary).frame(width: 10, height: 10).padding(1.5).background(Color(nsColor: .textBackgroundColor), in: .circle).offset(x: x(value) - 6.5)
            }
        }.frame(width: width, height: 13).accessibilityHidden(true)
    }
    private func x(_ v: Double) -> CGFloat { clamp((v - floor) / (100 - floor)) * width }
}
/// Words wrong in a table: the figure, a bar full at 30%, the dictation count and "early" under 30.
struct WordsWrongBar: View {
    let value: Double
    /// nil for a score on a fixed set, such as a model's held-out takes: no count and never early.
    let count: Int?
    var combined = false
    /// Test-set phrases are never early.
    var early = true
    var barWidth: CGFloat = 96
    /// In a table, the count sits at the column's end, under its header.
    var countAtEnd = false
    var body: some View {
        HStack(spacing: Spacing.s) {
            Text(percent(value)).fontWeight(combined ? .semibold : .regular).monospacedDigit()
            Capsule().fill(Color(nsColor: .separatorColor)).frame(width: barWidth, height: 6)
                .overlay(alignment: .leading) { Capsule().fill(Palette.accent).frame(width: barWidth * clamp(value / 0.3)) }
            if countAtEnd { Spacer(minLength: 0) }
            if let count { Text("\(count)").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit() }
            if early, let count, count < Score.trusted {
                Text("early").font(.meta).padding(.horizontal, 5).overlay(RoundedRectangle(cornerRadius: Radius.keyCap).strokeBorder(Palette.secondaryLabel))
            }
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("\(percent(value)) of words wrong" + (count.map { " over \($0) dictation\($0 == 1 ? "" : "s")\(early && $0 < Score.trusted ? ", early: too few to trust" : "")" } ?? ""))
    }
}
func clamp(_ value: Double) -> Double { value.isFinite ? max(0, min(1, value)) : 0 }

// MARK: Cards and rows

/// The tallest card's height in a grid of cards.
private struct CardHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
extension View {
    /// A card in an `evenCards` grid: it says how tall it is and takes the tallest one's height, so the cards line up.
    func evenCard(_ height: CGFloat) -> some View {
        frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .background(GeometryReader { Color.clear.preference(key: CardHeight.self, value: $0.size.height) })
    }
    /// The grid whose `evenCard`s share the tallest one's height.
    func evenCards(_ height: Binding<CGFloat>) -> some View { onPreferenceChange(CardHeight.self) { height.wrappedValue = $0 } }
    /// A card: the text background inside a hairline border.
    func cardStyle() -> some View {
        background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            .overlay(RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(Color(nsColor: .separatorColor)))
    }
}
/// Home's one card. A suggestion has a kicker and Not now and no glyph; a problem has the failed glyph and an alert.
struct NextCard: View {
    /// "Worth doing next" or "Next"; nil makes the card a problem.
    let kicker: String?
    let line: String
    var info: String?
    var action: String?
    var run: () -> Void = {}
    var notNow: (() -> Void)?
    var progress: ProgressBar?
    /// A second line under the problem's ("37 fixes and 1 model aren't in Fennec yet"), and the action's key.
    var detail: String?
    var key: (label: String, shortcut: KeyboardShortcut)?
    var body: some View {
        HStack(alignment: kicker == nil ? .top : .center, spacing: kicker == nil ? Spacing.m : Spacing.xl) {
            if kicker == nil { Glyph(kind: .failed).padding(.top, 3) }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let kicker { Text(kicker.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.4).foregroundStyle(Palette.secondaryLabel) }
                HStack(spacing: 6) { Text(line).font(.cardTitle).accessibilityAddTraits(.isHeader); if let info { InfoButton(info) } }
                if let detail { Text(detail).font(.system(size: 15)) }
                if let progress { progress.frame(maxWidth: 360).padding(.top, 6) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Spacing.s) {
                if let action, let key { keyButton(action, key.label, .primary, shortcut: key.shortcut, action: run) }
                else if let action { Button(action, action: run).buttonStyle(FennecButtonStyle(.primary)) }
                if let notNow { Button("Not now", action: notNow).buttonStyle(FennecButtonStyle()) }
            }
        }
        .padding(.vertical, Spacing.l).padding(.horizontal, 20)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
        .overlay { RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(kicker == nil ? Palette.danger : Palette.accent, lineWidth: 1.5) }
        .background { if kicker == nil { AlertElement(label: line) } }
        .accessibilityElement(children: .contain)
        .onAppear { if kicker == nil { AccessibilityNotification.Announcement(line).post() } }
        .onChange(of: kicker == nil ? line : nil) { _, problem in if let problem { AccessibilityNotification.Announcement(problem).post() } }
    }
}
/// The problem card's alert for assistive technology. SwiftUI has no alert role on macOS, so an AppKit element takes the
/// role web alerts have here (a group with the `AXApplicationAlert` subrole), named for the problem. It draws nothing and
/// takes no clicks, so the card's own buttons stay where they are for VoiceOver and the keyboard.
private struct AlertElement: NSViewRepresentable {
    let label: String
    func makeNSView(context: Context) -> AlertView { let view = AlertView(); view.setAccessibilityLabel(label); return view }
    func updateNSView(_ view: AlertView, context: Context) { view.setAccessibilityLabel(label) }
    final class AlertView: NSView {
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .group }
        override func accessibilitySubrole() -> NSAccessibility.Subrole? { NSAccessibility.Subrole(rawValue: "AXApplicationAlert") }
        override func accessibilityRoleDescription() -> String? { "alert" }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
/// "Yours", after the name of the speaker's own model.
struct YoursBadge: View {
    var body: some View { Text("Yours").font(.meta.weight(.semibold)).padding(.horizontal, 5).background(Palette.accentSoft, in: .rect(cornerRadius: Radius.keyCap)) }
}
/// A radio card for a choice between a few options, as in Setup's Your model.
struct OptionCard: View {
    let title: String
    var description: String?
    var recommended = false
    let selected: Bool
    let select: () -> Void
    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack(spacing: 10) {
                    Circle().fill(selected ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor))).frame(width: 18, height: 18)
                        .overlay { if selected { Circle().fill(Palette.onAccent).frame(width: 6, height: 6) } else { Circle().strokeBorder(Palette.secondaryLabel) } }
                    Text(title).font(.cardTitle).frame(maxWidth: .infinity, alignment: .leading)
                    if recommended { Label("Recommended", systemImage: "star.fill").font(.system(size: 13, weight: .semibold)).labelStyle(RecommendedLabel()) }
                }
                if let description { Text(description).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            .overlay(RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(selected ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(Color(nsColor: .tertiaryLabelColor)), lineWidth: selected ? 2 : 1))
            .contentShape(.rect(cornerRadius: Radius.textField))
        }.buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
    private struct RecommendedLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View { HStack(spacing: Spacing.xs) { configuration.icon.foregroundStyle(Palette.accent); configuration.title } }
    }
}
/// The phrase to read aloud while recording a set: opaque, never on glass.
struct PhraseCard: View {
    var category: String?
    let phrase: String
    var hint: String?
    /// The voice test keeps the card one height, its words centred, so the buttons below never move.
    var height: CGFloat?
    /// What VoiceOver reads instead of "Read this aloud" (Tune's dictation).
    var label: String?
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let category { Text(category).font(.meta).foregroundStyle(Palette.secondaryLabel) }
            Text(phrase).font(.system(size: 26, weight: .medium)).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            if let hint { Text(hint).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) }
        }
        .padding(Spacing.xl).frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .cardStyle()
        .accessibilityElement(children: .combine).accessibilityLabel(label.map { "\($0): \(phrase)" } ?? "Read this aloud: \(phrase)" + (hint.map { ". \($0)" } ?? ""))
    }
}
/// One reading of a marked word: its key cap, the text in the choice size and its sources.
/// The highlighted row is on `accentSoft` with a 3 pt accent bar on the leading edge.
struct ReadingRow: View {
    let key: String
    let text: String
    let sources: String
    var highlighted = false
    @AppStorage(DefaultsKey.textSize) private var textSize = "M"
    var body: some View {
        HStack(spacing: Spacing.m) {
            KeyCap(key: key)
            Text(text).font(.system(size: TextSize.choice(textSize))).frame(maxWidth: .infinity, alignment: .leading)
            Text(sources).font(.meta).foregroundStyle(Palette.secondaryLabel)
        }
        .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s).frame(minHeight: 40)
        .background(highlighted ? AnyShapeStyle(Palette.accentSoft) : AnyShapeStyle(Color.clear))
        .overlay(alignment: .leading) { if highlighted { Rectangle().fill(Palette.accent).frame(width: 3) } }
        .clipShape(.rect(cornerRadius: Radius.row)).contentShape(.rect)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(key.replacingOccurrences(of: "⇥", with: "Tab").replacingOccurrences(of: "⌘", with: "Command ")), \(text), \(sources)").accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}
struct FennecTheme: ViewModifier {
    func body(content: Content) -> some View { content.tint(Palette.accent).controlSize(.regular) }
}
extension View {
    /// The "Fennec" alert with an error's message, while there is one.
    func errorAlert(_ error: Binding<String?>) -> some View {
        alert("Fennec", isPresented: Binding(get: { error.wrappedValue != nil }, set: { if !$0 { error.wrappedValue = nil } })) { Button("OK") {} } message: { Text(error.wrappedValue ?? "") }
    }
}
func clock(_ seconds: Double) -> String { String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60) }
func percent(_ value: Double?) -> String { value.map { scorePercent($0*100) } ?? "—" }
/// A score already on 0 to 100, as "91.4%".
func scorePercent(_ value: Double) -> String { String(format: "%.1f%%", value) }
func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }
func dollars(_ value: Double, places: Int = 2) -> String { String(format: "$%.\(places)f", value) }
/// A cloud model's price per minute, to the tenth of a cent, or "Tokens".
func perMinute(_ price: Double?) -> String { price.map { dollars($0, places: $0 < 0.001 ? 4 : 3) } ?? "Tokens" }

import AppKit
import FennecKit
import SwiftUI

/// The Fennec window (spec › Fennec window): a sidebar of Home ⌘1, Dictations ⌘2 with its count to check, Models ⌘3,
/// Tuning ⌘4, Training ⌘5, Fennec Service ⌘6 and Settings ⌘7.
struct LibraryView: View {
    @ObservedObject var dictation: Dictation
    /// Fennec server's connection and session, for Training and Fennec Service.
    var train: Train?
    @State var section = Section.home
    @State var filter = DictationsView.Filter.all
    @State var selection = Set<String>()
    /// The gallery's Edit the text.
    var editing = false
    /// The gallery's Home, Models or Settings, in a given state.
    var detail: AnyView?
    /// The group of Settings another screen asked for: "Keys".
    @State var settingsGroup: String?
    /// New tune…, open on Tuning.
    @State var newTune: NewTune?
    enum Section: String, CaseIterable {
        case home = "Home", dictations = "Dictations", models = "Models", tuning = "Tuning", training = "Training", service = "Fennec Service", settings = "Settings"
        var icon: String {
            ["Home": "house", "Dictations": "text.alignleft", "Models": "square.stack.3d.up", "Tuning": "tuningfork", "Training": "arrow.triangle.2.circlepath", "Fennec Service": "server.rack",
             "Settings": "slider.horizontal.3"][rawValue]!
        }
    }
    var body: some View {
        NavigationSplitView {
            VStack(spacing: 2) {
                ForEach(Array(Section.allCases.enumerated()), id: \.element) { index, item in sidebarItem(item, key: index + 1) }
                Spacer()
                Text(Self.build).font(.meta).foregroundStyle(Palette.secondaryLabel).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Spacing.s)
            }.padding(Spacing.s).navigationSplitViewColumnWidth(200)
        } detail: {
            Group {
                if let detail { detail } else {
                    switch section {
                    case .home: HomeView(dictation: dictation, open: open)
                    case .dictations: DictationsView(dictation: dictation, filter: $filter, selection: $selection, editing: editing)
                    case .models: ModelsView(dictation: dictation, models: dictation.models)
                    case .tuning: TuningView(dictation: dictation, newTune: $newTune)
                    case .training: if let train { TrainingView(dictation: dictation, train: train, models: dictation.models, open: open) }
                    case .service: if let train { ServiceView(train: train) }
                    case .settings: SettingsView(dictation: dictation, group: $settingsGroup)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(minWidth: 1_000, minHeight: 600).modifier(FennecTheme())
            .onReceive(NotificationCenter.default.publisher(for: .fennecSection)) { if let value = $0.object as? Navigate.Destination { open(value) } }
    }
    /// The build in the sidebar's corner: a release's or nightly's version, which only release.sh stamps (with Sparkle's key).
    static var build: String {
        let info = Bundle.main.infoDictionary ?? [:]
        guard info["SUPublicEDKey"] != nil, let version = info["CFBundleShortVersionString"] as? String else { return "Development build" }
        return "Fennec \(version)"
    }
    private func sidebarItem(_ item: Section, key: Int) -> some View {
        let on = section == item, count = item == .dictations ? dictation.history.count { $0.toCheck != nil } : 0
        return Button { section = item } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: item.icon).frame(width: 20).foregroundStyle(Palette.accent)
                Text(item.rawValue)
                Spacer()
                if count > 0 {
                    Text("\(count)").font(.meta.weight(.semibold)).monospacedDigit().padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color(nsColor: .tertiaryLabelColor).opacity(0.4), in: .capsule)
                }
                Text("⌘\(key)").font(.meta).foregroundStyle(Palette.secondaryLabel)
            }
            .font(.system(size: 13)).padding(.horizontal, Spacing.s).frame(height: 28).contentShape(.rect)
            .background(on ? AnyShapeStyle(Palette.accentSoft) : AnyShapeStyle(Color.clear), in: .rect(cornerRadius: Radius.row))
        }.buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character("\(key)")), modifiers: .command)
            .accessibilityLabel(count > 0 ? "\(item.rawValue), \(count) to check" : item.rawValue).accessibilityAddTraits(on ? .isSelected : [])
    }
    /// A section, To check, or Settings' Keys.
    func open(_ destination: Navigate.Destination) {
        switch destination {
        case .dictations: filter = .all; section = .dictations
        case .toCheck: filter = .check; section = .dictations
        case .keys: settingsGroup = "Keys"; section = .settings
        case .settings: settingsGroup = nil; section = .settings
        case .models: section = .models
        case .tuning: section = .tuning
        case .newTune(let language, let source): section = .tuning; newTune = NewTune(language: language, source: source)
        case .training: section = .training
        case .service: section = .service
        default: section = .home
        }
    }
}

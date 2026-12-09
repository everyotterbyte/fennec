import AppKit
import AVFoundation
import ApplicationServices
import Combine
import FennecKit
import ServiceManagement
import SwiftUI

/// A Keychain-backed key field. Saving checks the key with a free provider request.
struct ProviderKey: View {
    let provider: String
    var changed: (Bool) -> Void = { _ in }
    @State private var value = ""
    @State private var hasKey = false
    @State private var status = ""
    @State private var accepted: Bool?
    @State private var checking = false
    @State private var check = 0
    private var name: String { KeyCheck.names[provider] ?? provider }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SecureField("\(name) API key", text: $value).textContentType(.password).autocorrectionDisabled().onSubmit(save)
                Button(value.isEmpty && hasKey ? "Remove key" : "Save key", action: save).disabled(value.isEmpty && !hasKey)
                WebLink(title: "Get a key", url: URL(string: ["openrouter": "https://openrouter.ai/settings/keys", "openai": "https://platform.openai.com/api-keys", "anthropic": "https://platform.claude.com/settings/keys"][provider]!)!)
            }
            HStack(spacing: 6) {
                if checking { ProgressView().controlSize(.small) }
                else { Image(systemName: accepted == true ? "checkmark.circle.fill" : accepted == false ? "exclamationmark.triangle.fill" : hasKey ? "key" : "circle.dashed").foregroundStyle(accepted == false ? Color.orange : accepted == true ? Color.green : Color.secondary) }
                Text(status).textSelection(.enabled)
                if accepted == false, hasKey, !checking { Button("Check again", action: verify).buttonStyle(.fennecLink) }
            }.font(.caption).foregroundStyle(.secondary).accessibilityElement(children: .combine)
        }.onAppear(perform: refresh)
    }
    private func save() {
        guard !value.isEmpty || hasKey else { return }
        do {
            try Keys.set(provider, value: value); value = ""; refresh()
            if hasKey { verify() } else { check += 1; checking = false; accepted = nil; changed(false) }
        } catch { status = error.localizedDescription }
    }
    /// Only a rejected key reports unusable: offline or provider errors keep the saved key usable.
    private func verify() {
        check += 1; let current = check
        checking = true; status = "Checking the key with \(name)…"
        Task {
            var result: (Bool, String, Bool)
            do {
                guard let key = try Keys.get(provider) else { if check == current { checking = false; refresh() }; return }
                try await KeyCheck.verify(provider, key: key)
                result = (true, "Key works · stored in macOS Keychain", true)
            } catch { result = (false, error.localizedDescription, !(error is KeyCheck.Rejected)) }
            guard check == current else { return }
            checking = false; accepted = result.0; status = result.1; changed(result.2)
        }
    }
    private func refresh() {
        do { hasKey = try Keys.get(provider) != nil; status = hasKey ? "Key saved in macOS Keychain" : "No key saved"; if !hasKey { accepted = nil } }
        catch { status = error.localizedDescription }
    }
}
/// Settings (spec › Settings): one grouped page. Dictating, Microphone, Pasting, Keys and Fennec.
struct SettingsView: View {
    @ObservedObject var dictation: Dictation
    /// The group another screen asked for, scrolled to: "Keys".
    @Binding var group: String?
    /// Only a release updates itself, so only a release offers nightly builds.
    var updates = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil
    @AppStorage(DefaultsKey.nightlyUpdates) private var nightly = false
    @AppStorage(DefaultsKey.soundCues) private var soundCues = true
    @AppStorage(DefaultsKey.textSize) private var textSize = "M"
    @StateObject private var microphone = MicrophoneStatus()
    @StateObject private var access = AccessibilityStatus()
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var keys: [String: Bool] = [:]
    @State private var editing: String?
    @State private var removing: String?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
        Text("Settings").font(.windowTitle).accessibilityAddTraits(.isHeader).padding(.horizontal, Spacing.xl).padding(.top, Spacing.l)
        ScrollViewReader { proxy in
            Form {
                Section("Dictating") {
                    LabeledContent("Shortcut") { ShortcutField() }
                    LabeledContent("Text size") {
                        HStack(spacing: Spacing.l) {
                            Picker("Text size", selection: $textSize) { ForEach(["S", "M", "L", "XL"], id: \.self) { Text($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                            Text("Friday at half past ten").font(.system(size: TextSize.suggestion(textSize))).lineLimit(1).accessibilityHidden(true)
                        }
                    }
                    LabeledContent("Sounds") { Toggle("Play a sound when listening starts and stops", isOn: $soundCues).toggleStyle(.checkbox) }
                    // English can't be removed; a language can be added when a cloud model in the catalog hears it, and has a voice
                    // test (spec › Languages).
                    LabeledContent("Languages") {
                        VStack(alignment: .trailing, spacing: Spacing.s) {
                            Text(Language.name(Language.english))
                            ForEach(dictation.languages.dropFirst(), id: \.self) { code in
                                HStack(spacing: Spacing.m) {
                                    Text(Language.name(code))
                                    if !Language.unspaced.contains(code) {
                                        Button("Voice test…") { Navigate.to(.voiceTest(code)) }.buttonStyle(FennecButtonStyle()).accessibilityLabel("Voice test in \(Language.name(code))")
                                    }
                                    Button("Remove") { dictation.removeLanguage(code) }.buttonStyle(FennecButtonStyle()).accessibilityLabel("Remove \(Language.name(code))")
                                }
                            }
                            Menu("Add a language…") {
                                ForEach(dictation.addableLanguages, id: \.self) { code in Button(Language.name(code)) { dictation.addLanguage(code) } }
                            }.fixedSize().disabled(dictation.addableLanguages.isEmpty)
                        }
                    }
                }
                Section("Microphone") {
                    LabeledContent("Microphone") {
                        HStack(spacing: Spacing.m) {
                            MicrophonePicker()
                            switch microphone.access {
                            case .authorized: StatusLine(kind: .done, text: "Allowed")
                            case .notDetermined: Button("Allow the microphone…") { _ = microphone.ask() }.buttonStyle(FennecButtonStyle(.primary))
                            default:
                                StatusLine(kind: .failed, text: "Not allowed")
                                Button("Allow the microphone…") { _ = microphone.ask() }.buttonStyle(FennecButtonStyle(.primary))
                            }
                        }
                    }
                }
                Section("Pasting") {
                    LabeledContent("Paste at the cursor") {
                        if access.trusted { StatusLine(kind: .done, text: "Allowed") } else {
                            HStack(spacing: Spacing.m) {
                                StatusLine(kind: .warning, text: "Not allowed yet")
                                Button("Open System Settings…") { AccessibilityStatus.openSettings() }.buttonStyle(FennecButtonStyle())
                            }
                        }
                    }
                }
                Section {
                    key("openrouter", "OpenRouter")
                    key("openai", "OpenAI · optional")
                    key("anthropic", "Anthropic · optional")
                } header: {
                    HStack(spacing: 6) {
                        Text("Keys")
                        InfoButton("Keys are kept in your Mac’s keychain and sent only to their own service. An OpenAI or Anthropic key calls that LLM directly instead of through OpenRouter.")
                    }.id("Keys")
                }
                // set: wraps changeLogin in a closure: Swift 6.3 (Xcode 26) crashes converting the method itself.
                Section("Fennec") {
                    LabeledContent("Start") { Toggle("Open Fennec when I log in", isOn: Binding(get: { login }, set: { changeLogin($0) })).toggleStyle(.checkbox) }
                    if updates {
                        LabeledContent("Updates") {
                            Toggle("Get nightly builds for testing", isOn: Binding(get: { nightly }, set: {
                                nightly = $0; NotificationCenter.default.post(name: .updateChannelChanged, object: nil)
                            })).toggleStyle(.checkbox)
                        }
                    }
                    LabeledContent("Your data") {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([dictation.store.root]) }.buttonStyle(FennecButtonStyle())
                    }
                    LabeledContent("Setup") {
                        HStack(spacing: Spacing.s) {
                            Button("Run setup again…") { Navigate.to(.setupAgain) }.buttonStyle(FennecButtonStyle())
                            Button("Watch “How Fennec works”") { Navigate.to(.explainer) }.buttonStyle(FennecButtonStyle())
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .onChange(of: group, initial: true) { _, value in if let value { proxy.scrollTo(value, anchor: .top); group = nil } }
        }
        }
        .onAppear { refresh(); access.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text(keys[editing ?? ""] == true ? "Replace the key" : "Add a key").font(.cardTitle).accessibilityAddTraits(.isHeader)
                ProviderKey(provider: editing ?? "openrouter") { _ in changed() }
                HStack { Spacer(); Button { editing = nil } label: { KeyLabel(title: "Done", key: "Esc") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction) }
            }.padding(Spacing.xl).frame(width: 520).modifier(FennecTheme())
        }
        .confirmationDialog("Remove the \(removing.map { KeyCheck.names[$0] ?? $0 } ?? "") key?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { provider in
            Button("Remove", role: .destructive) {
                do { try Keys.set(provider, value: ""); changed() } catch { self.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("It is removed from your Mac’s keychain.") }
        .errorAlert($error)
    }
    @ViewBuilder private func key(_ provider: String, _ label: String) -> some View {
        LabeledContent(label) {
            HStack(spacing: Spacing.m) {
                if provider == "openrouter" { openRouterState }
                else if keys[provider] == true { StatusLine(kind: .done, text: "Saved") }
                if keys[provider] == true {
                    Button("Replace…") { editing = provider }.buttonStyle(FennecButtonStyle(provider == "openrouter" && [.rejected, .noCredit].contains(dictation.key) ? .primary : .secondary))
                    Button("Remove…") { removing = provider }.buttonStyle(FennecButtonStyle(.destructive))
                } else { Button("Add a key…") { editing = provider }.buttonStyle(FennecButtonStyle(provider == "openrouter" ? .primary : .secondary)) }
            }
        }
    }
    @ViewBuilder private var openRouterState: some View {
        switch dictation.key {
        case .works(let left)?: StatusLine(kind: .done, text: left.map { "Key works · \(dollars($0)) of credit left" } ?? "Key works")
        case .rejected?: StatusLine(kind: .failed, text: "OpenRouter didn’t accept this key")
        case .noCredit?: StatusLine(kind: .failed, text: "No credit left on this key")
        case .noCombiner?: StatusLine(kind: .warning, text: "This key can’t use GPT-6 Luna or Claude Haiku 4.5")
        case .noSpeech?: StatusLine(kind: .warning, text: "This key can’t use any speech model")
        case .offline?: StatusLine(kind: .warning, text: "Couldn’t reach OpenRouter")
        case nil: if keys["openrouter"] == true { StatusLine(kind: .waiting, text: "Saved") } else { StatusLine(kind: .failed, text: "No key") }
        }
    }
    private func refresh() {
        microphone.refresh()
        for provider in ["openrouter", "openai", "anthropic"] { keys[provider] = ((try? dictation.readKey(provider)) ?? nil) != nil }
    }
    private func changed() { refresh(); dictation.models.refreshKeys(); dictation.checkKey() }
    private func changeLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            login = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { error = "Allow Fennec in System Settings › General › Login Items." }
        } catch { self.error = error.localizedDescription }
    }
}
/// The dictation shortcut; click to record a new one.
struct ShortcutField: View {
    @StateObject private var control = ShortcutControl()
    var body: some View {
        ShortcutRecorder(control: control).frame(width: 220, height: 30)
            .accessibilityRepresentation { Button("Dictation shortcut, \(control.label)") { control.button?.record() } }
    }
}
@MainActor private final class ShortcutControl: ObservableObject {
    @Published var label = GlobalShortcut.label
    weak var button: ShortcutButton?
}
private struct ShortcutRecorder: NSViewRepresentable {
    @ObservedObject var control: ShortcutControl
    func makeNSView(context: Context) -> ShortcutButton {
        let button = ShortcutButton(); control.button = button; button.changed = { control.label = $0 }; button.title = GlobalShortcut.label; button.bezelStyle = .rounded; button.target = button; button.action = #selector(ShortcutButton.record); button.setAccessibilityLabel("Dictation shortcut, click to record a new shortcut")
        return button
    }
    func updateNSView(_ view: ShortcutButton, context: Context) {}
}
private final class ShortcutButton: NSButton {
    private var recording = false
    var changed: ((String) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    @objc func record() { GlobalShortcut.current?.suspend(); recording = true; title = "Press shortcut…"; changed?(title); window?.makeFirstResponder(self) }
    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if event.keyCode != 53 {
            do { guard let current = GlobalShortcut.current else { throw FennecError("The shortcut service is unavailable. Restart Fennec.") }; try current.update(event); toolTip = nil }
            catch { toolTip = error.localizedDescription; let alert = NSAlert(); alert.messageText = "Shortcut not changed"; alert.informativeText = error.localizedDescription; alert.runModal() }
        }
        do { try GlobalShortcut.current?.resume() } catch { toolTip = error.localizedDescription }
        recording = false; title = GlobalShortcut.label; changed?(title)
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { if recording { keyDown(with: event); return true }; return super.performKeyEquivalent(with: event) }
    override func resignFirstResponder() -> Bool { try? GlobalShortcut.current?.resume(); recording = false; title = GlobalShortcut.label; changed?(title); return super.resignFirstResponder() }
}

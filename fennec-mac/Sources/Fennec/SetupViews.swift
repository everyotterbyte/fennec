import AppKit
import FennecKit
import SwiftUI

/// The Setup window's content: the explainer, then the wizard steps.
struct SetupView: View {
    @ObservedObject var setup: Setup
    let voiceTest: VoiceTest
    /// Record training speech, opened from Your model on Setup's step bar.
    let training: VoiceTest
    @ObservedObject var dictation: Dictation
    var body: some View {
        switch setup.step {
        case .explainer: ExplainerView { setup.step = .key }
        case .key: KeyStep(setup: setup)
        case .voiceTest where setup.picking:
            ModelPicker(steps: Setup.steps, current: 1, title: "Pick your models", models: setup.speechModels.filter { dictation.models.isReady($0) }, chosen: $setup.picked,
                        primary: "Use these models", back: { setup.picking = false }, message: setup.pickMessage, done: pick)
        case .voiceTest: VoiceTestStep(setup: setup, voiceTest: voiceTest, dictation: dictation)
        case .yourModel where setup.recording:
            // Until Train exists, recording goes on to Done.
            RecordTrainingView(voiceTest: training, dictation: dictation, steps: Setup.steps, current: 2, back: { setup.recording = false }, done: { setup.recording = false; setup.step = .done })
        case .yourModel: YourModelStep(setup: setup)
        case .done: DoneStep(setup: setup)
        }
    }
    /// Pick your models' Use these models: the voice test's tune ends, finished from 10 phrases or else removed.
    private func pick() {
        setup.usePicked()
        if !setup.picking { voiceTest.endTune(used: false) }
    }
}

// MARK: 1 Key

private struct KeyStep: View {
    @ObservedObject var setup: Setup
    @State private var shown = false
    @FocusState private var focused: Bool
    /// Whether the last copy reached the clipboard; nil before the first.
    @State private var copied: Bool?
    var body: some View {
        WizardWindow(steps: Setup.steps, current: 0, title: "Add your OpenRouter key",
                     subtitle: "Enter an OpenRouter key with access to speech-to-text models and to Luna or Haiku.",
                     onBack: setup.back, primary: setup.canCheckAgain ? "Check again" : "Continue",
                     primaryDisabled: !setup.keyWorks && !setup.canCheckAgain, ruby: true) {
            if setup.keyWorks { setup.step = .voiceTest } else if setup.canCheckAgain { setup.checkKey() }
        } content: {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    Text("OpenRouter key").font(.system(size: 15, weight: .semibold))
                    InfoButton(label: "About OpenRouter keys", help: true) { about }
                }
                HStack(spacing: Spacing.s) {
                    Group {
                        if shown { TextField("OpenRouter key", text: $setup.key, prompt: Text("sk-or-v1-…")) }
                        else { SecureField("OpenRouter key", text: $setup.key, prompt: Text("sk-or-v1-…")) }
                    }
                    .textFieldStyle(.roundedBorder).font(.system(size: 15, design: .monospaced)).autocorrectionDisabled()
                    .textContentType(nil).focused($focused).labelsHidden()
                    Button(shown ? "Hide" : "Show") { shown.toggle() }.buttonStyle(FennecButtonStyle())
                        .accessibilityLabel(shown ? "Hide the key" : "Show the key")
                    keyButton("Paste", "⌘V", shortcut: KeyboardShortcut("v", modifiers: .command)) {
                        if let text = NSPasteboard.general.string(forType: .string) { setup.key = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                }.controlSize(.large)
                status.frame(minHeight: 44, alignment: .topLeading).padding(.top, Spacing.xs)
                if !setup.keyWorks {
                    HStack(spacing: Spacing.l) {
                        WebLink(title: "How to get a key", url: OpenRouterKey.guide, shortcut: ("⌘G", KeyboardShortcut("g", modifiers: .command)))
                        // An action, not a link, though it looks like its neighbour.
                        Button(action: copyPrompt) { KeyLabel(title: copyTitle, key: "⌘⇧C") }
                        .buttonStyle(.fennecLink).accessibilityRemoveTraits(.isLink).keyboardShortcut("c", modifiers: [.command, .shift])
                        .help("Your agent can walk you through getting the key in your browser.")
                    }.font(.system(size: 15))
                }
            }
        }
        .onAppear { focused = setup.key.isEmpty }
        .onChange(of: setup.keyStatus) { _, _ in if let text = statusText { AccessibilityNotification.Announcement(text).post() } }
    }
    @ViewBuilder private var status: some View {
        if setup.checking {
            HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Checking with OpenRouter…").font(.system(size: 15)) }.accessibilityElement(children: .combine)
        } else if let status = setup.keyStatus, let text = statusText {
            StatusLine(kind: { switch status { case .works: .done; case .rejected, .noCombiner, .noSpeech: .failed; case .noCredit, .offline: .warning } }(), text: text)
        }
    }
    private var statusText: String? {
        switch setup.keyStatus {
        case .works(let left): left.map { "Key works, with \(dollars($0)) left on this key." } ?? "Key works."
        case .rejected: "OpenRouter didn’t accept this key."
        case .noCombiner: "This key can’t use Luna or Haiku. Allow one of them for this key on OpenRouter, then check again."
        case .noSpeech: "This key can’t use any speech models. Allow some for this key on OpenRouter, then check again."
        case .noCredit: "This key has no credit left. Raise its limit or add credit on OpenRouter, then check again."
        case .offline: "Can’t reach OpenRouter. Check your connection, then check again."
        case nil: nil
        }
    }
    private var copyTitle: String {
        switch copied { case true?: "Prompt copied"; case false?: "Couldn’t copy, try again"; case nil: "Copy a prompt for your AI agent" }
    }
    private func copyPrompt() {
        PasteTarget.clipboard.clearContents()
        let ok = PasteTarget.clipboard.setString(OpenRouterKey.agentPrompt(speech: setup.dictation.models.cloudSpeech), forType: .string)
        copied = ok
        AccessibilityNotification.Announcement(ok ? "Prompt copied. Paste it to your AI agent." : "Couldn’t copy the prompt. Try again.").post()
    }
    @ViewBuilder private var about: some View {
        let cost = setup.voiceTestCost
        let extra = cost.tokenPriced.isEmpty ? "" : ", plus usage for \(ListFormatter.localizedString(byJoining: cost.tokenPriced)), billed by tokens"
        Text("No key yet? Create one at [openrouter.ai/settings/keys](https://openrouter.ai/settings/keys) and add a little credit.")
        Text(verbatim: "The voice test costs about \(dollars(cost.low)) to \(dollars(cost.high)) for 20 phrases\(extra). A dictation costs a fraction of a cent.")
        Text("Fennec keeps the key in your Mac’s keychain and sends it only to OpenRouter.")
    }
}

// MARK: 2 Voice test

/// The introduction, the recording session with the live ranking, and Results: Setup's step, or without `setup` a tune
/// with a voice test, with no step bar, which `close` closes.
struct VoiceTestStep: View {
    var setup: Setup?
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    var close: () -> Void = {}
    var body: some View {
        let steps = setup == nil ? [] : Setup.steps
        if voiceTest.showingResults { VoiceResults(setup: setup, voiceTest: voiceTest, dictation: dictation, steps: steps, close: close) }
        else if voiceTest.session { VoiceRecording(voiceTest: voiceTest, dictation: dictation, steps: steps) }
        else { VoiceIntroduction(setup: setup, voiceTest: voiceTest, dictation: dictation, steps: steps, close: close) }
    }
}

private struct VoiceIntroduction: View {
    let setup: Setup?
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let close: () -> Void
    @StateObject private var microphone = MicrophoneStatus()
    @State private var asking = false
    @State private var startingOver = false
    private var resumed: Bool { voiceTest.keptCount > 0 || voiceTest.take != .idle }
    /// Another language: Tune's key and cost lines, the key's trouble first, then no model it can rank, and its phrases
    /// written before Start.
    private var other: Bool { setup == nil }
    /// The key's status for this test: while the phrases are unwritten, a key that can use neither Luna nor Haiku is trouble.
    private var status: OpenRouterKey.Status? { KeyStatus.works(dictation.key) && voiceTest.phrases.isEmpty && dictation.phraseWriter == nil ? .noCombiner : dictation.key }
    private var keyWorks: Bool { !other || !dictation.noKey && status != .noCombiner && KeyStatus.works(status) }
    private var noModel: Bool { other && keyWorks && voiceTest.rankingModels.isEmpty }
    private var canWrite: Bool { other && keyWorks && !noModel }
    /// Start over… once there is something to start over; Setup's Pick models myself… stays beside it.
    private var extra: AnyView? {
        let startOver = !other && resumed && voiceTest.setID != nil && keyWorks && !noModel
        guard startOver || !other else { return nil }
        return AnyView(HStack(spacing: Spacing.s) {
            if !other { Button("Pick models myself…") { asking = true }.buttonStyle(FennecButtonStyle()) }
            if startOver { Button("Start over…") { startingOver = true }.buttonStyle(FennecButtonStyle()) }
        })
    }
    private var primary: String {
        if !keyWorks { return KeyStatus.fixTitle(status, missing: dictation.noKey) }
        if noModel { return "Done" }
        if voiceTest.notWritten { return "Try again" }
        return !microphone.allowed ? "Allow microphone…" : resumed ? "Continue" : "Start"
    }
    var body: some View {
        let again = other && voiceTest.language == Language.english && !resumed
        WizardWindow(steps: steps, current: 1, title: again ? "Take the voice test again" : (resumed ? "Continue the voice test" : "Take the voice test") + voiceTest.inLanguage,
                     aside: resumed ? "\(voiceTest.keptCount) kept" : nil, back: other ? "Cancel" : "Back", onBack: setup?.back ?? close, primary: primary,
                     primaryDisabled: canWrite && voiceTest.writing || !keyWorks && status == nil && !dictation.noKey,
                     extra: extra, ruby: true, onPrimary: next) {
            VStack(alignment: .leading, spacing: 0) {
                if resumed, voiceTest.standing.phrases > 0 {
                    RankingSoFar(enough: RecordedEnough(standing: voiceTest.standing), names: voiceTest.standing.top.map(dictation.name))
                } else {
                    VStack(alignment: .leading, spacing: 20) {
                        WizardPoint(number: 1, text: "Read short phrases aloud, at your own pace")
                        WizardPoint(number: 2, text: "Watch the speech models get ranked on your voice")
                        HStack(alignment: .top, spacing: Spacing.s) {
                            WizardPoint(number: 3, text: "Stop when Fennec says you’ve recorded enough")
                            InfoButton(label: "About the voice test", help: true) {
                                Text("Recording never stops on silence, and you can record a phrase again.")
                                Text("Every phrase you keep goes to every speech model. Most people have recorded enough after 15 to 25 phrases.")
                                Text("Take a break whenever you like.")
                            }.padding(.top, 4)
                        }
                    }.padding(.top, Spacing.s).padding(.bottom, Spacing.xl)
                }
                if other { lines.padding(.bottom, Spacing.l) }
                MicrophoneRow(allowed: microphone.allowed, message: voiceTest.message)
            }
        }
        .sheet(isPresented: $asking) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text("Pick models without the voice test?").font(.cardTitle).accessibilityAddTraits(.isHeader)
                Text("Which models hear you best is often a surprise. You can take the voice test later.").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.s) {
                    Spacer()
                    Button("Pick models myself") { asking = false; setup?.picking = true }.buttonStyle(FennecButtonStyle())
                    Button { asking = false } label: { KeyLabel(title: "Take the voice test", key: "↩") }.buttonStyle(FennecButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 400).modifier(FennecTheme()).onExitCommand { asking = false }
        }
        .sheet(isPresented: $startingOver) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text("Start the voice test over?").font(.cardTitle).accessibilityAddTraits(.isHeader)
                Text("This voice test’s recordings and the models’ answers will be deleted.").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.s) {
                    Spacer()
                    Button("Start over") { startingOver = false; voiceTest.startOver() }.buttonStyle(FennecButtonStyle())
                    Button { startingOver = false } label: { KeyLabel(title: "Cancel", key: "↩") }.buttonStyle(FennecButtonStyle(.primary)).keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 400).modifier(FennecTheme()).onExitCommand { startingOver = false }
        }
        .onAppear { microphone.refresh() }
        // Another language's phrases are written once it can be tested; a failure waits for Try again.
        .task(id: canWrite) { if canWrite && !voiceTest.notWritten { voiceTest.writePhrases() } }
        .onChange(of: voiceTest.notWritten) { _, failed in if failed { AccessibilityNotification.Announcement("Fennec couldn’t write the phrases.").post() } }
    }
    /// Another language: the key's trouble, no model, or the cost and the phrases being written.
    @ViewBuilder private var lines: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if !keyWorks { KeyStatus(key: status, missing: dictation.noKey) }
            else if noModel { StatusLine(kind: .warning, text: "No model your key can use hears \(voiceTest.languageName)" + (voiceTest.language == Language.mixed ? " together" : "")) }
            else {
                let cost = Setup.voiceTestCost(voiceTest.rankingModels)
                HStack(spacing: Spacing.s) {
                    Text("About ") + Text(dollars(cost.high)).bold().monospacedDigit() + Text(" for 20 phrases · sent through OpenRouter")
                    InfoButton(label: "About the cost") {
                        if !cost.tokenPriced.isEmpty { Text("\(ListFormatter.localizedString(byJoining: cost.tokenPriced)) can add a little, billed by tokens.") }
                        Text("Your audio goes through OpenRouter to each model’s lab.")
                    }
                }.font(.system(size: 15))
                if voiceTest.writing {
                    HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Writing your phrases…").font(.system(size: 15)) }.accessibilityElement(children: .combine)
                } else if voiceTest.notWritten {
                    StatusLine(kind: .failed, text: "Fennec couldn’t write the phrases")
                    // Try again on ⌘R too, while it is the default button.
                    Button("Try again", action: voiceTest.writePhrases).keyboardShortcut("r", modifiers: .command).hidden().frame(width: 0, height: 0)
                }
            }
        }.frame(minHeight: 44, alignment: .topLeading)
    }
    /// The default button is the next thing to do: the key's fix, Done with no model, Try again, allow the microphone, then start.
    private func next() {
        if !keyWorks { KeyStatus.fix(dictation) }
        else if noModel { close() }
        else if voiceTest.notWritten { voiceTest.writePhrases() }
        else if microphone.ask() { voiceTest.startVoiceTest() }
    }
}

private struct VoiceRecording: View {
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    @State private var asking = false
    /// The ranking's summary waits while a take records, so VoiceOver never talks into the microphone.
    @State private var unsaid: String?
    var body: some View {
        let finished = voiceTest.done, standing = voiceTest.standing
        WizardWindow(steps: steps, current: 1, title: finished ? "All \(voiceTest.phrases.count) phrases" : "Phrase \(voiceTest.keptCount + 1)",
                     aside: "\(voiceTest.keptCount) kept · \(voiceTest.phrases.count) at most", back: "Take a break", backKey: "b", onBack: voiceTest.pause,
                     primary: "That’s enough", primaryDisabled: !standing.canStop || voiceTest.take == .starting, primaryStyle: finished ? .primary : .secondary,
                     primaryShortcut: KeyboardShortcut(.return, modifiers: .command), primaryGlyph: standing.settled && !finished ? .done : nil, onPrimary: enough) {
            HStack(alignment: .top, spacing: Spacing.xl) {
                RecordingColumn(voiceTest: voiceTest, card: PhraseCard(phrase: finished ? "That was the last phrase." : voiceTest.phrase.text,
                                                                        hint: finished ? nil : voiceTest.phrase.spokenHint.map { "Say it as: \($0)" }, height: 216)) { state } below: {
                    if !finished { buttons.padding(.top, Spacing.m) }
                    // Its height is kept, so the buttons never move as pills come and go.
                    ScoringQueue(queue: voiceTest.queue).frame(height: 18, alignment: .leading).padding(.top, Spacing.m)
                    problem
                }
                RankingPanel(ranking: voiceTest.ranking, dictation: dictation, noun: "phrase", count: voiceTest.keptCount, trouble: voiceTest.trouble, spent: voiceTest.spent,
                             retry: { voiceTest.evaluate(retry: true) }).frame(width: 408)
            }
        }
        .sheet(isPresented: $asking) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text("Keep the take you just recorded?").font(.cardTitle).accessibilityAddTraits(.isHeader)
                HStack(spacing: Spacing.s) {
                    Spacer()
                    Button("Discard it") { asking = false; voiceTest.discard(); voiceTest.showResults() }.buttonStyle(FennecButtonStyle())
                    keyButton("Keep it", "↩", .primary, shortcut: .defaultAction) { asking = false; voiceTest.keep(); voiceTest.showResults() }
                }
            }.padding(20).frame(width: 400).modifier(FennecTheme()).onExitCommand { asking = false }
        }
        .onChange(of: voiceTest.take) { _, take in
            let announcement: String? = switch take {
            case .recording: "Listening."
            case .review: "Recorded, \(Int(voiceTest.info?.duration ?? 0)) seconds.\(voiceTest.quiet ? " Very quiet." : "")"
            default: nil
            }
            if let announcement { AccessibilityNotification.Announcement(announcement).post() }
            if !voiceTest.recording, let unsaid { AccessibilityNotification.Announcement(unsaid).post(); self.unsaid = nil }
        }
        .onChange(of: standing.phrases) { _, phrases in
            guard phrases > 0 else { return }
            say("Phrase \(phrases) scored by all \(standing.order.count) models. Top 4: \(ListFormatter.localizedString(byJoining: standing.top.map(dictation.name))). Recorded enough? \(standing.word).")
        }
        .onChange(of: voiceTest.trouble) { _, trouble in if let trouble { say(trouble + " You can keep recording.") } }
        .onChange(of: voiceTest.message) { _, message in if !message.isEmpty { say(message) } }
    }
    /// VoiceOver hears the ranking and its trouble at once, or after the take if one is recording, so nothing is spoken into it.
    private func say(_ text: String) {
        if voiceTest.recording { unsaid = [unsaid, text].compactMap { $0 }.joined(separator: " ") } else { AccessibilityNotification.Announcement(text).post() }
    }
    /// A take that couldn't start or be saved, and how to fix it.
    @ViewBuilder private var problem: some View {
        if !voiceTest.message.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s) {
                StatusLine(kind: .warning, text: voiceTest.message).textSelection(.enabled)
                if Recorder.access != .authorized {
                    Button("Open System Settings…") { Need.microphone.open() }
                        .buttonStyle(FennecButtonStyle())
                }
            }.padding(.top, Spacing.m)
        }
    }
    /// That's enough: a take still open is asked about first.
    private func enough() {
        guard voiceTest.standing.canStop else { return }
        if voiceTest.recording { voiceTest.stop() }
        if case .review = voiceTest.take { asking = true } else { voiceTest.showResults() }
    }
    @ViewBuilder private var state: some View {
        HStack(spacing: Spacing.s) {
            switch voiceTest.take {
            case .idle:
                if let undo = voiceTest.undoable {
                    if undo.kept { Glyph(kind: .done) }
                    Text(undo.kept ? "Phrase \(voiceTest.keptCount) kept" : "Take discarded").font(.system(size: 15, weight: .semibold))
                    keyButton("Undo", "⌘Z", .plain, shortcut: KeyboardShortcut("z", modifiers: .command), action: voiceTest.undo)
                } else if voiceTest.done { Glyph(kind: .done); Text("Every phrase is recorded").font(.system(size: 15, weight: .semibold)) }
            case .starting: Glyph(kind: .running); Text("Opening the microphone…").font(.system(size: 15))
            case .recording: Glyph(kind: .record); Text("Listening \(clock(voiceTest.elapsed))").font(.status)
            case .review:
                Glyph(kind: voiceTest.quiet ? .warning : .done)
                Text("Recorded \(clock(voiceTest.info?.duration ?? 0))").font(.status)
                if voiceTest.quiet { Text("Very quiet").font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel) }
                keyButton("Play", "P", .plain, shortcut: KeyboardShortcut("p", modifiers: [])) { voiceTest.play() }
            }
        }.accessibilityElement(children: .contain)
    }
    /// The buttons keep their places from state to state, so the focus stays on the one just pressed.
    @ViewBuilder private var buttons: some View {
        HStack(spacing: Spacing.s) {
            switch voiceTest.take {
            case .idle, .starting:
                keyButton("Record", "↩", .primary, shortcut: .defaultAction, action: voiceTest.record).disabled(voiceTest.take == .starting)
                keyButton("Skip", "S", shortcut: KeyboardShortcut("s", modifiers: []), action: voiceTest.skip).disabled(voiceTest.take == .starting)
            case .recording:
                keyButton("Done", "↩", .primary, shortcut: .defaultAction, action: voiceTest.stop)
                keyButton("Cancel", "Esc", shortcut: .cancelAction, action: voiceTest.cancelTake)
            case .review where voiceTest.quiet:
                keyButton("Record again", "↩", .primary, shortcut: .defaultAction, action: voiceTest.record)
                Button("Keep", action: voiceTest.keep).buttonStyle(FennecButtonStyle())
                keyButton("Discard", "Esc", shortcut: .cancelAction, action: voiceTest.discard)
            case .review:
                keyButton("Keep", "↩", .primary, shortcut: .defaultAction, action: voiceTest.keep)
                keyButton("Record again", "R", shortcut: KeyboardShortcut("r", modifiers: []), action: voiceTest.record)
                keyButton("Discard", "Esc", shortcut: .cancelAction, action: voiceTest.discard)
            }
        }.controlSize(.large)
    }
}

/// Results: every model in the ranking's order, the top 4 ticked, and Use these models (for Bulgarian).
private struct VoiceResults: View {
    let setup: Setup?
    @ObservedObject var voiceTest: VoiceTest
    @ObservedObject var dictation: Dictation
    let steps: [String]
    let close: () -> Void
    var body: some View {
        let standing = voiceTest.standing, chosen = voiceTest.selected.count
        let primary = setup != nil || voiceTest.language == Language.english ? "Use these models"
            : voiceTest.language == Language.mixed ? "Use these models when mixing" : "Use these models for \(voiceTest.languageName)"
        WizardWindow(steps: steps, current: 1, title: standing.settled ? "Fennec found your models" : "Your best models so far", aside: "\(standing.phrases) phrases",
                     back: "Record more phrases", backDisabled: voiceTest.done, onBack: recordMore, primary: primary,
                     primaryDisabled: chosen == 0, extra: setup == nil ? AnyView(keyButton("Not now", "Esc", shortcut: .cancelAction, action: notNow)) : nil, onPrimary: use) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                ResultsTable(standing: standing, dictation: dictation, selected: Binding(get: { voiceTest.selected }, set: { new in
                    for id in new.symmetricDifference(voiceTest.selected) { voiceTest.setSelected(id, new.contains(id)) }
                }))
                HStack {
                    Text(chosen == 0 ? "Choose at least one model." : chosen == 1 ? "1 model chosen" : "\(chosen) models chosen").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    if voiceTest.selected != Set(standing.top) {
                        keyButton("Choose the top 4", "⌘T", shortcut: KeyboardShortcut("t", modifiers: .command), action: voiceTest.chooseTop)
                    }
                }.frame(minHeight: 28).accessibilityElement(children: .contain)
                if voiceTest.unscored > 0 {
                    StatusLine(kind: .warning, text: voiceTest.unscored == 1 ? "1 phrase isn’t scored yet. Fennec scores it when it can." : "\(voiceTest.unscored) phrases aren’t scored yet. Fennec scores them when it can.")
                }
                if !voiceTest.message.isEmpty { StatusLine(kind: .warning, text: voiceTest.message) }
            }
        }
    }
    private func recordMore() { voiceTest.recordMore() }
    /// Not now: the recommendation waits on its card.
    private func notNow() { voiceTest.leaveResults(); close() }
    /// Turns on exactly the ticked cloud models, or makes them another language's, which closes.
    private func use() {
        guard voiceTest.applySelection() else { return }
        if let setup { setup.step = .yourModel } else { close() }
    }
}

// MARK: 3 Your model

private struct YourModelStep: View {
    @ObservedObject var setup: Setup
    var body: some View {
        WizardWindow(steps: Setup.steps, current: 2, title: "Train your own model?", onBack: setup.back,
                     primary: setup.recordTraining ? "Record training speech" : "Continue", onPrimary: setup.chooseModel) {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                HStack(alignment: .top, spacing: Spacing.l) {
                    OptionCard(title: "Just start dictating", description: "Your corrected dictations become training data.", recommended: true, selected: !setup.recordTraining) { setup.recordTraining = false }
                    OptionCard(title: "Record training speech now", description: "160 sentences, about 30 minutes.", selected: setup.recordTraining) { setup.recordTraining = true }
                }.fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Spacing.s) {
                    Text("How training works").font(.system(size: 15))
                    InfoButton(label: "How training works", help: true) {
                        Text("Optional. An open speech model learns the way you speak from your corrected dictations. Real dictations train the best model; Fennec tells you when there’s enough.")
                        Text("Fennec exports your speech and corrected text, a command-line tool trains the model outside Fennec, and Fennec imports the result.")
                    }
                }
            }
        }
    }
}

// MARK: Done

private struct DoneStep: View {
    @ObservedObject var setup: Setup
    @StateObject private var access = AccessibilityStatus()
    var body: some View {
        WizardWindow(steps: Setup.steps, current: 3, title: "Press \(GlobalShortcut.label) anywhere to dictate", subtitle: "Press it again to stop.",
                     onBack: setup.back, primary: "Finish", ruby: true, onPrimary: setup.finish) {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    if access.trusted { StatusLine(kind: .done, text: "Fennec can paste at the cursor") }
                    else {
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            StatusLine(kind: .warning, text: "Fennec can’t paste at the cursor yet")
                            Text("Until then, paste with ⌘V.").font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel).padding(.leading, 24)
                        }.accessibilityElement(children: .combine)
                        Button { AccessibilityStatus.openSettings() } label: { KeyLabel(title: "Open System Settings…", key: "⌘O") }
                            .buttonStyle(FennecButtonStyle()).controlSize(.large).keyboardShortcut("o", modifiers: .command)
                    }
                }
                .padding(.vertical, Spacing.l).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
                HStack(spacing: Spacing.s) {
                    Text("Fennec waits in the menu bar").font(.system(size: 15))
                    Image(nsImage: foxIcon(state: .idle)).accessibilityHidden(true)
                }.accessibilityElement(children: .combine)
            }.padding(.top, Spacing.s)
        }.onAppear { access.refresh() }
    }
}

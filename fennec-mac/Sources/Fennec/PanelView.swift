import AppKit
import FennecKit
import SwiftUI
/// The dictation panel (spec › Dictation panel and Review): one view per state, the footer's buttons with their keys.
struct PanelView: View {
    @ObservedObject var dictation: Dictation
    @AppStorage(DefaultsKey.textSize) private var textSize = "M"
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            // While a review is heard again it stays, out of sight under Transcribing…, so Esc brings back the same field
            // with its undo.
            if dictation.phase == .review || dictation.hearingAgain {
                ZStack(alignment: .topLeading) {
                    let shown = dictation.phase == .review
                    review.frame(height: shown ? nil : 0, alignment: .top).clipped().opacity(shown ? 1 : 0).accessibilityHidden(!shown)
                    if !shown { working }
                }
            } else {
                switch dictation.phase {
                case .idle, .starting, .listening: listening
                case .transcribing, .combining: working
                case .review: review
                case .error: problem
                case .copied: copied
                }
            }
            footer
        }.padding(Spacing.l).frame(width: 680).background(Color.clear.glassEffect(.regular, in: .rect(cornerRadius: Radius.panel))).modifier(FennecTheme())
            .animation(.easeInOut(duration: 0.15), value: dictation.phase)
            .onChange(of: dictation.phase) { _, phase in
                let announcement = switch phase {
                case .listening: "Listening"; case .transcribing: "Transcribing with \(dictation.chips.count) models"; case .combining: "Combining"
                case .review: "Suggestion ready"; case .error: problemTitle; case .copied: "Copied"; case .idle, .starting: ""
                }
                guard !announcement.isEmpty else { return }
                NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [.announcement: announcement, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
    }

    // MARK: Listening

    private var listening: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(spacing: Spacing.m) {
                Text(dictation.phase == .listening ? "Listening \(clock(dictation.elapsed))" : "Opening the microphone…").font(.status).accessibilityAddTraits(.isHeader)
                if dictation.languageChoices.count > 1 { Spacer(); LanguageControl(dictation: dictation) }
            }
            HStack(spacing: Spacing.l) {
                RubyPortrait(seated: true, state: dictation.phase == .listening ? .listening : .waiting, level: dictation.levels.last ?? -60).frame(width: 104, height: 104).accessibilityHidden(true)
                Waveform(levels: dictation.levels).frame(height: 56)
            }.frame(height: 104)
        }
    }

    // MARK: Transcribing, then combining

    private var working: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(dictation.phase == .combining ? "Combining…" : "Transcribing…").font(.status).accessibilityAddTraits(.isHeader)
            ForEach(groups, id: \.0) { title, chips in
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(title).font(.meta).foregroundStyle(Palette.secondaryLabel).accessibilityHidden(true)
                    LazyVGrid(columns: [.init(.flexible(), spacing: Spacing.s), .init(.flexible())], spacing: Spacing.s) {
                        ForEach(chips) { ModelChip(chip: $0) }
                    }
                }.accessibilityElement(children: .contain).accessibilityLabel(title)
            }
            if let name = dictation.combiner {
                let on = dictation.phase == .combining
                HStack(spacing: Spacing.s) { Glyph(kind: on ? .running : .waiting); Text("\(name) combines") }
                    .foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.secondaryLabel))
                    .padding(.horizontal, Spacing.m).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .background(on ? Color(nsColor: .controlBackgroundColor) : .clear, in: .rect(cornerRadius: Radius.chip))
                    .accessibilityElement(children: .combine)
            }
        }
    }
    /// Your own models, then the others on this Mac, then the cloud.
    private var groups: [(String, [Dictation.Chip])] {
        ["Yours, on this Mac", "On this Mac", "Cloud"].enumerated().map { place, title in (title, dictation.chips.filter { $0.model.place == place }) }.filter { !$0.1.isEmpty }
    }

    // MARK: Review

    private var review: some View {
        let selected = dictation.selectedMark, open = dictation.openMarks.count
        return VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                Text(selected.map { "“\(dictation.marks[$0].word)”" } ?? (open > 0 ? "\(open) \(open == 1 ? "word" : "words") worth a look" : "Ready to paste"))
                    .font(.status).accessibilityAddTraits(.isHeader)
                if let selected { InfoButton(reason(selected), label: "Why this word is marked") }
                else if open > 0 { InfoButton(legend, label: "What the marks mean") }
                if dictation.languageChoices.count > 1 { Spacer(); HeardAs(language: dictation.recording?.language ?? Language.english, choices: dictation.languageChoices, enabled: dictation.phase == .review && dictation.contextRetry != .running,
                                                                    choose: dictation.hearAgain).fixedSize() }
            }
            if let reason = dictation.notHeardAgain { StatusLine(kind: .warning, text: "Couldn’t hear it again: \(reason)") }
            if dictation.fallback {
                HStack(spacing: Spacing.s) {
                    StatusLine(kind: .warning, text: "\(dictation.combiner ?? "The LLM") didn’t answer. This is what most models agreed on.")
                    InfoButton("Where the models split evenly, it is your own model’s word. Nothing was judged from the sentence.")
                }
            }
            if dictation.uncombined, let heard = dictation.heardHere {
                StatusLine(kind: .warning, text: "This is what \(dictation.name(heard.model)) heard. Nothing was combined.")
            }
            switch dictation.contextRetry {
            case .running: StatusLine(kind: .running, text: "Combining with context…")
            case .failed(let reason): StatusLine(kind: .warning, text: "Context didn’t help: \(reason)")
            case .unused, .used: EmptyView()
            }
            SuggestionEditor(dictation: dictation, fontSize: TextSize.suggestion(textSize), maxLines: selected == nil ? nil : 3)
                .padding(.vertical, Spacing.m).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            if let selected { readings(selected) } else { heard }
        }.background {
            // ⌘E toggles What each model heard in every review state, a selected mark included.
            Button("What each model heard", action: dictation.toggleHeard).keyboardShortcut("e", modifiers: .command).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }
    private func readings(_ i: Int) -> some View {
        let mark = dictation.marks[i], word = dictation.ranges[i].map { (dictation.text as NSString).substring(with: $0) } ?? mark.word
        return bounded(290) {
            VStack(spacing: 2) {
                Button { dictation.nextMark() } label: { ReadingRow(key: "⇥", text: "Keep “\(word)”", sources: sources(mark.sources), highlighted: dictation.highlighted == nil) }
                    .buttonStyle(.plain).help("Keep · Tab")
                ForEach(Array(mark.readings.enumerated()), id: \.offset) { r, reading in
                    Button { dictation.pick(r) } label: { ReadingRow(key: "⌘\(r + 1)", text: reading.text, sources: sources(reading.sources), highlighted: dictation.highlighted == r) }
                        .buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character("\(r + 1)")), modifiers: .command).help("\(reading.text) · ⌘\(r + 1)")
                        .onHover { if $0 { dictation.highlighted = r } }
                }
            }.padding(Spacing.s)
        }.background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            .accessibilityElement(children: .contain).accessibilityLabel("Readings of \(word)")
    }
    private var heard: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                Button(action: dictation.toggleHeard) {
                    HStack(spacing: Spacing.s) { Image(systemName: dictation.heardOpen ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .semibold)).frame(width: 12); Text("What each model heard"); KeyCap(key: "⌘E").accessibilityHidden(true) }
                }.buttonStyle(.plain).help("What each model heard · ⌘E").accessibilityValue(dictation.heardOpen ? "Expanded" : "Collapsed")
                if dictation.heardOpen { InfoButton("Struck through: what the model heard. Bold: the word in your text. A dashed box: a word it added or missed.", label: "How to read the differences") }
            }
            if dictation.heardOpen {
                bounded(220) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(dictation.results.filter { $0.text != nil }) { transcript in
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                            Text(dictation.name(transcript.model)).frame(width: 170, alignment: .leading)
                            ErrorText(reference: dictation.text, hypothesis: transcript.text ?? "").frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.vertical, 6)
                        Divider()
                    }
                }.padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                }.background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            }
        }
    }
    /// Its content up to `height`, scrolling beyond, so the panel's footer always stays in view.
    private func bounded(_ height: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        ScrollView { content() }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: height).fixedSize(horizontal: false, vertical: true)
    }
    private func sources(_ ids: [String]) -> String { ids.map(dictation.name).joined(separator: " · ") }
    private var legend: String {
        "Dotted underline: the models disagreed." + (dictation.fallback || dictation.combiner == nil ? "" : " Double underline: no model heard it; the LLM chose it from the sentence.")
            + " ⇥ goes to the next marked word, ⌃⇥ to the buttons."
    }
    private func reason(_ i: Int) -> String {
        let mark = dictation.marks[i]
        guard mark.kind == .unsure else { return "No model heard “\(mark.word)”. \(sources(mark.sources)) chose it from the sentence." }
        let heard = [(mark.word, mark.sources.count)] + mark.readings.map { ($0.text, $0.sources.count) }
        let split = "The models split: " + heard.map { "\($0.1) heard “\($0.0)”" }.joined(separator: ", ") + "."
        return dictation.fallback || dictation.combiner == nil ? split + " With no LLM, every word the models didn’t all agree on is marked." : split
    }

    // MARK: Problems and Copied

    private var problem: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Glyph(kind: .warning).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(problemTitle).font(.cardTitle).fixedSize(horizontal: false, vertical: true)
            if let detail = problemDetail { InfoButton(detail, label: "What happened") }
        }.padding(Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isStaticText).accessibilityLabel("Problem: \(problemTitle)")
    }
    private var problemTitle: String {
        switch dictation.problem {
        case .microphone: "The microphone isn’t allowed"
        case .offline: "This Mac is offline"
        case .keyRejected: "OpenRouter didn’t accept your key"
        case .noCredit: "Your OpenRouter credit has run out"
        case nil: dictation.message
        }
    }
    private var problemDetail: String? {
        let here = dictation.heardHere.map { "\(dictation.name($0.model)), on this Mac, heard you" }
        switch dictation.problem {
        case .microphone: return dictation.message
        case .offline: return here.map { "\($0). With no cloud models and no LLM, nothing is combined: check its text with extra care." } ?? "Try again when you’re connected. To dictate offline next time, download a model in Models."
        case .keyRejected: return here.map { "\($0), so you can finish what you were writing and replace the key afterwards." } ?? "Replace the key, then try again."
        case .noCredit: return (here.map { "\($0), so you can finish what you were writing. " } ?? "") + "Add credit at openrouter.ai, then try again."
        case nil: return nil
        }
    }
    private var copied: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                Text(dictation.message).font(.status).accessibilityAddTraits(.isHeader)
                InfoButton("Fennec can paste at the cursor itself once you allow it in System Settings.")
            }
            bounded(260) {
                Text(dictation.text).font(.system(size: TextSize.suggestion(textSize))).lineSpacing(TextSize.suggestion(textSize) * 0.35).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, Spacing.m)
            }.background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Spacing.s) {
            if dictation.phase == .error, dictation.problem.map({ $0 != .microphone }) ?? (dictation.recordingID != nil) {
                Text("Recording saved in Dictations").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            }
            Spacer(minLength: Spacing.xl)
            switch dictation.phase {
            case .idle, .starting, .listening:
                cancel("Cancel")
                button("Done", GlobalShortcut.label, primary: true, action: dictation.stop).help("Done · \(GlobalShortcut.label)")
            case .transcribing, .combining:
                cancel("Cancel")
                if dictation.phase == .transcribing {
                    button("Don’t wait", "⌘D", action: dictation.combineNow).keyboardShortcut("d", modifiers: .command).disabled(!dictation.canCombine).help("Go on with the models that have answered · ⌘D")
                }
            case .review:
                cancel("Cancel")
                if dictation.canTryWithContext || dictation.contextRetry == .running { tryWithContext }
                button("Paste", "↩", primary: true, action: dictation.approve).keyboardShortcut(.defaultAction)
                    .disabled(dictation.approving || dictation.contextRetry == .running || dictation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            case .copied:
                button("Allow pasting…", "⌘,") { AccessibilityStatus.openSettings(); dictation.cancel() }.keyboardShortcut(",", modifiers: .command)
                button("Close", "↩", primary: true, action: dictation.dismiss).keyboardShortcut(.defaultAction)
            case .error: problemButtons
            }
        }
    }
    /// Try again with context ⌘T, unless ⌘T is the dictation shortcut; its ⓘ shows exactly what is sent and where.
    @ViewBuilder private var tryWithContext: some View {
        let key = GlobalShortcut.key == "t" && GlobalShortcut.flags == .command ? nil : "⌘T"
        if let context = dictation.context {
            InfoButton(label: "What Try again with context sends") {
                Text("One more request to \(dictation.contextRoute ?? "the LLM"), with this:")
                ForEach(Array(contextLines(context).enumerated()), id: \.offset) { _, line in
                    Text(line.0).font(.system(size: 13, weight: .semibold)) + Text(" " + line.1)
                }
            }
        }
        Group {
            if let key { button("Try again with context", key, action: dictation.tryWithContext).keyboardShortcut("t", modifiers: .command) }
            else { Button("Try again with context", action: dictation.tryWithContext).buttonStyle(FennecButtonStyle(.secondary)).fixedSize() }
        }.disabled(dictation.contextRetry == .running).help("Try again with context" + (key.map { " · \($0)" } ?? ""))
    }
    private func contextLines(_ context: ScreenContext) -> [(String, String)] {
        [("App", context.app), ("Window", context.window), ("Before the cursor", context.beforeCursor.map { "…" + $0 }),
         ("Selected", context.selection), ("After the cursor", context.afterCursor.map { $0 + "…" })].compactMap { label, value in value.map { (label, $0) } }
    }
    @ViewBuilder private var problemButtons: some View {
        cancel("Close")
        let heard = dictation.heardHere.map { "Review what \(dictation.name($0.model)) heard" }
        switch dictation.problem {
        case .microphone:
            button("Allow the microphone…", "↩", primary: true) { Need.microphone.open(); dictation.cancel() }.keyboardShortcut(.defaultAction)
        case .keyRejected:
            button("Replace the key…", heard == nil ? "↩" : "⌘K", primary: heard == nil, action: replaceKey).keyboardShortcut(heard == nil ? .defaultAction : KeyboardShortcut("k", modifiers: .command))
            if let heard { button(heard, "↩", primary: true, action: dictation.reviewHeard).keyboardShortcut(.defaultAction) }
        case .offline, .noCredit, nil:
            button("Try again", heard == nil ? "↩" : "⌘R", primary: heard == nil, action: dictation.retry)
                .keyboardShortcut(heard == nil ? .defaultAction : KeyboardShortcut("r", modifiers: .command)).disabled(dictation.busy)
            if let heard { button(heard, "↩", primary: true, action: dictation.reviewHeard).keyboardShortcut(.defaultAction) }
        }
    }
    private func cancel(_ title: String) -> some View {
        // Esc reaches the panel's cancelOperation in every state.
        button(title, "Esc", action: dictation.escape).disabled(dictation.approving).help("\(title) · Esc")
    }
    private func button(_ title: String, _ key: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { KeyLabel(title: title, key: key) }.buttonStyle(FennecButtonStyle(primary ? .primary : .secondary)).fixedSize()
    }
    private func replaceKey() {
        dictation.cancel()
        Navigate.to(.keys)
    }
}
/// While listening, the dictation language (spec › Dictation panel › The language control): a segmented control, changed
/// with a click; it doesn't take the focus.
private struct LanguageControl: View {
    @ObservedObject var dictation: Dictation
    var body: some View {
        Picker("Dictation language", selection: Binding(get: { dictation.language }, set: { dictation.language = $0 })) {
            ForEach(dictation.languageChoices, id: \.self) { Text(Language.code($0)).accessibilityLabel(Language.name($0)).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel("Dictation language")
    }
}
/// Review's pop-up button, "EN" (spec › Review › Hearing it again): ⌘L or a click opens its menu of the choices, the
/// current one ticked, and choosing another hears the dictation again. When ⌘L is the dictation shortcut it has no key.
private struct HeardAs: NSViewRepresentable {
    let language: String
    let choices: [String]
    /// Out of sight while the dictation is heard again: no key and no menu.
    let enabled: Bool
    let choose: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.setAccessibilityLabel("Dictation language")
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.choose = choose; button.isEnabled = enabled
        let taken = GlobalShortcut.key == "l" && GlobalShortcut.flags == .command, shown = choices + [language, "\(taken)"]
        // Rebuilt only when what it offers changes, so an open menu stays open while the review changes.
        guard shown != context.coordinator.shown else { return }
        context.coordinator.shown = shown
        let menu = NSMenu()
        // A pull-down button shows its first item as its title.
        menu.addItem(withTitle: Language.code(language), action: nil, keyEquivalent: "")
        for code in choices {
            let item = menu.addItem(withTitle: Language.name(code), action: #selector(Coordinator.chosen(_:)), keyEquivalent: "")
            item.target = context.coordinator; item.representedObject = code; item.state = code == language ? .on : .off
        }
        button.menu = menu
        button.keyEquivalent = taken ? "" : "l"; button.keyEquivalentModifierMask = .command
        button.toolTip = taken ? "Hear it again as another language" : "Hear it again as another language · ⌘L"
        button.setAccessibilityValue(Language.name(language))
    }
    @MainActor final class Coordinator: NSObject {
        var shown: [String] = []
        var choose: (String) -> Void = { _ in }
        @objc func chosen(_ item: NSMenuItem) { if let code = item.representedObject as? String { choose(code) } }
    }
}
/// A model's chip: its status glyph, name and latency or a short reason (style guide › Model chips).
struct ModelChip: View {
    let chip: Dictation.Chip
    var body: some View {
        let failed = chip.status == "Failed", waiting = chip.status == "Waiting"
        HStack(spacing: Spacing.s) {
            Glyph(kind: waiting ? .waiting : chip.status == "Running" ? .running : failed ? .failed : .done).accessibilityHidden(true)
            Text(chip.model.name).lineLimit(1)
            Spacer(minLength: Spacing.xs)
            Text(chip.value).font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit().lineLimit(1)
        }.padding(.horizontal, Spacing.m).frame(height: 32).help(chip.detail.isEmpty ? chip.model.name : chip.detail)
            .overlay(RoundedRectangle(cornerRadius: Radius.chip).strokeBorder(failed ? AnyShapeStyle(Palette.danger) : AnyShapeStyle(Color(nsColor: .separatorColor)), style: StrokeStyle(lineWidth: 1, dash: waiting ? [3] : [])))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([chip.model.name, kind, chip.status.lowercased(), spokenValue].filter { !$0.isEmpty }.joined(separator: ", "))
    }
    private var kind: String { ["yours", "on this Mac", "cloud"][chip.model.place] }
    private var spokenValue: String { chip.status == "Done" && chip.value.hasSuffix(" s") ? String(chip.value.dropLast(2)) + " seconds" : chip.value }
}
struct Waveform: View {
    let levels: [Double]
    var body: some View {
        Canvas { context, size in
            let count = min(levels.count, Int(size.width / 5))
            for (index, level) in levels.suffix(count).enumerated() {
                let height = 4 + 52 * max(0, min(1, (level + 60) / 60))
                context.fill(Path(roundedRect: CGRect(x: Double(index)*5, y: (size.height-height)/2, width: 3, height: height), cornerRadius: 1.5), with: .style(Palette.accent))
            }
        }.accessibilityHidden(true)
    }
}

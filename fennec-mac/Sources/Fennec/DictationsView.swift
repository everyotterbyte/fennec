import AVFoundation
import Combine
import FennecKit
import SwiftUI

/// Dictations (spec › Dictations): everything said, a list and its detail side by side, and To check's questions one at
/// a time. Keys that change training data need ⌘ and never fire while a text field has the focus, except the editor's
/// own Save ⌘↩ and Cancel Esc.
struct DictationsView: View {
    @ObservedObject var dictation: Dictation
    @Binding var filter: Filter
    enum Filter: Hashable { case all, check, leftOut }
    @Binding var selection: Set<String>
    /// Opens the selected dictation's text in the editor (the gallery).
    var editing = false
    @State private var search = ""
    @State var deleting: Set<String>?
    @State private var error: String?
    @FocusState private var focus: Field?
    enum Field: Hashable { case search, editor }

    private var all: [Recording] { dictation.history }
    private var flagged: [Recording] { all.filter { $0.toCheck != nil } }
    private var rows: [Recording] {
        all.filter { take in
            switch filter {
            case .all: true
            case .check: take.toCheck != nil
            case .leftOut: take.use == .leftOut
            }
        }.filter { search.isEmpty || ($0.finalText ?? "").localizedCaseInsensitiveContains(search) || $0.targetName.localizedCaseInsensitiveContains(search) }
    }
    private var selected: [Recording] { all.filter { selection.contains($0.id) } }
    /// A text field has the focus: the list's use and To check keys stay off.
    private var typing: Bool { focus != nil }

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 300)
            Divider()
            Group {
                if selected.count > 1 { several }
                else if let take = selected.first {
                    DictationDetail(take: take, dictation: dictation, left: flagged.count, focus: $focus, typing: typing,
                                    answered: { next(after: take) }, later: { next(after: take, answered: false) }, delete: { deleting = [take.id] }, failed: { error = $0 }, draft: editing ? take.finalText : nil)
                        .id(take.id)
                } else {
                    Text("No dictation selected").font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { shortcuts }
        .onAppear(perform: selectFirst)
        .onChange(of: filter) { _, _ in selection = []; selectFirst() }
        .sheet(isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            DeleteSheet(count: deleting?.count ?? 0, delete: deleteConfirmed, cancel: { deleting = nil })
        }
        .errorAlert($error)
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            VStack(spacing: Spacing.m) {
                TextField("Search dictations", text: $search).textFieldStyle(.roundedBorder).focused($focus, equals: .search)
                    .onExitCommand { search = ""; focus = nil }
                Picker("Show", selection: $filter) {
                    Text("All").tag(Filter.all)
                    Text(flagged.isEmpty ? "To check" : "To check \(flagged.count)").tag(Filter.check)
                    Text("Left out").tag(Filter.leftOut)
                }.pickerStyle(.segmented).labelsHidden()
            }.padding(Spacing.m)
            if rows.isEmpty { empty } else {
                List(rows, selection: $selection) { take in DictationRow(take: take).tag(take.id) }
                    .listStyle(.inset).accessibilityLabel("Dictations")
            }
            Divider()
            footer.padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
        }
    }
    @ViewBuilder private var empty: some View {
        VStack(spacing: Spacing.m) {
            if all.isEmpty {
                RubyPortrait(seated: true, state: .waiting).frame(width: 72, height: 72).accessibilityHidden(true)
                Text("Nothing dictated yet").font(.system(size: 15))
            } else if !search.isEmpty {
                Text("No dictation contains “\(search)”.").font(.system(size: 15)).multilineTextAlignment(.center)
            } else {
                StatusLine(kind: .done, text: filter == .check ? "Nothing left to check." : "No dictations here.")
            }
        }.padding(Spacing.xl).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @ViewBuilder private var footer: some View {
        let left = all.count { $0.use == .leftOut }
        HStack(spacing: Spacing.xs) {
            if all.isEmpty { Text("No dictations yet") } else {
                Text("\(all.count) dictation\(all.count == 1 ? "" : "s")")
                if left > 0 { Text("·"); Button("\(left) left out") { filter = .leftOut }.buttonStyle(.fennecLink).accessibilityAddTraits(filter == .leftOut ? .isSelected : []) }
            }
            Spacer()
        }.font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
    }

    // MARK: Several

    private var several: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("\(selected.count) dictations selected").font(.windowTitle).accessibilityAddTraits(.isHeader)
            let uses = Set(selected.map(\.use)), names = selected.map { $0.use.name(heardAs: $0.language) }
            HStack(spacing: 6) {
                Text("Use these dictations").font(.system(size: 15))
                InfoButton(label: "About uses") {
                    if Set(names).count > 1 {
                        let order = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                        Text(order.map { name in let n = names.count { $0 == name }; return "\(n) \(n == 1 ? "is" : "are") \(name)" }.joined(separator: ", ") + ". Choosing one sets all \(selected.count).")
                    }
                    UseHelp()
                }
            }
            UsePicker(use: uses.count == 1 ? uses.first : nil, label: "Use these dictations") { setUse(selection, $0) }
            Button { deleting = selection } label: { KeyLabel(title: "Delete \(selected.count)…", key: "⌘⌫") }
                .buttonStyle(FennecButtonStyle(.destructive)).disabled(!canDelete)
            Spacer()
        }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Keys

    /// ⌘L on the selected dictations, ⌘⌫ for Delete…; off while a text field has the focus.
    private var shortcuts: some View {
        Group {
            Button("Leave out or put back") {
                if let take = selected.first, selected.count == 1, take.toCheck == .rewrote { answer(take, use: .leftOut) } else { toggleLeftOut() }
            }.keyboardShortcut(typing || selected.isEmpty ? nil : KeyboardShortcut("l", modifiers: .command))
            Button("Delete…") { deleting = selection }.keyboardShortcut(typing || selected.isEmpty || !canDelete ? nil : KeyboardShortcut(.delete, modifiers: .command))
        }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
    private var canDelete: Bool { dictation.phase == .idle && !dictation.busy && !dictation.backfilling }
    /// ⌘L: Left out, or For training when all of them already are.
    private func toggleLeftOut() {
        guard !selected.isEmpty else { return }
        setUse(selection, selected.allSatisfy { $0.use == .leftOut } ? .training : .leftOut)
    }
    private func setUse(_ ids: Set<String>, _ use: Use) {
        do { try dictation.store.setUse(ids, use); dictation.refreshHistory() } catch { self.error = error.localizedDescription }
    }
    private func answer(_ take: Recording, use: Use? = nil) {
        do { try dictation.store.answerCheck(take.id, use: use); dictation.refreshHistory(); next(after: take) } catch { self.error = error.localizedDescription }
    }
    /// Answering opens the next question, from All as from To check; Later leaves this one and opens the next. With none
    /// left, To check shows that nothing is left and All stays on the answered dictation.
    private func next(after take: Recording, answered: Bool = true) {
        let open = flagged
        if answered {
            if let next = open.first(where: { $0.createdAt <= take.createdAt }) ?? open.first { selection = [next.id] }
            else if filter == .check { selection = [] }
        } else if let i = open.firstIndex(where: { $0.id == take.id }), open.count > 1 { selection = [open[(i + 1) % open.count].id] }
    }
    private func selectFirst() { if selection.isEmpty, let first = rows.first { selection = [first.id] } }
    private func deleteConfirmed() {
        guard let ids = deleting else { return }
        deleting = nil
        do { try dictation.store.deleteConfirmed(ids); selection = []; dictation.refreshHistory(); selectFirst() } catch { self.error = error.localizedDescription }
    }
}

/// A row: when and the app, the duration, the text, and the status with the words fixed and the use, or To check.
private struct DictationRow: View {
    let take: Recording
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack { Text("\(when(take.createdAt)) · \(take.targetName)"); Spacer(); Text(clock(take.duration)).monospacedDigit() }
                .font(.meta).foregroundStyle(Palette.secondaryLabel)
            Text(take.finalText ?? take.keptLine).font(.system(size: 13)).lineLimit(2)
                .foregroundStyle(take.finalText == nil ? AnyShapeStyle(Palette.secondaryLabel) : AnyShapeStyle(.primary))
            // Only what sets a dictation apart: a pasted one for training, with no word fixed, has no status line.
            if take.toCheck != nil {
                HStack(spacing: Spacing.xs) { Glyph(kind: .warning).scaleEffect(0.75).frame(width: 12, height: 12); Text("To check") }.font(.meta).foregroundStyle(Palette.secondaryLabel)
            } else if !exceptions.isEmpty {
                Text(exceptions.joined(separator: " · ")).font(.meta).foregroundStyle(Palette.secondaryLabel)
            }
        }.padding(.vertical, Spacing.xs).accessibilityElement(children: .combine)
    }
    /// "Copied", "3 words fixed", "Left out": anything but pasted, unfixed and for training.
    private var exceptions: [String] {
        let use = take.isApproved ? take.use.name(heardAs: take.language) : nil
        return [take.displayStatus == "Pasted" ? nil : take.displayStatus,
                take.wordsFixed.flatMap { $0 == 0 ? nil : "\($0) word\($0 == 1 ? "" : "s") fixed" },
                take.use == .training && take.language == Language.english ? nil : use].compactMap { $0 }
    }
}

/// "Today 14:32", "Yesterday 18:41", "Mon 21:30", then the date.
func when(_ value: String, now: Date = Date()) -> String {
    guard let date = ISO8601DateFormatter.server(value) else { return value }
    let calendar = Calendar.current, time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday \(time)" }
    if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 { return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)" }
    return "\(date.formatted(.dateTime.day().month(.abbreviated))) \(time)"
}

/// The two uses and their key, behind each Use control's ⓘ.
struct UseHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("\(Text("For training:").bold()) trained on, and scores the models.")
            Text("\(Text("Left out:").bold()) kept here, never trained on or scored.")
            Text("⌘L leaves out or puts back.")
        }
    }
}
/// For training and Left out, one segmented control; nil shows none chosen (several that differ).
struct UsePicker: View {
    let use: Use?
    let label: String
    /// What the dictation was heard as: one not heard as English reads For training later.
    var heardAs = Language.english
    let set: (Use) -> Void
    var body: some View {
        Picker(label, selection: Binding(get: { use }, set: { if let value = $0 { set(value) } })) {
            ForEach(Use.allCases, id: \.self) { Text($0.name(heardAs: heardAs)).tag(Optional($0)) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize().help("⌘L Left out on or off")
    }
}

/// "Delete this dictation?" with Cancel ↩ as the default and Delete ⌘D destructive.
struct DeleteSheet: View {
    let count: Int
    let delete: () -> Void
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(count == 1 ? "Delete this dictation?" : "Delete \(count) dictations?").font(.cardTitle).accessibilityAddTraits(.isHeader)
            Text("This can’t be undone. Folders you already exported are not touched.").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s) {
                Spacer()
                Button(action: delete) { KeyLabel(title: "Delete", key: "⌘D") }.buttonStyle(FennecButtonStyle(.destructive)).keyboardShortcut("d", modifiers: .command)
                Button(action: cancel) { KeyLabel(title: "Cancel", key: "↩") }.buttonStyle(FennecButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }.padding(Spacing.xl).frame(width: 420).modifier(FennecTheme()).onExitCommand(perform: cancel)
    }
}

/// One dictation: To check's question, the meta line with Delete…, the player, what was said and its editor, the use,
/// what each model heard and what the speaker changed.
private struct DictationDetail: View {
    let take: Recording
    @ObservedObject var dictation: Dictation
    let left: Int
    var focus: FocusState<DictationsView.Field?>.Binding
    let typing: Bool
    let answered: () -> Void
    let later: () -> Void
    let delete: () -> Void
    let failed: (String) -> Void
    @State var draft: String?
    @State private var heard: [Transcript] = []
    @State private var marks: [Mark] = []
    @State private var corrections: [Correction] = []
    private var raw: URL? { (try? dictation.store.url(for: take.path)).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } }
    private var canRun: Bool { dictation.phase == .idle && !dictation.busy && !dictation.backfilling && raw != nil && !take.isTrainingSpeech }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                if let reason = take.toCheck { question(reason) }
                HStack {
                    Text([when(take.createdAt), take.targetName, clock(take.duration), take.displayStatus].joined(separator: " · ")).font(.meta).foregroundStyle(Palette.secondaryLabel)
                    Spacer()
                    Button(action: delete) { KeyLabel(title: "Delete…", key: "⌘⌫") }.buttonStyle(FennecButtonStyle(.destructive))
                        .disabled(dictation.phase != .idle || dictation.busy || dictation.backfilling).help("Delete… ⌘⌫")
                }
                DictationPlayer(url: raw, typing: typing, length: take.duration)
                if let text = take.finalText { said(text) }
                if let reason = take.toCheck, draft == nil { answers(reason) }
                else if take.finalText == nil {
                    HStack { Spacer(); run(primary: take.status != .cancelled) }
                }
                if take.finalText != nil, take.toCheck == nil, draft == nil {
                    HStack(spacing: Spacing.m) {
                        Text("Use this dictation").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).fixedSize()
                        InfoButton(label: "About uses") { UseHelp() }
                        UsePicker(use: take.use, label: "Use this dictation", heardAs: take.language) { use in
                            do { try dictation.store.setUse([take.id], use); dictation.refreshHistory() } catch { failed(error.localizedDescription) }
                        }
                    }
                }
                if !take.isTrainingSpeech, let final = take.finalText, take.guess != nil || !heard.isEmpty { modelsHeard(final) }
                if !take.isTrainingSpeech, take.finalText != nil, draft == nil, !marks.isEmpty || !corrections.isEmpty { changed }
            }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: load).onReceive(dictation.$history) { _ in load() }
    }

    // MARK: To check

    private func question(_ reason: CheckReason) -> some View {
        let n = heard.filter { $0.text != nil }.count
        let (title, body, more): (String, String, String) = switch reason {
        case .rewrote: ("Is this what you said?", "All \(n) models heard something very different from your text.",
                        "Heavy corrections are normal and are what Fennec learns from. This is only for when you wrote something different from what you said. Until you answer, it is held out of training and scoring.")
        case .recovered: ("This recording was never reviewed", "Fennec closed before you saw the text. The audio is safe.",
                          "Run the models to review it now, or do it later: it stays here in To check until you review or delete it.")
        case .failed: ("No model answered", [take.error, "Nothing you said is lost."].compactMap(\.self).joined(separator: " "),
                       "Run the models now, or do it later: the recording stays here in To check.")
        }
        return VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Glyph(kind: .warning)
                Text(title).font(.cardTitle).accessibilityAddTraits(.isHeader)
                InfoButton(more)
                Spacer()
                Text("\(left) left").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit()
            }
            Text(body).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
        .overlay(RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(Palette.warning, lineWidth: 1.5))
        .accessibilityElement(children: .contain).accessibilityLabel("To check")
    }
    @ViewBuilder private func answers(_ reason: CheckReason) -> some View {
        HStack(spacing: Spacing.s) {
            Spacer()
            if reason == .rewrote {
                Button { edit() } label: { KeyLabel(title: "Edit the text", key: "⌘E") }.buttonStyle(FennecButtonStyle())
                    .keyboardShortcut(typing ? nil : KeyboardShortcut("e", modifiers: .command))
                Button { answer(.leftOut) } label: { KeyLabel(title: "Leave it out", key: "⌘L") }.buttonStyle(FennecButtonStyle())
                Button { answer(nil) } label: { KeyLabel(title: "Yes, it’s right", key: "⌘↩") }.buttonStyle(FennecButtonStyle(.primary))
                    .keyboardShortcut(typing ? nil : KeyboardShortcut(.return, modifiers: .command))
            } else {
                Button(action: later) { KeyLabel(title: "Later", key: "Esc") }.buttonStyle(FennecButtonStyle())
                    .keyboardShortcut(typing ? nil : .cancelAction)
                run(primary: true, key: true)
            }
        }
    }
    private func run(primary: Bool, key: Bool = false) -> some View {
        Button { dictation.reviewFromHistory(take) } label: {
            if key { KeyLabel(title: "Run the models and review", key: "⌘↩") } else { Text("Run the models and review") }
        }.buttonStyle(FennecButtonStyle(primary ? .primary : .secondary)).disabled(!canRun)
            .keyboardShortcut(key && !typing ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }
    private func answer(_ use: Use?) {
        do { try dictation.store.answerCheck(take.id, use: use); dictation.refreshHistory(); answered() } catch { failed(error.localizedDescription) }
    }

    // MARK: What you said

    @ViewBuilder private func said(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: 6) {
                Text("What you said").font(.cardTitle).accessibilityAddTraits(.isHeader)
                if draft != nil { InfoButton("Play the recording and make the text match it, word for word. Your earlier text is kept in this dictation’s history.") }
            }
            if let draft {
                TextEditor(text: Binding(get: { draft }, set: { self.draft = $0 }))
                    .font(.system(size: TextSize.suggestion("S"))).scrollContentBackground(.hidden).padding(.vertical, Spacing.m).padding(.horizontal, 10)
                    .frame(minHeight: 96).background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
                    .overlay(RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(Palette.accent, lineWidth: 2))
                    .focused(focus, equals: .editor).accessibilityLabel("What you said")
                    .onAppear { focus.wrappedValue = .editor }
                HStack(spacing: Spacing.s) {
                    if let guess = take.guess, !take.isTrainingSpeech, guess != draft {
                        Button { self.draft = guess } label: { KeyLabel(title: "Start from Fennec’s guess", key: "⌘G") }.buttonStyle(FennecButtonStyle())
                            .keyboardShortcut("g", modifiers: .command)
                    }
                    Spacer()
                    Button { self.draft = nil; focus.wrappedValue = nil } label: { KeyLabel(title: "Cancel", key: "Esc") }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.cancelAction)
                    // The text as it is when Save is pressed: `draft` above is the one this view was drawn with, which typing may
                    // have outrun (⌘↩ right after the last key saved a stale text).
                    Button { if let current = self.draft { save(current) } } label: { KeyLabel(title: "Save", key: "⌘↩") }.buttonStyle(FennecButtonStyle(.primary))
                        .keyboardShortcut(.return, modifiers: .command).disabled(draft == text || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                Text(text).font(.system(size: TextSize.suggestion("S"))).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if take.toCheck == nil {
                    HStack {
                        Spacer()
                        Button { edit() } label: { KeyLabel(title: "Edit the text", key: "⌘E") }.buttonStyle(FennecButtonStyle())
                            .keyboardShortcut(typing ? nil : KeyboardShortcut("e", modifiers: .command))
                    }
                }
            }
        }
    }
    private func edit() { draft = take.finalText }
    private func save(_ text: String) {
        let flagged = take.toCheck == .rewrote
        do { try dictation.store.editFinal(recordingID: take.id, text: text); draft = nil; focus.wrappedValue = nil; dictation.refreshHistory(); if flagged { answered() } }
        catch { failed(error.localizedDescription) }
    }

    // MARK: What each model heard, what you changed

    private func modelsHeard(_ final: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: 6) {
                Text("What each model heard").font(.cardTitle).accessibilityAddTraits(.isHeader)
                InfoButton("Struck through: what the model heard. Bold: your word. A dashed box: a word added or missed.")
                Spacer()
                Text("Words wrong").font(.meta).foregroundStyle(Palette.secondaryLabel)
            }
            // Fennec's guess only when you changed it: pasted as it was, it is the text above.
            if let guess = take.guess, guess != final { heardRow("Fennec’s guess", tag: nil, text: guess, final: final) }
            ForEach(heard) { transcript in
                if let text = transcript.text { heardRow(dictation.name(transcript.model), tag: seconds(transcript.latency), text: text, final: final) }
                else { heardRow(dictation.name(transcript.model), tag: nil, text: nil, final: final, error: transcript.error) }
            }
        }
    }
    private func heardRow(_ name: String, tag: String?, text: String?, final: String, error: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .medium))
                if let tag { Text(tag).font(.meta).foregroundStyle(Palette.secondaryLabel) }
            }.frame(width: 128, alignment: .leading)
            if let text { ErrorText(reference: final, hypothesis: text).frame(maxWidth: .infinity, alignment: .leading) }
            else { StatusLine(kind: .failed, text: error ?? "Failed").frame(maxWidth: .infinity, alignment: .leading) }
            Text(text.map { var score = Score(); score.add(reference: final, hypothesis: $0, latency: 0); return percent(score.wer) } ?? "—")
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.secondaryLabel).frame(width: 56, alignment: .trailing)
        }.accessibilityElement(children: .combine)
    }
    private var changed: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("What you changed").font(.cardTitle).accessibilityAddTraits(.isHeader)
            if marks.isEmpty && corrections.isEmpty { Text("Nothing was marked.").font(.system(size: 13)) }
            ForEach(Array(marks.enumerated()), id: \.offset) { _, mark in
                let by = { (ids: [String]) in ids.map(dictation.name).joined(separator: " · ") }
                let outcome = switch mark.outcome {
                case .kept: "you kept it"
                case .picked: mark.picked.map { "you picked “\($0.text)” (\(by($0.sources)))" } ?? "you picked another reading"
                case .notLookedAt: "not looked at"
                }
                Text("“\(mark.word)”, \(mark.kind == .llm ? "no model heard it" : "the models disagreed") (\(by(mark.sources))): \(outcome)").font(.system(size: 13)).textSelection(.enabled)
            }
            // Before Design 2.0: Guess again and Say it again.
            ForEach(Array(corrections.enumerated()), id: \.offset) { _, event in
                Text("\(event.kind == "say-again" ? "Said again" : "Guessed again"): “\(event.selection)”\(event.picked.map { " → “\($0)”" } ?? "")").font(.system(size: 13)).textSelection(.enabled)
            }
        }
    }
    /// Yours, then this Mac, then the cloud; a model no longer in the catalog by its ID.
    private func group(_ id: String) -> Int {
        dictation.models.catalog.first { $0.id == id }?.place ?? (Model.isOwn(id) ? 0 : 2)
    }
    private func load() {
        do {
            // Yours first, then this Mac, then the cloud, each in the order they ran.
            heard = try dictation.store.latestTranscripts(take.id).sorted { group($0.model) < group($1.model) }
            marks = try dictation.store.marks(take.id); corrections = try dictation.store.corrections(take.id)
        } catch { failed(error.localizedDescription) }
    }
}

/// One player for a dictation, as recorded: Play (Space), the position and the time.
struct DictationPlayer: View {
    let url: URL?
    let typing: Bool
    /// The recording's length, until the player has the file.
    let length: Double
    @State private var player: AVAudioPlayer?
    @State private var position = 0.0
    @State private var playing = false
    private var duration: Double { player?.duration ?? length }
    @State private var error: String?
    private let tick = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    var body: some View {
        if url == nil { Text("No audio was captured before this take ended.").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) } else {
            HStack(spacing: Spacing.m) {
                Button(action: playOrPause) { KeyLabel(title: playing ? "Pause" : "Play", key: "Space") }.buttonStyle(FennecButtonStyle())
                    .keyboardShortcut(typing ? nil : KeyboardShortcut(.space, modifiers: []))
                Slider(value: Binding(get: { position }, set: { position = $0; player?.currentTime = $0 }), in: 0...max(0.1, duration)).accessibilityLabel("Position")
                    .accessibilityValue(clock(position))
                Text("\(clock(position)) / \(clock(duration))").font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.secondaryLabel)
            }
            .onReceive(tick) { _ in if let player, playing { position = player.currentTime; if !player.isPlaying { stop() } } }
            .onDisappear(perform: stop)
            if let error { Text(error).font(.meta).foregroundStyle(Palette.secondaryLabel) }
        }
    }
    private func playOrPause() {
        if playing { player?.pause(); playing = false; return }
        do {
            if player == nil, let url { player = try AVAudioPlayer(contentsOf: url); player?.currentTime = position }
            player?.play(); playing = true; error = nil
        } catch { self.error = error.localizedDescription }
    }
    private func stop() { player?.stop(); player = nil; playing = false; position = 0 }
}

/// A model's text with its errors marked against the final text (style guide › Error marks).
struct ErrorText: View, Equatable {
    let reference: String
    let hypothesis: String
    var body: some View { marked.textRenderer(ErrorOutlineRenderer()).textSelection(.enabled).lineSpacing(4) }
    private var marked: Text {
        let a = Words.tokens(reference), b = Words.tokens(hypothesis)
        var text = Text("")
        for pair in Words.align(a.map(\.text), b.map(\.text)) {
            let word: Text
            if let i = pair.hypothesis {
                if let r = pair.reference {
                    if a[r].text == b[i].text { word = Text(b[i].text) }
                    else { word = Text("\(Text(b[i].text).strikethrough().foregroundStyle(.secondary)) \(Text(a[r].text).bold())") }
                } else { word = Text(" \(Text(b[i].text).strikethrough().customAttribute(ErrorOutline())) ") }
            } else { word = Text(" \(Text(a[pair.reference!].text).bold().customAttribute(ErrorOutline())) ") }
            text = Text("\(text)\(word) ")
        }
        return text
    }
}
private struct ErrorOutline: TextAttribute {}
private struct ErrorOutlineRenderer: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if run[ErrorOutline.self] != nil {
                    let rect = run.typographicBounds.rect.insetBy(dx: -2, dy: -1)
                    context.stroke(RoundedRectangle(cornerRadius: 3).path(in: rect), with: .color(.primary), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
                context.draw(run)
            }
        }
    }
}

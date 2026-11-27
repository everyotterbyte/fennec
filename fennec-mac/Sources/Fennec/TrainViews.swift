import AppKit
import FennecKit
import SwiftUI

/// Train your own model's window: Connect, Send, Train (the hand-off to the session's page) and Collect, then Done once
/// the server deleted the session (spec › Train your own model).
struct TrainView: View {
    @ObservedObject var train: Train
    @ObservedObject var dictation: Dictation
    var body: some View {
        if train.choosing && train.conflict != nil { TrainConflict(train: train, dictation: dictation) }
        else if train.gone { TrainDone(train: train) } else {
            switch train.step {
            case .connect: TrainConnect(train: train)
            case .send: TrainSend(train: train)
            case .train: TrainHandOff(train: train)
            case .collect: TrainCollect(train: train)
            }
        }
    }
}

/// "Kept until Sat 28 Nov, 14:02": when the server deletes the session if nothing happens before.
private func keptUntil(_ session: ServerSession?) -> String? {
    session?.expiry.map { "Kept until " + $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) }
}
/// "37 fixes and 1 model aren’t in Fennec yet."
private func notYet(_ session: ServerSession) -> String {
    let fixes = session.changesUnconfirmed, models = session.modelsUnconfirmed
    let parts = [fixes > 0 ? "\(fixes.formatted()) fix\(fixes == 1 ? "" : "es")" : nil, models > 0 ? "\(models) model\(models == 1 ? "" : "s")" : nil].compactMap(\.self)
    return ListFormatter.localizedString(byJoining: parts) + (session.uncollected == 1 ? " isn’t" : " aren’t") + " in Fennec yet."
}
/// "9 h 40 min", "12 min", or "1 min" for less.
private func length(_ seconds: Double) -> String {
    let minutes = max(1, Int((seconds / 60).rounded())), hours = minutes / 60
    return hours > 0 ? "\(hours) h \(minutes % 60) min" : "\(minutes) min"
}
/// Rows of status lines on a card, with hairlines between them.
private struct StatusCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    if index > 0 { Divider() }
                    row.padding(.horizontal, Spacing.l).frame(minHeight: 48, alignment: .leading)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).cardStyle()
    }
}

// MARK: 1 Connect

private struct TrainConnect: View {
    @ObservedObject var train: Train
    @State private var shown = false
    @FocusState private var focus: Field?
    private enum Field { case address, key }
    var body: some View {
        WizardWindow(steps: Train.steps, current: 0, title: "Connect to your server", back: "Cancel", onBack: train.close,
                     primary: "Continue", primaryDisabled: !train.connected, ruby: true, onPrimary: train.connectDone, content: {
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    Text("Server address").font(.system(size: 15, weight: .semibold))
                    InfoButton("Your Fennec server prints its address and key when it first starts.", label: "About the address and key", help: true)
                }
                TextField("Server address", text: $train.address, prompt: Text(verbatim: "https://…"))
                    .textFieldStyle(.roundedBorder).font(.system(size: 15)).autocorrectionDisabled().textContentType(.URL).labelsHidden()
                    .focused($focus, equals: .address).frame(maxWidth: 380)
                Text("Key").font(.system(size: 15, weight: .semibold)).padding(.top, Spacing.m)
                HStack(spacing: Spacing.s) {
                    Group {
                        if shown { TextField("Key", text: $train.key, prompt: Text(verbatim: "fk_…")) }
                        else { SecureField("Key", text: $train.key, prompt: Text(verbatim: "fk_…")) }
                    }
                    .textFieldStyle(.roundedBorder).font(.system(size: 15, design: .monospaced)).autocorrectionDisabled()
                    .textContentType(nil).labelsHidden().focused($focus, equals: .key).frame(maxWidth: 380)
                    Button(shown ? "Hide" : "Show") { shown.toggle() }.buttonStyle(FennecButtonStyle()).accessibilityLabel(shown ? "Hide the key" : "Show the key")
                    keyButton("Paste", "⌘V", shortcut: KeyboardShortcut("v", modifiers: .command)) {
                        if let text = NSPasteboard.general.string(forType: .string) { train.key = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                }.controlSize(.large)
                status.frame(minHeight: 44, alignment: .topLeading).padding(.top, Spacing.xs)
            }
        })
        .onAppear {
            focus = train.address.isEmpty ? .address : train.key.isEmpty ? .key : nil
            if train.checkState == nil { train.check() }
        }
        .onChange(of: train.checkState) { _, _ in if let text { AccessibilityNotification.Announcement(text).post() } }
    }
    private var text: String? {
        switch train.checkState {
        case .connected(let modal): modal ? "Connected. Modal is ready for training." : "Connected. Training needs a Modal token on the server’s Settings page."
        case .failed(let message): message
        case .checking, nil: nil
        }
    }
    @ViewBuilder private var status: some View {
        switch train.checkState {
        case .checking: HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Checking with your server…").font(.system(size: 15)) }.accessibilityElement(children: .combine)
        case .connected(let modal): StatusLine(kind: modal ? .done : .warning, text: text ?? "")
        case .failed: StatusLine(kind: .failed, text: text ?? "")
        case nil: EmptyView()
        }
    }
}

// MARK: 2 Send

private struct TrainSend: View {
    @ObservedObject var train: Train
    var body: some View {
        if train.preparing || train.sending { sending }
        else if train.total > 0 && train.arrived >= train.total { sent }
        else { introduction }
    }
    private var introduction: some View {
        let ready = train.sendable
        return WizardWindow(steps: Train.steps, current: 1, title: "Send your dictations",
                            aside: "\(ready.count.formatted()) dictation\(ready.count == 1 ? "" : "s") · \(length(ready.seconds))",
                            onBack: { train.step = .connect }, primary: "Send", primaryDisabled: ready.count == 0,
                            extra: AnyView(keyButton("Record training speech…", "⌘R", shortcut: KeyboardShortcut("r", modifiers: .command)) { Navigate.to(.training) }),
                            ruby: true, onPrimary: train.send, content: {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                HStack(alignment: .top, spacing: Spacing.s) {
                    WizardPoint(number: 1, text: "Fennec sends your dictations to your server.")
                    InfoButton(label: "About sending", help: true) {
                        Text("Nothing goes to Modal until you start training on the web page.")
                        Text("Dictations no model answered stay here.")
                    }.padding(.top, 4)
                }
                WizardPoint(number: 2, text: "On its web page, you fix the text and train.")
                WizardPoint(number: 3, text: "Fennec brings back your fixes and your models.")
                if let trouble = train.trouble { StatusLine(kind: .warning, text: trouble) }
            }.frame(maxWidth: 480, alignment: .leading)
        })
    }
    private var sending: some View {
        WizardWindow(steps: Train.steps, current: 1, title: train.paused ? "Sending paused" : "Sending", back: train.paused ? "Continue" : "Pause", backKey: "b",
                     backDisabled: train.preparing, onBack: { train.paused ? train.resume() : train.pause() },
                     primary: train.trouble == nil ? "Open the page" : "Try again", primaryDisabled: train.preparing,
                     extra: train.trouble == nil ? nil : AnyView(Button("Open the page", action: train.openPage).buttonStyle(FennecButtonStyle())),
                     onPrimary: { train.trouble == nil ? train.openPage() : train.tryAgain() }, content: {
            VStack(alignment: .leading, spacing: Spacing.l) {
                if train.preparing {
                    HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Getting your dictations ready…").font(.system(size: 15)) }.accessibilityElement(children: .combine)
                } else {
                    ProgressBar(label: "Sent", count: "\(train.arrived.formatted()) of \(train.total.formatted())", value: Double(train.arrived) / Double(max(1, train.total))).frame(maxWidth: 560)
                }
                if let trouble = train.trouble { StatusLine(kind: .warning, text: trouble) }
            }
        })
    }
    private var sent: some View {
        WizardWindow(steps: Train.steps, current: 1, title: "Sent", onBack: { train.step = .connect }, primary: "Continue", onPrimary: { train.step = .train }, content: {
            ProgressBar(label: "Sent", count: "\(train.arrived.formatted()) of \(train.total.formatted())", value: 1).frame(maxWidth: 560)
        })
    }
}

// MARK: 3 Train

private struct TrainHandOff: View {
    @ObservedObject var train: Train
    var body: some View {
        WizardWindow(steps: Train.steps, current: 2, title: "Review and train on the web", aside: keptUntil(train.session), onBack: { train.step = .send },
                     primary: "Open the page", extra: AnyView(keyButton("Collect", "⌘]", shortcut: KeyboardShortcut("]", modifiers: .command)) { train.step = .collect }),
                     onPrimary: train.openPage, content: {
            VStack(alignment: .leading, spacing: Spacing.l) {
                StatusCard {
                    let sent = train.session?.takes.sent ?? train.total, arrived = train.session?.takes.arrived ?? train.arrived
                    if arrived >= sent { StatusLine(kind: .done, text: "\(sent.formatted()) dictation\(sent == 1 ? "" : "s") sent") }
                    else { StatusLine(kind: .running, text: "\(arrived.formatted()) of \(sent.formatted()) sent") }
                    if let takes = train.session?.takes {
                        if takes.leftToLookAt > 0 { StatusLine(kind: .waiting, text: "\(takes.leftToLookAt.formatted()) left to look at") }
                        else { StatusLine(kind: .done, text: "None left to look at") }
                    }
                    ForEach(train.session?.runs ?? [], id: \.id) { run in StatusLine(kind: Self.glyph(run), text: Self.line(run)) }
                }.frame(maxWidth: 560)
                if let trouble = train.trouble { StatusLine(kind: .warning, text: trouble) }
            }
        })
    }
    static func glyph(_ run: ServerSession.Run) -> Glyph.Kind {
        switch run.state { case "succeeded": .done; case "failed": .failed; case "cancelled", "no_improvement": .waiting; default: .running }
    }
    static func line(_ run: ServerSession.Run) -> String {
        let name = baseName(run.base)
        switch run.state {
        case "succeeded": return "\(name) is ready"
        case "failed": return "\(name) failed" + (run.error.map { " · \($0.message)" } ?? "")
        case "cancelled": return "\(name) was cancelled"
        case "no_improvement": return "\(name): no better than the base model"
        case "running": return run.step.flatMap { step in run.steps.map { "\(name) is training · step \(step) of \($0)" } } ?? "\(name) is training"
        default: return "\(name) is starting"
        }
    }
}

/// The base models the server trains, named as the catalog names them.
func baseName(_ base: String) -> String {
    ["whisper-large-v3-turbo": "Whisper large-v3-turbo", "whisper-large-v3": "Whisper large-v3", "voxtral-mini-3b": "Voxtral Mini 3B"][base] ?? base
}

// MARK: 4 Collect

private struct TrainCollect: View {
    @ObservedObject var train: Train
    @State private var finishing = false
    private var expiring: Bool { train.session?.expiresSoon() == true }
    private var finished: Bool { train.session?.state == "finished" }
    var body: some View {
        WizardWindow(steps: Train.steps, current: 3, title: "Collect", aside: keptUntil(train.session), onBack: { train.step = .train },
                     primary: expiring || finished ? "Collect now" : "Finish…", primaryDisabled: train.session == nil,
                     extra: train.conflicts.isEmpty ? nil : AnyView(keyButton("Choose…", "⌘K", shortcut: KeyboardShortcut("k", modifiers: .command), action: train.choose)),
                     onPrimary: { expiring || finished ? train.collect() : (finishing = true) }, content: {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    if let session = train.session {
                        if expiring, let expiry = session.expiry { ExpiryCard(expiry: expiry, line: notYet(session)) }
                        else if finished { StatusLine(kind: .waiting, text: "Finished. Your server deletes the session once Fennec has everything.") }
                        else if session.uncollected > 0 { StatusLine(kind: .waiting, text: notYet(session)) }
                    }
                    Text("Fixes").font(.cardTitle).accessibilityAddTraits(.isHeader).padding(.top, Spacing.s)
                    StatusCard {
                        StatusLine(kind: .done, text: "\(train.saved.formatted()) saved in Fennec")
                        if !train.conflicts.isEmpty { StatusLine(kind: .warning, text: "\(train.conflicts.count) changed in Fennec since you sent \(train.conflicts.count == 1 ? "it" : "them")") }
                    }
                    Text("Models").font(.cardTitle).accessibilityAddTraits(.isHeader).padding(.top, Spacing.s)
                    if train.models.isEmpty { StatusLine(kind: .waiting, text: "None yet") } else { ModelsCard(train: train) }
                    if let trouble = train.trouble { StatusLine(kind: .warning, text: trouble) }
                }.padding(.trailing, Spacing.xs)
            }.scrollBounceBehavior(.basedOnSize)
        })
        .confirmationDialog("Finish this session?", isPresented: $finishing) {
            Button("Finish", role: .destructive, action: train.finish)
            Button("Cancel", role: .cancel) {}
        } message: {
            let lost = train.lost.map(\.name)
            Text("Your server deletes it once Fennec has your fixes." + (lost.isEmpty ? "" : " Not in Fennec, so lost: \(ListFormatter.localizedString(byJoining: lost))."))
        }
    }
}

/// The To check card's look for the expiry warning: a warning glyph and a 1.5 pt warning border.
private struct ExpiryCard: View {
    let expiry: Date
    let line: String
    var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            Glyph(kind: .warning).padding(.top, 3)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Your server deletes this session \(Calendar.current.isDateInToday(expiry) ? "today" : "on " + expiry.formatted(.dateTime.weekday(.wide))) at \(expiry.formatted(date: .omitted, time: .shortened))")
                    .font(.cardTitle).accessibilityAddTraits(.isHeader)
                Text(line).font(.system(size: 15))
            }
        }
        .padding(.vertical, Spacing.l).padding(.horizontal, 20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.textField))
        .overlay(RoundedRectangle(cornerRadius: Radius.textField).strokeBorder(Palette.warning, lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }
}

/// The session's models: a tick to download, words wrong of the base and of yours on the same held-out takes, the size,
/// and what Fennec has of it.
private struct ModelsCard: View {
    @ObservedObject var train: Train
    private static let widths: (tick: CGFloat, words: CGFloat, size: CGFloat, state: CGFloat) = (28, 224, 64, 200)
    var body: some View {
        let w = Self.widths
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Text("").frame(width: w.tick)
                Text("Your model").frame(maxWidth: .infinity, alignment: .leading)
                Text("Words wrong, before → yours").lineLimit(1).frame(width: w.words, alignment: .trailing)
                Text("Size").frame(width: w.size, alignment: .trailing)
                Text("").frame(width: w.state)
            }.font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).padding(.horizontal, Spacing.m).frame(height: 32)
            ForEach(train.models) { model in Divider(); row(model) }
        }.cardStyle()
    }
    private func row(_ model: ServerModel) -> some View {
        let w = Self.widths, done = train.isImported(model), date = ISO8601DateFormatter().date(from: model.createdAt)
        return HStack(spacing: Spacing.s) {
            Toggle(model.name, isOn: Binding(get: { done || train.chosen.contains(model.id) }, set: { _ in train.toggle(model) })).labelsHidden().toggleStyle(.checkbox)
                .disabled(done).frame(width: w.tick, alignment: .leading).accessibilityLabel("Download \(baseName(model.base)), \(model.name)")
            VStack(alignment: .leading, spacing: 2) {
                Text(baseName(model.base)).font(.system(size: 15, weight: .semibold))
                Text(([model.name] + (date.map { [$0.formatted(.dateTime.day().month(.abbreviated))] } ?? [])).joined(separator: " · ")).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Spacing.xs) {
                if let before = model.baseWER { WordsWrongBar(value: before, count: nil, barWidth: 36) }
                Text("→").foregroundStyle(Palette.secondaryLabel).accessibilityHidden(true)
                if let after = model.adapterWER { WordsWrongBar(value: after, count: nil, combined: true, barWidth: 36) }
            }.frame(width: w.words, alignment: .trailing)
                .accessibilityElement(children: .ignore).accessibilityLabel("Words wrong \(percent(model.baseWER)) before, \(percent(model.adapterWER)) with yours")
            Text(bytes(model.bytes)).monospacedDigit().frame(width: w.size, alignment: .trailing)
            state(model, done: done).frame(width: w.state, alignment: .trailing)
        }
        .font(.system(size: 13)).padding(.horizontal, Spacing.m).padding(.vertical, Spacing.xs).frame(minHeight: 44)
    }
    @ViewBuilder private func state(_ model: ServerModel, done: Bool) -> some View {
        if done { StatusLine(kind: .done, text: "Imported") }
        else if let fraction = train.progress[model.id] {
            HStack(spacing: Spacing.s) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(bytes(Int64(fraction * Double(model.bytes)))) of \(bytes(model.bytes))").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit().fixedSize()
                    ProgressView(value: fraction).progressViewStyle(.linear).frame(width: 96).accessibilityLabel("Downloading \(model.name)")
                }
                Button("Cancel") { train.cancelDownload(model) }.buttonStyle(FennecButtonStyle()).accessibilityLabel("Cancel the download of \(model.name)")
            }
        } else if let error = train.modelErrors[model.id] {
            StatusLine(kind: .failed, text: "Failed").help(error).accessibilityValue(error)
        } else { Text("Not yet").foregroundStyle(Palette.secondaryLabel) }
    }
}

// MARK: Which text is right?

/// One conflict at a time, with the player: Fennec's text and the web's as reading rows, the words that differ marked.
/// ⌘1 keeps Fennec's and ⌘2 takes the web's; the arrow keys move the highlight and Return uses it; Tab moves between
/// controls. Edit the text ⌘E edits the highlighted one by hand, and Later ⌘[ keeps Fennec's text and asks next time.
struct TrainConflict: View {
    @ObservedObject var train: Train
    @ObservedObject var dictation: Dictation
    @State var web = false
    /// The text being edited by hand, or nil.
    @State var editing: String?
    @FocusState private var focused: Bool
    var body: some View {
        // The last one answered: the window shows Collect or Done next.
        if let conflict = train.conflict { question(conflict) }
    }
    @ViewBuilder private func question(_ conflict: ServerConflict) -> some View {
        let recording = dictation.history.first { $0.id == conflict.recordingID }
        let mine = recording?.finalText ?? "", theirs = conflict.webText
        WizardWindow(steps: Train.steps, current: 3, title: "Which text is right?", aside: "\(train.conflictIndex + 1) of \(train.conflicts.count)",
                     back: editing == nil ? "Later" : "Cancel", onBack: { if editing == nil { train.later(); web = false } else { editing = nil } },
                     primary: editing == nil ? "Use this" : "Save", primaryDisabled: editing?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true,
                     primaryShortcut: editing == nil ? .defaultAction : KeyboardShortcut(.return, modifiers: .command),
                     extra: editing == nil ? AnyView(keyButton("Edit the text", "⌘E", shortcut: KeyboardShortcut("e", modifiers: .command)) { editing = web ? theirs : mine }) : nil,
                     onPrimary: {
                         if let editing { pick(conflict, editing) } else { pick(conflict, web ? theirs : nil) }
                     }, content: {
            VStack(alignment: .leading, spacing: Spacing.m) {
                if let recording {
                    Text("\(when(recording.createdAt)) · \(clock(recording.duration))").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                    DictationPlayer(url: try? dictation.store.url(for: recording.path), typing: editing != nil, length: recording.duration).id(recording.id)
                }
                if let text = editing {
                    TextEditor(text: Binding(get: { text }, set: { editing = $0 })).font(.system(size: 17)).scrollContentBackground(.hidden).padding(Spacing.s)
                        .frame(minHeight: 120, maxHeight: 220).cardStyle().focused($focused).accessibilityLabel("Text")
                        .onAppear { focused = true }
                } else {
                    VStack(spacing: 0) {
                        Button { pick(conflict, nil) } label: { ConflictRow(key: "⌘1", text: mine, other: theirs, source: "Keep · in Fennec", highlighted: !web) }
                            .buttonStyle(.plain).keyboardShortcut("1", modifiers: .command)
                        Divider()
                        Button { pick(conflict, theirs) } label: { ConflictRow(key: "⌘2", text: theirs, other: mine, source: "Fixed on the web", highlighted: web) }
                            .buttonStyle(.plain).keyboardShortcut("2", modifiers: .command)
                    }
                    .clipShape(.rect(cornerRadius: Radius.textField)).cardStyle().focusable().focused($focused)
                    .onKeyPress(.upArrow) { web = false; return .handled }.onKeyPress(.downArrow) { web = true; return .handled }
                    .onAppear { focused = true }
                }
                if let trouble = train.trouble { StatusLine(kind: .warning, text: trouble) }
            }
        })
        .onChange(of: conflict.id) { web = false; editing = nil }
    }
    /// Each choice carries the question it answers: a key's action can come from the window as it was drawn before.
    private func pick(_ conflict: ServerConflict, _ text: String?) {
        train.resolve(conflict, text: text); editing = nil; web = false
    }
}

/// A text to choose, as a reading row: its key cap, the text in the choice size with the words the other text doesn't
/// have marked as replaced words, and where it is from.
private struct ConflictRow: View {
    let key: String
    let text: String
    let other: String
    let source: String
    let highlighted: Bool
    @AppStorage(DefaultsKey.textSize) private var textSize = "M"
    @Environment(\.colorScheme) private var scheme
    @Environment(\.increasedContrast) private var increased
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            KeyCap(key: key)
            Text(marked).font(.system(size: TextSize.choice(textSize))).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Text(source).font(.meta).foregroundStyle(Palette.secondaryLabel)
        }
        .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.m).frame(minHeight: 48)
        .background(highlighted ? AnyShapeStyle(Palette.accentSoft) : AnyShapeStyle(Color.clear))
        .overlay(alignment: .leading) { if highlighted { Rectangle().fill(Palette.accent).frame(width: 3) } }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore).accessibilityLabel("Command \(key.dropFirst()), \(source), \(text.isEmpty ? "no text" : text)")
        .accessibilityAddTraits(highlighted ? [.isButton, .isSelected] : .isButton)
    }
    private var marked: AttributedString {
        var string = AttributedString(text.isEmpty ? "—" : text)
        let dark = scheme == .dark
        for range in Words.differing(text, from: other) {
            guard let swift = Range(range, in: text), let lower = AttributedString.Index(swift.lowerBound, within: string),
                  let upper = AttributedString.Index(swift.upperBound, within: string) else { continue }
            if !highlighted { string[lower..<upper].backgroundColor = Palette.accentSoft.color(dark: dark) }
            string[lower..<upper].underlineStyle = Text.LineStyle(pattern: .solid, color: Palette.accent.color(dark: dark, increased: increased))
        }
        return string
    }
}

// MARK: Done

private struct TrainDone: View {
    @ObservedObject var train: Train
    var body: some View {
        let model = train.toTurnOn
        WizardWindow(steps: Train.steps, current: 3, title: train.finished ? "All collected" : "Session over", back: nil, primary: model.map { "Turn on \($0.name)" } ?? "Done",
                     extra: model == nil ? nil : AnyView(keyButton("Done", "Esc", shortcut: .cancelAction) { train.done() }),
                     ruby: true, onPrimary: { train.done(turnOn: model != nil) }, content: {
            VStack(alignment: .leading, spacing: Spacing.l) {
                StatusCard {
                    StatusLine(kind: .done, text: "\(train.saved.formatted()) fix\(train.saved == 1 ? "" : "es") saved in Fennec")
                    ForEach(train.imported.values.sorted { $0.name < $1.name }, id: \.id) { StatusLine(kind: .done, text: "\($0.name) imported") }
                    if train.finished { StatusLine(kind: .done, text: "Your server deleted the session") }
                    else { StatusLine(kind: .warning, text: "Your server deleted the session before it was finished") }
                    if !train.conflicts.isEmpty {
                        HStack {
                            StatusLine(kind: .warning, text: "\(train.conflicts.count) changed in Fennec, still to choose")
                            Spacer()
                            keyButton("Choose…", "⌘K", shortcut: KeyboardShortcut("k", modifiers: .command), action: train.choose)
                        }
                    }
                }.frame(maxWidth: 560)
            }
        })
    }
}

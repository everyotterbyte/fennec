import AppKit
import FennecKit
import SwiftUI

/// Training (spec › Training): the speech for training, the two ways to train a model of the voice (on the speaker's
/// Fennec server, once Fennec Service connects it, or with fennec-trainer's command line), and the sessions' cards.
struct TrainingView: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var train: Train
    @ObservedObject var models: Models
    let open: (Navigate.Destination) -> Void
    @State private var error: String?
    @State private var pastHeight: CGFloat = 0
    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                Text("Training").font(.windowTitle).accessibilityAddTraits(.isHeader)
                HStack(alignment: .center, spacing: Spacing.l) {
                    SpeechEnough(suggestions: dictation.suggestions)
                    Button("Record training speech…") { Navigate.to(.recordTraining) }.buttonStyle(FennecButtonStyle())
                }
                HStack(alignment: .top, spacing: Spacing.l) {
                    card("On your Fennec server", info: "Fennec sends your dictations to your server. On its web page you fix the text and train. Fixes come back into your dictations as they are made, and you download the models here. Nothing goes to Modal until you train, and dictations no model answered stay here.") {
                        server
                    }
                    card("With the command line", info: "fennec-trainer trains a model from the export on your own machine and makes a package to import here.") {
                        Spacer(minLength: 0)
                        HStack(spacing: Spacing.s) {
                            Button("Export for training…") { do { try exportForTraining(dictation.store) } catch { self.error = error.localizedDescription } }.buttonStyle(FennecButtonStyle())
                            Button("Import a trained model…") { importTrainedModel(models) }.buttonStyle(FennecButtonStyle()).disabled(models.importing)
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
                if let error { StatusLine(kind: .warning, text: error).font(.system(size: 13)) }
                if !models.notice.isEmpty { StatusLine(kind: .warning, text: models.notice).font(.system(size: 13)) }
                if !train.cards.isEmpty {
                    Text("Sessions").font(.cardTitle).accessibilityAddTraits(.isHeader).padding(.top, Spacing.s)
                    if let card = train.card { SessionCard(train: train, card: card, models: models).id("session") }
                    // Past sessions, two a row in the 1000 pt window.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Spacing.l, alignment: .top)], spacing: Spacing.l) {
                        ForEach(train.cards.filter { $0.ending != nil }) { PastSession(train: train, card: $0, models: models, height: pastHeight) }
                    }.evenCards($pastHeight)
                }
            }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
        // Home's Download and Collect now, the expiry problem and the menu show the session's card.
        .onChange(of: train.showCard, initial: true) { _, show in if show { withAnimation { proxy.scrollTo("session", anchor: .top) }; train.showCard = false } }
        }
        // While Training is showing the session is read often, so the card follows the page.
        .onAppear { train.watching(true) }.onDisappear { train.watching(false) }
    }
    /// Not connected, a session started elsewhere, or ready to start.
    @ViewBuilder private var server: some View {
        if train.client == nil {
            StatusLine(kind: .waiting, text: "Not connected")
            Spacer(minLength: 0)
            Button("Connect…") { open(.service) }.buttonStyle(FennecButtonStyle(.primary))
        } else if train.elsewhere != nil {
            StatusLine(kind: .warning, text: "Your server has a session started elsewhere")
            Spacer(minLength: 0)
            keyButton("Open the page", "⌘O", .primary, shortcut: KeyboardShortcut("o", modifiers: .command), action: train.openPage)
        } else if train.active {
            Text("A session is active").font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel)
            Spacer(minLength: 0)
            Button("Start training on your server") {}.buttonStyle(FennecButtonStyle()).disabled(true)
        } else {
            let ready = train.sendable
            Text(ready.count == 0 ? "Nothing to send" : "\(ready.count.formatted()) dictation\(ready.count == 1 ? "" : "s") · \(length(ready.seconds))")
                .font(.system(size: 15)).foregroundStyle(Palette.secondaryLabel)
            if let trouble = train.trouble { StatusLine(kind: .warning, text: trouble) }
            Spacer(minLength: 0)
            if ready.count == 0 { Button("Start training on your server") {}.buttonStyle(FennecButtonStyle()).disabled(true) }
            else { keyButton("Start training on your server", "⌘↩", .primary, shortcut: KeyboardShortcut(.return, modifiers: .command), action: train.startSession) }
        }
    }
    private func card(_ title: String, info: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: 6) { Text(title).font(.cardTitle).accessibilityAddTraits(.isHeader); InfoButton(info) }
            content()
        }.padding(Spacing.l).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).cardStyle()
            .accessibilityElement(children: .contain)
    }
}

/// The active session's card: sending, the page, the runs, the fixes, the models, and the end (spec › Training).
private struct SessionCard: View {
    @ObservedObject var train: Train
    let card: ServerSessionCard
    @ObservedObject var models: Models
    @State private var finishing = false
    @State private var deleting = false
    private var session: ServerSession? { train.session }
    private var connected: Bool { train.client != nil }
    /// Connected to the card's own session: its actions are offered.
    private var live: Bool { connected && train.known != nil }
    /// The deadline: the server's, or the one kept on the card while Fennec can't read it.
    private var expiry: Date? { session?.expiry ?? card.expiry }
    private var expiring: Bool {
        if let session { return session.expiresSoon() }
        return card.uncollected && expiry.map { $0.timeIntervalSinceNow < ServerSession.warning } == true
    }
    /// What the card offers, worked out once per draw: the model Download is next for (⌘D), the one to turn on (⌘T),
    /// and the one primary: Collect now while expiring, then Download, Turn on, Open the page.
    private struct Plan {
        enum Primary { case collect, download, turnOn, page, none }
        let next: ServerModel?, turnOn: String?, primary: Primary
    }
    private var plan: Plan {
        let next = train.models.filter { train.isOpen($0) && train.modelErrors[$0.id] == nil }.max { $0.createdAt < $1.createdAt }
        let turnOn = train.models.compactMap { train.collected[$0.id]?.catalogID }.first { id in !models.enabled.contains(id) && models.catalog.contains { $0.id == id } }
        let primary: Plan.Primary = !live ? .none : expiring ? .collect : next != nil ? .download : turnOn != nil ? .turnOn : .page
        return Plan(next: next, turnOn: turnOn, primary: primary)
    }
    var body: some View {
        let plan = plan
        VStack(alignment: .leading, spacing: 0) {
            header(plan).padding(Spacing.l)
            if expiring, let expiry {
                NextCard(kicker: nil, line: "Your server deletes this session \(Calendar.current.isDateInToday(expiry) ? "today" : "on " + expiry.formatted(.dateTime.weekday(.wide))) at \(expiry.formatted(date: .omitted, time: .shortened))",
                         action: live ? "Collect now" : nil, run: train.collect, detail: session.flatMap { $0.uncollected > 0 ? notYet($0) : nil },
                         key: ("⌘↩", KeyboardShortcut(.return, modifiers: .command)))
                    .padding(.horizontal, Spacing.l).padding(.bottom, Spacing.l)
            }
            rows(plan)
            if !live && train.known == nil {
                // A start that never opened can be let go.
                Divider()
                HStack { Spacer(); Button("Cancel", action: train.cancelStart).buttonStyle(FennecButtonStyle()) }.padding(Spacing.l)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .accessibilityElement(children: .contain)
        .confirmationDialog("Finish this session?", isPresented: $finishing) {
            Button("Finish", role: .destructive, action: train.finish)
            Button("Cancel", role: .cancel) {}
        } message: {
            let lost = train.lost.map(\.name)
            Text("Training stops, and your server deletes the session once Fennec has your fixes." + (lost.isEmpty ? "" : " Not in Fennec, so lost: \(ListFormatter.localizedString(byJoining: lost))."))
        }
        .confirmationDialog("Delete this session now?", isPresented: $deleting) {
            Button("Delete", role: .destructive, action: train.deleteNow)
            Button("Cancel", role: .cancel) {}
        } message: { Text("What isn’t in Fennec yet is lost." + (session.map { $0.uncollected > 0 ? " " + notYet($0) : "" } ?? "")) }
    }
    private func header(_ plan: Plan) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(when(card.started)).font(.cardTitle).accessibilityAddTraits(.isHeader)
                Text(state + (!expiring ? expiry.flatMap { $0 > Date() ? " · kept until " + dayAndTime($0) : nil } ?? "" : "")).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            }
            Spacer()
            if live {
                keyButton("Open the page", "⌘O", plan.primary == .page ? .primary : .secondary, shortcut: KeyboardShortcut("o", modifiers: .command), action: train.openPage)
                Menu {
                    if session?.state != "finished" { Button("Finish…") { finishing = true } }
                    Button("Delete now…", role: .destructive) { deleting = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for this session")
            }
        }
    }
    private var state: String {
        guard connected else {
            let seen = card.seen.map { " · last seen " + when($0) } ?? ""
            let gone = expiry.map { $0 < Date() } == true ? " · Your server may have deleted this session" : ""
            return "Not connected" + seen + gone
        }
        if train.known == nil { return "Preparing" }
        if train.sending { return train.paused ? "Sending paused" : "Sending" }
        return session?.state == "finished" ? "Finished · waiting for Fennec to collect" : "On the web"
    }
    /// The card's rows, each under a hairline.
    @ViewBuilder private func rows(_ plan: Plan) -> some View {
        if train.preparing {
            row { HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Getting your dictations ready…").font(.system(size: 15)) }.accessibilityElement(children: .combine) }
        } else if train.sending {
            row {
                HStack(spacing: Spacing.l) {
                    ProgressBar(label: "Sent", count: "\(train.arrived.formatted()) of \(train.total.formatted())", value: Double(train.arrived) / Double(max(1, train.total))).frame(maxWidth: 480)
                    Spacer()
                    if connected { keyButton(train.paused ? "Continue" : "Pause", "⌘B", shortcut: KeyboardShortcut("b", modifiers: .command)) { train.paused ? train.resume() : train.pause() } }
                }.padding(.vertical, Spacing.s)
            }
        } else if let takes = session?.takes {
            // Sent, what is left to look at on the page and the fixes so far, in one row.
            let left = takes.leftToLookAt, fixes = train.fixes.count
            row {
                HStack(spacing: Spacing.xs) {
                    StatusLine(kind: .done, text: ["\(takes.sent.formatted()) dictation\(takes.sent == 1 ? "" : "s") sent",
                                                                         left > 0 ? "\(left.formatted()) left to look at" : "none left to look at",
                                                                         "\(fixes.formatted()) fix\(fixes == 1 ? "" : "es") from the web"].joined(separator: " · "))
                    if train.fixes.replaced > 0 { InfoButton("\(train.fixes.replaced) replaced a text you edited in Fennec. The web’s fix wins; your text stays as an earlier one.", label: "Fixes that replaced your edits") }
                }
            }
        }
        if let session {
            ForEach(session.runs.filter { $0.state != "succeeded" }, id: \.id) { run in row { StatusLine(kind: Self.glyph(run), text: Self.line(run)) } }
        }
        ForEach(train.models.sorted { $0.createdAt > $1.createdAt }) { model in
            row { ModelRow(train: train, model: model, models: models, actions: connected, next: plan.primary == .download && model.id == plan.next?.id, turnOnKey: plan.primary == .turnOn ? plan.turnOn : nil) }
        }
        if let trouble = train.trouble {
            row {
                HStack {
                    StatusLine(kind: .warning, text: trouble)
                    Spacer()
                    if connected { keyButton("Try again", "⌘R", shortcut: KeyboardShortcut("r", modifiers: .command), action: train.tryAgain) }
                }
            }
        }
    }
    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) { Divider(); content().padding(.horizontal, Spacing.l).frame(minHeight: 44, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading) }
    }
    static func glyph(_ run: ServerSession.Run) -> Glyph.Kind {
        switch run.state { case "failed": .failed; case "cancelled", "no_improvement": .waiting; default: .running }
    }
    static func line(_ run: ServerSession.Run) -> String {
        let name = run.name
        switch run.state {
        case "failed": return "\(name) failed" + (run.error.map { " · \($0.message)" } ?? "")
        case "cancelled": return "\(name) was cancelled"
        case "no_improvement": return "\(name): no better than the base model"
        case "running": return run.step.flatMap { step in run.steps.map { "\(name) is training · step \(step) of \($0)" } } ?? "\(name) is training"
        case "queued", "waiting": return "\(name) is waiting"
        default: return "\(name) is starting"
        }
    }
}

/// A finished model on the session's card: one element with all its figures, and one button for its state.
private struct ModelRow: View {
    @ObservedObject var train: Train
    let model: ServerModel
    @ObservedObject var models: Models
    /// Fennec is connected: the row offers its action. Otherwise it only says its state.
    let actions: Bool
    /// The newest model not yet in Fennec: Download is the primary, with ⌘D.
    let next: Bool
    /// The imported model Turn on's ⌘T is for.
    let turnOnKey: String?
    /// Where the model is, worked out once per draw for both the row and its accessible name.
    private enum State {
        case inUse, imported, turnOn(String), downloading(Double), declined, failed(String), stopped, open
        var words: String {
            switch self {
            case .inUse: "In use"; case .imported, .turnOn: "Imported"; case .downloading(let f): "Downloading, \(Int(f * 100)) percent"
            case .declined: "Not downloaded"; case .failed(let error): "Failed: \(error)"; case .stopped: "Stopped"; case .open: "Not downloaded"
            }
        }
    }
    private var state: State {
        if let collected = train.collected[model.id], collected.imported {
            guard let id = collected.catalogID, models.catalog.contains(where: { $0.id == id }) else { return .imported }
            return models.enabled.contains(id) ? .inUse : .turnOn(id)
        }
        if let fraction = train.progress[model.id] { return .downloading(fraction) }
        if train.isDeclined(model) { return .declined }
        if let error = train.modelErrors[model.id] { return .failed(error) }
        return train.wanted[model.id] == true ? .stopped : .open
    }
    var body: some View {
        let date = ISO8601DateFormatter.server(model.createdAt), state = state
        HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).font(.system(size: 15, weight: .semibold))
                Text(([baseName(model.base)] + (date.map { [$0.formatted(.dateTime.day().month(.abbreviated))] } ?? [])).joined(separator: " · ")).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Spacing.xs) {
                if let before = model.baseWER { WordsWrongBar(value: before, count: nil, barWidth: 36) }
                Text("→").foregroundStyle(Palette.secondaryLabel)
                if let after = model.adapterWER { WordsWrongBar(value: after, count: nil, combined: true, barWidth: 36) }
            }.accessibilityHidden(true)
            Text(bytes(model.bytes)).monospacedDigit().font(.system(size: 13)).frame(width: 64, alignment: .trailing)
            action(state).frame(minWidth: 220, alignment: .trailing)
        }
        .padding(.vertical, Spacing.xs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.name), \(baseName(model.base))\(date.map { ", " + $0.formatted(.dateTime.day().month(.wide)) } ?? ""), words wrong \(percent(model.baseWER)) before, \(percent(model.adapterWER)) with yours, \(bytes(model.bytes)), \(state.words)")
    }
    @ViewBuilder private func action(_ state: State) -> some View {
        switch (actions, state) {
        case (true, .turnOn(let id)):
            if turnOnKey == id { keyButton("Turn on", "⌘T", .primary, shortcut: KeyboardShortcut("t", modifiers: .command)) { train.turnOn(id) } }
            else { Button("Turn on") { train.turnOn(id) }.buttonStyle(FennecButtonStyle()) }
        case (true, .downloading(let fraction)):
            HStack(spacing: Spacing.s) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(bytes(Int64(fraction * Double(model.bytes)))) of \(bytes(model.bytes))").font(.meta).foregroundStyle(Palette.secondaryLabel).monospacedDigit().fixedSize()
                    ProgressView(value: fraction).progressViewStyle(.linear).frame(width: 96)
                }
                Button("Cancel") { train.cancelDownload(model) }.buttonStyle(FennecButtonStyle())
            }
        case (true, .failed(let error)):
            HStack(spacing: Spacing.s) {
                StatusLine(kind: .failed, text: error).font(.system(size: 13))
                Button("Try again") { train.choose(model) }.buttonStyle(FennecButtonStyle())
            }
        case (true, .stopped), (true, .open):
            HStack(spacing: Spacing.s) {
                if case .stopped = state { Text("Stopped · \(bytes(train.partial(model))) of \(bytes(model.bytes))").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) }
                if next { keyButton("Download", "⌘D", .primary, shortcut: KeyboardShortcut("d", modifiers: .command)) { train.choose(model) } }
                else { Button("Download") { train.choose(model) }.buttonStyle(FennecButtonStyle()) }
            }
        case (_, .inUse), (_, .imported), (_, .turnOn): StatusLine(kind: .done, text: state.words)
        default: Text(state.words).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
        }
    }
}

/// A past session's card: its dates, how it ended, what was sent and fixed, and the models it gave.
private struct PastSession: View {
    @ObservedObject var train: Train
    let card: ServerSessionCard
    @ObservedObject var models: Models
    /// The tallest past session's, so every one is as tall.
    let height: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(dates).font(.cardTitle).accessibilityAddTraits(.isHeader)
            Text(summary).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            Spacer(minLength: 0)
            ForEach(card.models, id: \.self) { id in
                HStack(spacing: Spacing.s) {
                    if let model = models.catalog.first(where: { $0.id == id }) {
                        Text(model.name).font(.system(size: 15))
                        Spacer()
                        if !models.enabled.contains(id) { Button("Turn on") { train.turnOn(id) }.buttonStyle(FennecButtonStyle()) }
                        else { StatusLine(kind: .done, text: "In use").font(.system(size: 13)) }
                    } else { Text("A model since removed").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) }
                }
            }
        }
        .padding(Spacing.l).evenCard(height).cardStyle()
        .accessibilityElement(children: .contain)
    }
    /// "Finished · 2,900 sent · 0 fixes".
    private var summary: String {
        let ending = ["finished": "Finished", "deleted": "Deleted", "expired": "Expired", "elsewhere": "Left on another server"][card.ending ?? ""] ?? "Ended"
        let sent = card.arrived < card.total ? "\(card.arrived.formatted()) of \(card.total.formatted()) sent" : "\(card.total.formatted()) sent"
        let fixes = "\(card.fixes.formatted()) fix\(card.fixes == 1 ? "" : "es")"
        return [ending + (card.uncollected ? ", not all collected" : ""), sent, fixes].joined(separator: " · ")
    }
    private var dates: String {
        guard let start = ISO8601DateFormatter.server(card.started) else { return "" }
        let end = card.ended.flatMap(ISO8601DateFormatter.server) ?? start
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        return Calendar.current.isDate(start, inSameDayAs: end) ? start.formatted(style) : start.formatted(style) + "–" + end.formatted(style)
    }
}

/// "Sat 28 Nov, 14:02".
func dayAndTime(_ date: Date) -> String { date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) }
/// "37 fixes and 1 model aren’t in Fennec yet."
func notYet(_ session: ServerSession) -> String {
    let fixes = session.changesUnconfirmed, models = session.modelsUnconfirmed
    let parts = [fixes > 0 ? "\(fixes.formatted()) fix\(fixes == 1 ? "" : "es")" : nil, models > 0 ? "\(models) model\(models == 1 ? "" : "s")" : nil].compactMap(\.self)
    return ListFormatter.localizedString(byJoining: parts) + (session.uncollected == 1 ? " isn’t" : " aren’t") + " in Fennec yet."
}
/// "9 h 40 min", "12 min", or "1 min" for less.
private func length(_ seconds: Double) -> String {
    let minutes = max(1, Int((seconds / 60).rounded())), hours = minutes / 60
    return hours > 0 ? "\(hours) h \(minutes % 60) min" : "\(minutes) min"
}
/// The base models the server trains, named as the catalog names them.
func baseName(_ base: String) -> String {
    ["whisper-large-v3-turbo": "Whisper large-v3-turbo", "whisper-large-v3": "Whisper large-v3", "voxtral-mini-3b": "Voxtral Mini 3B"][base] ?? base
}

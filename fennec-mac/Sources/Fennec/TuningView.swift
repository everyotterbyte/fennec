import AppKit
import FennecKit
import SwiftUI

/// What New tune… starts with: Home's suggestion, Models' Tune… and the menu choose English and Past dictations.
struct NewTune: Identifiable, Equatable {
    let id = UUID()
    var language = Language.english
    var source = TuneRecord.Source.dictations
    /// A voice test: Record new takes rather than Use your earlier takes.
    var newTakes = false
}

/// Tuning (spec › Tuning): New tune… and every tune as a card, the unfinished first, then newest first.
struct TuningView: View {
    @ObservedObject var dictation: Dictation
    @Binding var newTune: NewTune?
    var body: some View {
        let tunes = dictation.tunes
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                HStack {
                    Text("Tuning").font(.windowTitle).accessibilityAddTraits(.isHeader)
                    Spacer()
                    keyButton("New tune…", "⌘N", .primary, shortcut: KeyboardShortcut("n", modifiers: .command)) { newTune = NewTune() }
                }
                if tunes.isEmpty {
                    Text("No tunes yet").font(.cardTitle).foregroundStyle(Palette.secondaryLabel).padding(.top, Spacing.xl)
                }
                ForEach(tunes) { TuneCard(dictation: dictation, tune: $0, tunes: tunes) }
            }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $newTune) { NewTuneSheet(dictation: dictation, choice: $0) }
        .onAppear(perform: dictation.refreshTunes)
    }
}

/// A tune's language or mix and source, as its card and the sheet name them.
func tuneTitle(_ tune: TuneRecord) -> String {
    let language = tune.language == Language.mixed ? tune.languages.map { Language.name($0) }.joined(separator: " + ") : Language.name(tune.language)
    return language + " · " + (tune.source == .dictations ? "Past dictations" : "Voice test")
}

/// One tune (spec › Tuning): what it is, how far it got, the models it compared, its recommendation and its state.
private struct TuneCard: View {
    @ObservedObject var dictation: Dictation
    let tune: TuneRecord
    /// Every tune, for Replaced by and whether this one is the newest of its language or mix.
    let tunes: [TuneRecord]
    @State private var removing = false
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(tuneTitle(tune)).font(.cardTitle).accessibilityAddTraits(.isHeader)
                Text(day(tune.startedAt)).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                Spacer()
                Text(progress).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            }
            if tune.finished { recommendation }
            DisclosureGroup("\(tune.models.count) models compared") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(compared, id: \.self) { id in
                        HStack {
                            Text(dictation.name(id))
                            Spacer()
                            Text(tune.standing?.rows[id].map { scorePercent($0.score) } ?? "").monospacedDigit().foregroundStyle(Palette.secondaryLabel)
                        }.font(.system(size: 13)).accessibilityElement(children: .combine)
                    }
                }.padding(.top, Spacing.xs)
            }.font(.system(size: 13))
            HStack(spacing: Spacing.s) {
                if tune.finished {
                    Text(state).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                    Spacer()
                    if offersUse { Button("Use these models…") { Navigate.to(.tuneResults(tune.id)) }.buttonStyle(FennecButtonStyle(.primary)) }
                } else {
                    Spacer()
                    Button("End") { if tune.compared >= VoiceRanking.minimum { Navigate.to(.endTune(tune.id)) } else { removing = true } }.buttonStyle(FennecButtonStyle())
                    HStack(spacing: Spacing.xs) {
                        Button("Continue") { Navigate.to(.continueTune(tune.id)) }.buttonStyle(FennecButtonStyle(.primary)).disabled(gone)
                        if gone { InfoButton("\(tune.language == Language.mixed ? "This mix" : Language.name(tune.language)) is no longer one of your languages. Add it again in Settings to continue.") }
                    }
                }
            }
        }
        .padding(Spacing.l).frame(maxWidth: .infinity, alignment: .leading).cardStyle()
        .accessibilityElement(children: .contain)
        .alert("Remove this tune?", isPresented: $removing) {
            Button("Remove", role: .destructive) { Navigate.to(.endTune(tune.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Fewer than \(VoiceRanking.minimum) are compared. The answers stay as scores.") }
    }
    private var noun: String { tune.source == .dictations ? "dictations" : "phrases" }
    /// "Paused · 12 compared", or "23 dictations · your top 4 is settled".
    private var progress: String {
        guard tune.finished else { return "Paused · \(tune.compared) compared" }
        return "\(tune.compared) \(noun) · " + (tune.standing?.settled == true ? "your top 4 is settled" : "not settled")
    }
    /// The ranking's order once finished, else the models chosen.
    private var compared: [String] { tune.standing?.order ?? tune.models }
    /// Its language or mix is no longer the speaker's: Continue is off.
    private var gone: Bool {
        tune.language == Language.mixed ? tune.languages != dictation.languages : !dictation.languages.contains(tune.language)
    }
    @ViewBuilder private var recommendation: some View {
        let added = tune.added, removed = tune.removed
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            if added.isEmpty && removed.isEmpty {
                Text("Keep your current models").font(.system(size: 15))
            } else {
                (names("Add", added) + Text(added.isEmpty || removed.isEmpty ? "" : " · ") + names("Remove", removed)).font(.system(size: 15))
            }
            if (added + removed).contains(where: unavailable) {
                InfoButton("A struck-through model is no longer in Fennec’s list, or your key can’t use it. It can’t be turned on.")
            }
        }
    }
    private func names(_ verb: String, _ ids: [String]) -> Text {
        guard !ids.isEmpty else { return Text("") }
        return ids.enumerated().reduce(Text(verb + " ")) { text, item in
            let name = Text(dictation.name(item.element)).strikethrough(unavailable(item.element))
            return text + (item.offset == 0 ? name : Text(", ") + name)
        }
    }
    private func unavailable(_ id: String) -> Bool { !dictation.models.catalog.contains { $0.id == id && dictation.models.isReady($0) } }
    /// Used or Not used, then Replaced by once a newer tune of its language or mix has finished.
    private var state: String {
        let used = tune.usedAt.map { "Used on \(day($0))" } ?? "Not used"
        guard let newer = newer.first else { return used }
        return used + " · Replaced by the tune of \(day(newer.startedAt))"
    }
    /// The finished tunes of its language or mix started after it, newest first.
    private var newer: [TuneRecord] {
        tunes.filter { $0.finished && $0.language == tune.language && $0.languages == tune.languages && $0.startedAt > tune.startedAt }
    }
    /// The newest finished tune of its language or mix whose top 4 differs from the models in use now.
    private var offersUse: Bool {
        guard newer.isEmpty, let top = tune.standing?.top else { return false }
        return Set(top) != Set(dictation.cloudInUse(tune.language))
    }
    private func day(_ iso: String) -> String { (ISO8601DateFormatter().date(from: iso) ?? Date()).formatted(.dateTime.day().month(.abbreviated)) }
}

/// New tune…: the language or mix, the source and, for a voice test, the takes; Start opens the tune.
struct NewTuneSheet: View {
    @ObservedObject var dictation: Dictation
    @State var choice: NewTune
    @Environment(\.dismiss) private var dismiss
    @State private var usable = 0
    @State private var earlier = 0
    var body: some View {
        let few = usable < VoiceRanking.minimum, english = choice.language == Language.english
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("New tune").font(.cardTitle).accessibilityAddTraits(.isHeader)
            Picker("Language", selection: $choice.language) {
                ForEach(dictation.languages.filter { !Language.unspaced.contains($0) }, id: \.self) { Text(Language.name($0)).tag($0) }
                if dictation.languageChoices.contains(Language.mixed) {
                    Text(dictation.languages.map { Language.name($0) }.joined(separator: " + ")).tag(Language.mixed)
                }
            }.fixedSize()
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Source").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                HStack(spacing: Spacing.xs) {
                    radio("Past dictations", on: choice.source == .dictations) { choice.source = .dictations }.disabled(!english || few)
                    if !english { InfoButton("Fennec compares on past dictations in English only. Tune other languages with a voice test.") }
                    else if few { InfoButton("Dictate \(VoiceRanking.minimum - usable) more first. Tune compares on dictations you pasted or copied and corrected.") }
                }
                radio("A voice test", on: choice.source == .voiceTest) { choice.source = .voiceTest }
            }
            if choice.source == .voiceTest {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Takes").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                    HStack(spacing: Spacing.s) {
                        radio("Use your earlier takes", on: !choice.newTakes) { choice.newTakes = false }.disabled(earlier == 0)
                        if earlier > 0 { Text("\(earlier) phrases kept").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) }
                    }
                    radio("Record new takes", on: choice.newTakes) { choice.newTakes = true }
                }
            }
            HStack {
                Spacer()
                keyButton("Cancel", "Esc", shortcut: .cancelAction) { dismiss() }
                keyButton("Start", "↩", .primary, shortcut: .defaultAction, action: start).disabled(choice.source == .dictations && (!english || few))
            }
        }
        .padding(Spacing.xl).frame(width: 440)
        .onAppear {
            usable = (try? dictation.store.testRecordings(sets: [TestSet.dictationsID]).count) ?? 0
            if usable < VoiceRanking.minimum { choice.source = .voiceTest }
            update()
        }
        // Another language and a mix are tuned with a voice test, on earlier takes when there are some.
        .onChange(of: choice.language) { _, language in if language != Language.english { choice.source = .voiceTest }; update() }
    }
    private func update() {
        earlier = dictation.earlierTakes(choice.language)
        choice.newTakes = earlier == 0
    }
    private func radio(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.s) { Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Palette.accent : Palette.secondaryLabel); Text(title) }
                .font(.system(size: 15)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
    private func start() { dismiss(); Navigate.to(.startTune(choice.language, choice.source, newTakes: choice.source == .voiceTest && choice.newTakes)) }
}

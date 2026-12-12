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
    @State private var cardHeight: CGFloat = 0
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
                // Two cards a row in the 1000 pt window, more when it is wider.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: Spacing.l, alignment: .top)], spacing: Spacing.l) {
                    ForEach(tunes) { TuneCard(dictation: dictation, tune: $0, tunes: tunes, height: cardHeight) }
                }.evenCards($cardHeight)
            }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $newTune) { NewTuneSheet(dictation: dictation, choice: $0) }
        .onAppear(perform: dictation.refreshTunes)
    }
}

/// A tune's language or mix and source, as its card and the sheet name them.
func tuneTitle(_ tune: TuneRecord) -> String {
    Language.name(tune.language, mix: tune.languages) + " · " + (tune.source == .dictations ? "Past dictations" : "Voice test")
}

/// One tune (spec › Tuning): what it is, how far it got, its recommendation in short and its state; the models it
/// compared and the recommendation's names are in its Results and its ⓘ. A finished one can be run again.
private struct TuneCard: View {
    @ObservedObject var dictation: Dictation
    let tune: TuneRecord
    /// Every tune, for Replaced and whether this one is the newest of its language or mix.
    let tunes: [TuneRecord]
    /// The tallest card's, so every card on the page is as tall.
    let height: CGFloat
    @State private var removing = false
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(tuneTitle(tune)).font(.cardTitle).lineLimit(2).accessibilityAddTraits(.isHeader)
            Text(day(tune.startedAt) + " · " + progress).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            if tune.finished {
                recommendation
                Text(state).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            }
            Spacer(minLength: Spacing.s)
            HStack(spacing: Spacing.s) {
                if tune.finished {
                    Spacer()
                    Button("Run again") { Navigate.to(.rerunTune(tune.id)) }.buttonStyle(FennecButtonStyle()).disabled(gone)
                    if offersUse { Button("Use these models…") { Navigate.to(.tuneResults(tune.id)) }.buttonStyle(FennecButtonStyle(.primary)) }
                } else {
                    Spacer()
                    Button("End") { if tune.compared >= VoiceRanking.minimum { Navigate.to(.endTune(tune.id)) } else { removing = true } }.buttonStyle(FennecButtonStyle())
                    Button("Continue") { Navigate.to(.continueTune(tune.id)) }.buttonStyle(FennecButtonStyle(.primary)).disabled(gone)
                    if gone { InfoButton("\(tune.language == Language.mixed ? "This mix" : Language.name(tune.language)) is no longer one of your languages. Add it again in Settings to continue.", label: "Why Continue is off") }
                }
            }
        }
        .padding(Spacing.l).evenCard(height).cardStyle()
        .accessibilityElement(children: .contain)
        .alert("Remove this tune?", isPresented: $removing) {
            Button("Remove", role: .destructive) { Navigate.to(.endTune(tune.id)) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Fewer than \(VoiceRanking.minimum) are compared. The answers stay as scores.") }
    }
    private var noun: String { tune.source == .dictations ? "dictations" : "phrases" }
    /// "Paused · 12 compared", or "23 dictations · settled".
    private var progress: String {
        guard tune.finished else { return "Paused · \(tune.compared) compared" }
        return "\(tune.compared) \(noun) · " + (tune.standing?.settled == true ? "settled" : "not settled")
    }
    /// Its language or mix is no longer the speaker's: Continue is off.
    private var gone: Bool {
        tune.language == Language.mixed ? tune.languages != dictation.languages : !dictation.languages.contains(tune.language)
    }
    /// "Add 2 · Remove 1", the names behind its ⓘ, or "Keep your current models".
    @ViewBuilder private var recommendation: some View {
        let added = tune.added, removed = tune.removed
        if added.isEmpty && removed.isEmpty {
            Text("Keep your current models").font(.system(size: 15))
        } else {
            HStack(spacing: Spacing.xs) {
                Text([added.isEmpty ? nil : "Add \(added.count)", removed.isEmpty ? nil : "Remove \(removed.count)"].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 15))
                InfoButton(label: "The models it recommends") {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        if !added.isEmpty { names("Add", added) }
                        if !removed.isEmpty { names("Remove", removed) }
                        if (added + removed).contains(where: unavailable) {
                            Text("A struck-through model is no longer in Fennec’s list, or your key can’t use it. It can’t be turned on.").foregroundStyle(Palette.secondaryLabel)
                        }
                    }
                }
            }
        }
    }
    private func names(_ verb: String, _ ids: [String]) -> Text {
        ids.enumerated().reduce(Text(verb + " ")) { text, item in
            let name = Text(dictation.name(item.element)).strikethrough(unavailable(item.element))
            return text + (item.offset == 0 ? name : Text(", ") + name)
        }
    }
    private func unavailable(_ id: String) -> Bool { !dictation.canRun(id) }
    /// Used or Not used, then Replaced once a newer tune of its language or mix has finished.
    private var state: String {
        (tune.usedAt.map { "Used on \(day($0))" } ?? "Not used") + (newer.isEmpty ? "" : " · Replaced")
    }
    /// The finished tunes of its language or mix started after it, newest first.
    private var newer: [TuneRecord] {
        tunes.filter { $0.finished && $0.language == tune.language && $0.languages == tune.languages && $0.startedAt > tune.startedAt }
    }
    /// The newest finished tune of its language or mix, still the speaker's, whose top 4 differs from the models in use now.
    private var offersUse: Bool {
        guard newer.isEmpty, !gone, let top = tune.standing?.top else { return false }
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
                    Text(Language.name(Language.mixed, mix: dictation.languages)).tag(Language.mixed)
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

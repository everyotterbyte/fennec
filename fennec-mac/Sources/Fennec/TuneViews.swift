import AppKit
import FennecKit
import SwiftUI

/// Tune's window (spec › Tune): Start, Models to compare, Comparing and Results.
struct TuneView: View {
    @ObservedObject var tune: Tune
    @ObservedObject var dictation: Dictation
    var body: some View {
        switch tune.screen {
        case .start where !tune.resumed && tune.again == nil && tune.usable.count < VoiceRanking.minimum: TuneFew(tune: tune)
        case .start: TuneStart(tune: tune, dictation: dictation)
        case .models: TuneModels(tune: tune)
        case .comparing: TuneComparing(tune: tune, dictation: dictation)
        case .results: TuneResults(tune: tune, dictation: dictation)
        }
    }
}

/// "Up to about $X" for what is left of a Tune of 50, with its ⓘ.
private func costLine(_ plan: Dictation.BatchPlan?, more: Bool, again: Bool = false) -> some View {
    HStack(spacing: Spacing.s) {
        Text("Up to about ") + Text(dollars(plan?.durationCost ?? 0)).bold().monospacedDigit() + Text("\(more ? " more" : "") · sent through OpenRouter")
        InfoButton(label: "About the cost") {
            if again {
                Text("Every model is paid for again on each dictation. Models priced by the token can add a little.")
            } else {
                Text("The most a Tune of \(Tune.maximum) dictations could cost. Most stop much sooner.")
                Text("A model isn’t paid for again on a dictation it has already heard. Models priced by the token can add a little.")
            }
            Text("Your audio goes through OpenRouter to each model’s lab.")
        }
    }.font(.system(size: 15))
}

// MARK: Start

private struct TuneStart: View {
    @ObservedObject var tune: Tune
    @ObservedObject var dictation: Dictation
    var body: some View {
        let resumed = tune.resumed, again = tune.again != nil, ok = KeyStatus.works(dictation.key), count = tune.chosen.count
        WizardWindow(steps: Tune.steps, current: 0, title: resumed ? "Continue tuning" : again ? "Run the tune again" : "Tune your models",
                     aside: resumed ? "\(tune.compared.count) compared" : again ? "\(tune.total) dictations" : nil,
                     back: "Cancel", onBack: tune.close,
                     primary: ok ? (resumed ? "Continue" : "Start") : KeyStatus.fixTitle(dictation.key),
                     primaryDisabled: dictation.key == nil || ok && count == 0,
                     extra: resumed || again ? nil : AnyView(keyButton("Choose the models to compare…", "⌘K", shortcut: KeyboardShortcut("k", modifiers: .command)) { tune.screen = .models }),
                     ruby: true, onPrimary: next) {
            VStack(alignment: .leading, spacing: 0) {
                if resumed {
                    RankingSoFar(enough: RecordedEnough(standing: tune.standing, label: "Compared enough?", noun: "dictations"), names: tune.standing.top.map(tune.dictation.name), topHelp: Tune.topHelp)
                } else if again { againPoints } else { points }
                Group {
                    if ok { costLine(tune.estimate, more: resumed, again: again) } else { KeyStatus(key: dictation.key) }
                }.frame(minHeight: 44, alignment: .topLeading)
                if !resumed, !again, count < tune.models.count { Text("Comparing \(count) models").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel) }
            }
        }.onAppear(perform: tune.load)
    }
    private var points: some View {
        VStack(alignment: .leading, spacing: 20) {
            WizardPoint(number: 1, text: "Fennec sends your past dictations to the cloud speech models, newest first")
            WizardPoint(number: 2, text: "The models get ranked against the text you corrected")
            HStack(alignment: .top, spacing: Spacing.s) {
                WizardPoint(number: 3, text: "It stops by itself once your best models are clear")
                InfoButton(label: "About tuning", help: true) {
                    Text("Most Tunes stop after 15 to 25 dictations, and none goes past \(Tune.maximum).")
                    Text("You can keep dictating while it runs: it waits while you do.")
                    Text("Pause, or close the window, and Fennec keeps every answer.")
                }.padding(.top, 4)
            }
        }.padding(.top, Spacing.s).padding(.bottom, Spacing.xl)
    }
    /// Run again: the same dictations and models, every model asked again.
    private var againPoints: some View {
        VStack(alignment: .leading, spacing: 20) {
            WizardPoint(number: 1, text: "Fennec sends the same dictations to the same models again")
            WizardPoint(number: 2, text: "Every model is asked again, and ranked only on its new answers")
            WizardPoint(number: 3, text: "It goes through every one of them")
        }.padding(.top, Spacing.s).padding(.bottom, Spacing.xl)
    }
    private func next() { if KeyStatus.works(dictation.key) { tune.start() } else { KeyStatus.fix(dictation) } }
}

/// Setup's status lines for the key, with the fix as the default button: Tune's Start and the voice test in another language.
struct KeyStatus: View {
    let key: OpenRouterKey.Status?
    /// No key is saved: Add a key… is the fix.
    var missing = false
    var body: some View {
        switch key {
        case _ where missing: StatusLine(kind: .failed, text: "Add your OpenRouter key first.")
        case nil: HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Checking with OpenRouter…").font(.system(size: 15)) }.accessibilityElement(children: .combine)
        case .rejected: StatusLine(kind: .failed, text: "OpenRouter didn’t accept this key.")
        case .noCredit: StatusLine(kind: .warning, text: "This key has no credit. Add some on OpenRouter, then check again.")
        case .noSpeech: StatusLine(kind: .failed, text: "This key can’t use any speech models. Allow some for this key on OpenRouter, then check again.")
        case .noCombiner: StatusLine(kind: .failed, text: "This key can’t use Luna or Haiku. Allow one of them for this key on OpenRouter, then check again.")
        default: StatusLine(kind: .warning, text: "Can’t reach OpenRouter. Check your connection, then check again.")
        }
    }
    /// The key can send speech: it works, or only Luna and Haiku are out of its reach.
    static func works(_ key: OpenRouterKey.Status?) -> Bool { if case .works = key { return true }; return key == .noCombiner }
    /// The fix's title, the default button's.
    static func fixTitle(_ key: OpenRouterKey.Status?, missing: Bool = false) -> String { missing ? "Add a key…" : key == .rejected ? "Replace the key…" : "Check again" }
    /// The fix: Settings' keys to add or replace the key, or its check again.
    @MainActor static func fix(_ dictation: Dictation) { if dictation.noKey || dictation.key == .rejected { Navigate.to(.keys) } else { dictation.checkKey() } }
}

/// Fewer than 10 usable dictations.
private struct TuneFew: View {
    @ObservedObject var tune: Tune
    var body: some View {
        let have = tune.usable.count
        WizardWindow(steps: Tune.steps, current: 0, title: "Dictate a little more first", back: nil, primary: "Done", ruby: true, onPrimary: tune.close) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                HStack {
                    Text("Dictations to compare on").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                    Spacer()
                    InfoButton(label: "About the dictations Tune uses", help: true) {
                        Text("Tune needs \(VoiceRanking.minimum) dictations you pasted or copied and corrected.")
                        Text("Dictations that are Left out or To check don’t count, and neither does training speech.")
                        Text("Home suggests Tune from \(Suggestions.tuneDictations) dictations.")
                    }
                }
                Text("\(have) of \(VoiceRanking.minimum)").font(.system(size: 22, weight: .bold)).monospacedDigit().accessibilityHidden(true)
                Meter(label: "Dictations to compare on", text: "\(have) of \(VoiceRanking.minimum) dictations", value: Double(have) / Double(VoiceRanking.minimum)).padding(.top, Spacing.s)
            }
            .padding(Spacing.l)
            .cardStyle()
            .padding(.top, Spacing.s)
        }.onExitCommand(perform: tune.close)
    }
}

// MARK: Models to compare

private struct TuneModels: View {
    @ObservedObject var tune: Tune
    @State private var chosen = Set<String>()
    var body: some View {
        let models = tune.models
        ModelPicker(steps: Tune.steps, current: 0, title: "Models to compare", models: models, inUse: tune.inUse, chosen: $chosen,
                    aside: "Up to about " + dollars(tune.plan(chosen)?.durationCost ?? 0),
                    primary: "Done", back: { tune.screen = .start },
                    done: { tune.unticked = Set(models.map(\.id)).subtracting(chosen); tune.screen = .start })
        .onAppear { chosen = Set(tune.chosen) }
    }
}

// MARK: Comparing

private struct TuneComparing: View {
    @ObservedObject var tune: Tune
    @ObservedObject var dictation: Dictation
    var body: some View {
        let standing = tune.standing, count = standing.phrases, canStop = count >= VoiceRanking.minimum, trouble = tune.trouble
        let enough = Button(action: tune.enough) {
            HStack(spacing: Spacing.s) { if tune.settled { Glyph(kind: .done) }; KeyLabel(title: "That’s enough", key: "⌘↩") }
        }.buttonStyle(FennecButtonStyle()).keyboardShortcut(.return, modifiers: .command).disabled(!canStop)
        WizardWindow(steps: Tune.steps, current: 0, title: "Comparing", aside: "\(count) compared · " + (tune.total < Tune.maximum ? "\(tune.total) in all" : "\(Tune.maximum) at most"),
                     back: "Pause", backKey: "b", onBack: tune.pause,
                     primary: trouble == nil ? "That’s enough" : trouble == .rejected ? "Replace the key…" : "Try again",
                     primaryDisabled: trouble == nil && !canStop, primaryStyle: trouble == nil ? .secondary : .primary,
                     primaryShortcut: trouble == nil ? KeyboardShortcut(.return, modifiers: .command) : .defaultAction,
                     primaryGlyph: trouble == nil && tune.settled ? .done : nil, extra: trouble == nil ? nil : AnyView(enough), onPrimary: primary) {
            HStack(alignment: .top, spacing: Spacing.xl) {
                VStack(alignment: .leading, spacing: 0) {
                    card
                    HStack(spacing: Spacing.m) {
                        RubyPortrait(seated: true, state: tune.stopped == nil ? .waiting : .listening).frame(width: 72, height: 72).accessibilityHidden(true)
                        state
                    }.frame(height: 72).padding(.top, Spacing.l)
                    // The dictations out, a pill each, as the voice test's phrases; its height is kept.
                    ScoringQueue(queue: tune.ranking.queue, noun: "dictation").frame(height: 18, alignment: .leading).padding(.top, Spacing.m)
                    // Try again on ⌘R too, while it is the default button.
                    if trouble != nil, trouble != .rejected { Button("Try again", action: tune.tryAgain).keyboardShortcut("r", modifiers: .command).hidden().frame(width: 0, height: 0) }
                    Spacer()
                }.frame(maxWidth: .infinity)
                RankingPanel(ranking: tune.ranking, dictation: dictation, enough: "Compared enough?", enoughHelp: Tune.enoughHelp, noun: "dictation", count: tune.compared.count,
                             trouble: gaveUp, spent: tune.spent, retry: tune.tryAgain, topHelp: Tune.topHelp).frame(width: 408)
            }
        }
        .onChange(of: standing.phrases) { _, phrases in
            guard phrases > 0, tune.stopped == nil else { return }
            say("Dictation \(phrases) scored by every model. Top 4: \(ListFormatter.localizedString(byJoining: standing.top.map(dictation.name))). Compared enough? \(standing.word).")
        }
        .onChange(of: tune.stopped) { _, stopped in if let stopped { say("\(stopped.line). Opening the results.") } }
        .onChange(of: tune.trouble) { _, trouble in if trouble != nil, let text = troubleText { say(text + " Tune waits.") } }
        .onChange(of: gaveUp) { _, text in if let text { say(text) } }
    }
    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }
    private var gaveUp: String? {
        tune.gaveUp.map { "\(ListFormatter.localizedString(byJoining: $0.models.map(dictation.name))) didn’t answer dictation \($0.number)." }
    }
    private var troubleText: String? {
        switch tune.trouble {
        case .rejected: "OpenRouter didn’t accept this key."
        case .noCredit: "This key has no credit. Add some on OpenRouter, then try again."
        case nil: nil
        default: "Can’t reach OpenRouter. Check your connection, then try again."
        }
    }
    private func primary() {
        switch tune.trouble {
        case nil: tune.enough()
        case .rejected: Navigate.to(.keys)
        default: tune.tryAgain()
        }
    }
    /// The dictation being compared: its date, time and app above its corrected text.
    @ViewBuilder private var card: some View {
        if let take = tune.compared.last {
            let when = (ISO8601DateFormatter().date(from: take.createdAt) ?? Date()).formatted(date: .abbreviated, time: .shortened)
            let heading = "Dictation \(tune.compared.count) · \(when) · \(take.targetName)"
            PhraseCard(category: heading, phrase: take.finalText ?? "", height: 216, label: heading)
        } else {
            PhraseCard(phrase: "", height: 216, label: "No dictation yet")
        }
    }
    @ViewBuilder private var state: some View {
        if let stopped = tune.stopped {
            HStack(spacing: Spacing.s) { Glyph(kind: .done); Text(stopped.line).font(.system(size: 15, weight: .semibold)) }.accessibilityElement(children: .combine)
        } else if let text = troubleText {
            StatusLine(kind: tune.trouble == .rejected ? .failed : .warning, text: text)
        } else if tune.waiting {
            HStack(spacing: Spacing.s) { Glyph(kind: .waiting); Text("Waiting while you dictate").font(.system(size: 15, weight: .semibold)) }.accessibilityElement(children: .combine)
        } else if !tune.compared.isEmpty {
            HStack(spacing: Spacing.s) { Glyph(kind: .running); Text("Comparing your dictations").font(.system(size: 15, weight: .semibold)) }.accessibilityElement(children: .combine)
        }
    }
}

// MARK: Results

private struct TuneResults: View {
    @ObservedObject var tune: Tune
    @ObservedObject var dictation: Dictation
    @State private var message = ""
    var body: some View {
        let standing = tune.standing, n = standing.phrases, settled = tune.settled, top = Set(standing.top), inUse = tune.inUse
        let chosen = tune.selected.count, unchanged = tune.unchanged
        let count = (tune.stopped == .out ? "all " : "") + "\(n) dictations"
        WizardWindow(steps: Tune.steps, current: 1,
                     title: !settled ? "Your best models so far" : top == inUse ? "Keep your current models" : "Fennec found your models",
                     aside: settled ? count.prefix(1).uppercased() + count.dropFirst() : "Compared enough? \(standing.word) · \(count)",
                     back: "Compare more dictations", backDisabled: !tune.canCompareMore, onBack: tune.compareMore,
                     primary: unchanged ? "Done" : "Use these models", primaryDisabled: chosen == 0,
                     extra: unchanged ? nil : AnyView(keyButton("Not now", "Esc", shortcut: .cancelAction, action: tune.cancel)),
                     onPrimary: use) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                ResultsTable(standing: standing, dictation: dictation, selected: $tune.selected, inUse: inUse, topHelp: Tune.topHelp, failed: tune.gaveUp?.models ?? [])
                HStack(spacing: Spacing.s) {
                    (Text(chosen == 0 ? "Choose at least one model." : chosen == 1 ? "1 model chosen" : "\(chosen) models chosen").bold() + Text(chosen == 0 ? "" : " · " + change))
                        .font(.system(size: 15))
                    if !tune.canCompareMore {
                        InfoButton(label: "Why Compare more dictations is off") {
                            Text(tune.compared.count >= Tune.maximum ? "A Tune compares \(Tune.maximum) dictations at most. Dictate more, then tune again." : "Every usable dictation is compared. Dictate more, then tune again.")
                        }
                    }
                    Spacer()
                    if tune.selected != top {
                        keyButton("Choose the top 4", "⌘T", shortcut: KeyboardShortcut("t", modifiers: .command)) { tune.selected = top }
                    }
                }.frame(minHeight: 28).accessibilityElement(children: .contain)
                if let gaveUp = tune.gaveUp {
                    HStack(spacing: Spacing.s) {
                        StatusLine(kind: .failed, text: "\(ListFormatter.localizedString(byJoining: gaveUp.models.map(dictation.name))) didn’t answer dictation \(gaveUp.number).")
                        InfoButton("Counts as hearing nothing on dictation \(gaveUp.number) until it answers.")
                        Spacer()
                        keyButton("Try again", "⌘R", shortcut: KeyboardShortcut("r", modifiers: .command), action: tune.tryAgain)
                    }
                }
                if !message.isEmpty { StatusLine(kind: .warning, text: message) }
            }
        }
        // With no change, Esc is Done too.
        .onExitCommand { if unchanged { use() } }
    }
    private var change: String {
        // Counts only: the table above names them, ticked and In use.
        let inUse = tune.inUse
        guard !tune.unchanged else { return "No change · your current models stay" }
        let added = tune.selected.subtracting(inUse).count, removed = inUse.subtracting(tune.selected).count
        return [added == 0 ? nil : "\(added) added", removed == 0 ? nil : "\(removed) removed"].compactMap { $0 }.joined(separator: " · ")
    }
    private func use() {
        let off = tune.use()
        message = off.isEmpty ? "" : "Not turned on, because a working key is missing: \(ListFormatter.localizedString(byJoining: off))."
    }
}

// MARK: Results from a card

/// A finished tune's Results as it finished (spec › Tuning): its ranking, its top 4 ticked but for models that can't run,
/// and the Now column as the models are now. No Back; Use these models takes the recommendation, Not now changes nothing.
struct StoredResults: View {
    @ObservedObject var dictation: Dictation
    let tune: TuneRecord
    let close: () -> Void
    @State private var selected = Set<String>()
    @State private var message = ""
    var body: some View {
        let standing = tune.standing ?? .init(), inUse = Set(dictation.cloudInUse(tune.language)), chosen = selected.count, unavailable = unavailable
        let count = "\(tune.compared) \(tune.source == .dictations ? "dictations" : "phrases")"
        WizardWindow(steps: Tune.steps, current: 1, title: standing.settled ? "Fennec found your models" : "Your best models so far",
                     aside: tuneTitle(tune) + " · " + count, back: nil,
                     primary: tune.language == Language.english ? "Use these models" : tune.language == Language.mixed ? "Use these models when mixing" : "Use these models for \(Language.name(tune.language))",
                     primaryDisabled: chosen == 0,
                     extra: AnyView(keyButton("Not now", "Esc", shortcut: .cancelAction, action: close)), onPrimary: use) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                ResultsTable(standing: standing, dictation: dictation, selected: $selected, inUse: inUse, topHelp: Tune.topHelp, unavailable: unavailable, prices: tune.prices)
                Text(chosen == 0 ? "Choose at least one model." : chosen == 1 ? "1 model chosen" : "\(chosen) models chosen").font(.system(size: 15, weight: .semibold))
                if !message.isEmpty { StatusLine(kind: .warning, text: message) }
            }
        }
        .onAppear { selected = Set(standing.top).subtracting(unavailable) }
    }
    private var unavailable: Set<String> { Set((tune.standing?.order ?? []).filter { !dictation.canRun($0) }) }
    private func use() {
        let off = dictation.useCloud(selected.subtracting(unavailable), for: tune.language, mix: tune.languages)
        guard off.isEmpty else { message = "Not turned on, because a working key is missing: \(ListFormatter.localizedString(byJoining: off))."; return }
        try? dictation.store.useTune(tune.id); dictation.refreshTunes()
        close()
    }
}

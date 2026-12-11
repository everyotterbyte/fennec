import AppKit
import FennecKit
import SwiftUI

/// Home (spec › Home): is it working, what's next, and how a dictation is made right now.
struct HomeView: View {
    @ObservedObject var dictation: Dictation
    let open: (Navigate.Destination) -> Void
    /// The gallery's problems, which it can't make (a microphone not allowed).
    var shown: [Need]?
    @AppStorage(DefaultsKey.combining) private var combining = "openai"
    @State private var scores: [String: Score] = [:]
    @State private var phrases: Int?
    @State private var fixed: (fixed: Score, best: (model: String, score: Score)?)?
    /// What combining costs a minute of dictation, as Models shows it.
    @State private var combineCost: Double?
    @State private var tune: Dictation.BatchPlan?
    private var needs: [Need] { shown ?? Need.all(dictation, microphone: microphone.access) }
    /// Read again whenever Fennec becomes active, as after allowing the microphone in System Settings.
    @StateObject private var microphone = MicrophoneStatus()
    private var paused: Bool { needs.contains(.key) || needs.contains(.credit) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                head
                next
                Text("How your dictation is made").font(.cardTitle).accessibilityAddTraits(.isHeader)
                made
                loop
                HStack { Spacer(); Button("How Fennec works") { Navigate.to(.explainer) }.buttonStyle(.fennecLink).font(.meta) }
            }.padding(Spacing.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: load).onReceive(dictation.$history) { _ in load() }
        .onChange(of: dictation.models.enabled) { _, _ in load() }
        .onChange(of: combining) { _, _ in load() }
    }
    private var head: some View {
        HStack(spacing: Spacing.l) {
            RubyPortrait(seated: true, state: .waiting).frame(width: 72, height: 72).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(needs.first?.heading ?? "Fennec is ready").font(.windowTitle).accessibilityAddTraits(.isHeader)
                if needs.isEmpty { HStack(spacing: 6) { KeyCap(key: GlobalShortcut.label).controlSize(.large); Text("to dictate").font(.system(size: 15)) }.accessibilityElement(children: .combine) }
            }
        }
    }
    @ViewBuilder private var next: some View {
        if let need = needs.first {
            VStack(alignment: .leading, spacing: Spacing.s) {
                NextCard(kicker: nil, line: need.line, info: need == .microphone ? "Fennec listens only between your two presses of \(GlobalShortcut.label)." : nil, action: need.fix) { need.open() }
                if let second = needs.dropFirst().first {
                    HStack(spacing: Spacing.s) {
                        StatusLine(kind: .warning, text: second.line).font(.system(size: 13))
                        Button(second.fix) { second.open() }.buttonStyle(.fennecLink).font(.system(size: 13))
                    }.padding(.leading, 20)
                }
            }
        } else if let next = dictation.suggestions.next {
            switch next {
            case .dictate:
                NextCard(kicker: "Next", line: next.line(dictation.suggestions), info: "After \(Suggestions.tuneDictations) dictations Fennec can compare every model on your real speech, which tells more than the test set.",
                         progress: ProgressBar(label: "Dictations pasted", count: "\(dictation.suggestions.dictations) of \(Suggestions.tuneDictations)",
                                               value: Double(dictation.suggestions.dictations) / Double(Suggestions.tuneDictations)))
            default:
                NextCard(kicker: "Worth doing next", line: next.line(dictation.suggestions), info: info(next),
                         action: { switch next { case .tune: "Tune…"; case .train: "Train your own model"; case .download: "Download"; default: "Turn it on" } }(),
                         run: { next.run(dictation) }, notNow: { dictation.notNow() })
            }
        }
    }
    private func info(_ next: Suggestions.Next) -> String {
        let s = dictation.suggestions
        switch next {
        case .tune:
            let since = "You’ve pasted \(s.sinceTune) dictations since you last tuned."
            guard let tune, tune.count > 0 else { return since + " Fennec compares the cloud models on them." }
            return since + " Fennec sends them to the \(tune.modelCount) cloud models that haven’t heard them and compares. About \(tune.minutes) minute\(tune.minutes == 1 ? "" : "s") and \(dollars(tune.durationCost))\(tune.hasTokenPrices ? ", plus usage for token-priced models" : "")."
        case .train:
            return s.newest.map { "\(Int(s.minutes)) new minutes of speech for training since \($0.name), as many as it learned from. Train it on your Fennec server or with the command line." }
                ?? "\(Int(s.minutes)) minutes of speech for training: enough for a first model of your voice. Train it on your Fennec server or with the command line."
        case .turnOn: return "You imported it, but it isn’t one of the models that listen yet."
        case .download: return "Your server trained it in the session on Training. Download brings it into Fennec."
        case .dictate: return ""
        }
    }

    // MARK: How your dictation is made

    private var made: some View {
        let active = dictation.models.active, listening = paused ? active.filter { $0.isLocal } : active
        let llm = Combiner.models.first { $0.id == combining }?.name
        return HStack(alignment: .top, spacing: Spacing.s) {
            card(paused ? "\(listening.count) of \(active.count) models can listen" : "\(active.count) model\(active.count == 1 ? "" : "s") listen\(active.count == 1 ? "s" : "")",
                 info: phrases.map { "Words wrong on the same \($0) test phrases. The test set is the starting choice; your real dictations confirm it." }
                    ?? "Words wrong on the same \(scores.values.first?.count ?? 0) dictations\(dictation.models.own.keys.contains { dictation.models.enabled.contains($0) } ? ", none of them speech your own model learned from" : "").") {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ForEach(active) { model in
                        HStack {
                            Text(model.name).lineLimit(1)
                            if model.isOwn { YoursBadge() }
                            Spacer()
                            Text(paused && model.isCloud ? "Paused" : percent(scores[model.id]?.wer)).monospacedDigit().foregroundStyle(Palette.secondaryLabel)
                        }.font(.system(size: 13)).opacity(paused && model.isCloud ? 0.6 : 1)
                    }
                }
                Button("Models") { open(.models) }.buttonStyle(.fennecLink).font(.system(size: 13))
            }
            chevron
            card(llm.map { paused ? "\($0) can’t combine" : "\($0) combines" } ?? "Consensus combines", info: nil) {
                if let combineCost, llm != nil { Text("\(dollars(combineCost, places: 4)) a minute").font(.system(size: 13)).monospacedDigit().foregroundStyle(Palette.secondaryLabel) }
            }
            chevron
            card("You check, then paste", info: nil) {
                if let fixed, let wer = fixed.fixed.wer {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(percent(wer)).font(.bigFigure)
                        Text("of words fixed").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                        InfoButton("Words you had to fix in the last 30 days, over \(fixed.fixed.count) dictation\(fixed.fixed.count == 1 ? "" : "s").\(fixed.best.map { " The best single model alone on those \(fixed.fixed.count), \(dictation.name($0.model)): \(percent($0.score.wer))." } ?? "")")
                    }
                }
                Button("Dictations") { open(.dictations) }.buttonStyle(.fennecLink).font(.system(size: 13))
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
    private var chevron: some View { Image(systemName: "chevron.right").foregroundStyle(Palette.secondaryLabel).frame(maxHeight: .infinity).accessibilityHidden(true) }
    private func card(_ title: String, info: String?, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: 6) { Text(title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true); if let info { InfoButton(info) } }
                .accessibilityAddTraits(.isHeader)
            content()
            Spacer(minLength: 0)
        }.padding(Spacing.l).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .cardStyle()
            .accessibilityElement(children: .contain)
    }

    // MARK: The loop

    private var loop: some View {
        let s = dictation.suggestions
        return HStack(spacing: Spacing.xl) {
            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 22)).foregroundStyle(Palette.accent).accessibilityHidden(true)
            HStack(spacing: 6) {
                Text(s.newest == nil ? "A model of your voice" : "Your next model").font(.system(size: 15, weight: .semibold))
                InfoButton("Every dictation you paste starts as For training; you can change any of them. " + (s.newest.map {
                    "\($0.name) was trained on \(Int(s.learnedFrom)) minutes and doesn’t change by itself. At \(Int(s.target)) new minutes it is worth training again; Fennec will tell you."
                } ?? "At \(Int(Suggestions.trainMinutes)) minutes there is enough for a first model; Fennec will tell you. Training is a step you start."))
            }
            ProgressBar(label: s.newest.map { "New speech since \($0.name)" } ?? "Speech for training", count: s.minutesText, value: s.progress).frame(maxWidth: 320)
            Spacer()
            Button("Training") { open(.training) }.buttonStyle(.fennecLink).font(.system(size: 13))
        }.padding(Spacing.l).cardStyle()
    }

    private func load() {
        let store = dictation.store, active = dictation.models.active.map(\.id)
        let since = dictation.models.own.mapValues(\.created_at)
        scores = (try? store.scores(models: active, sets: [TestSet.dictationsID], since: since)) ?? [:]
        phrases = nil
        // A new install: the test set it recorded in Setup.
        if scores.values.allSatisfy({ $0.count == 0 }), let set = TestSet.newInstall((try? store.testSets()) ?? []) {
            scores = (try? store.scores(models: active, sets: [set.id])) ?? [:]
            phrases = scores.values.first?.count
        }
        fixed = try? store.wordsFixed()
        combineCost = try? store.combiningCost(method: combining)
        let cloud = Set(dictation.models.catalog.filter { $0.isCloud && dictation.models.isReady($0) }.map(\.id))
        tune = dictation.suggestions.next == .tune ? try? dictation.backfillPlan(set: TestSet.dictationsID, selected: cloud, retry: false) : nil
    }
}

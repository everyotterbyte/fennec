import AppKit
import Combine
import FennecKit
import SwiftUI

/// "Recorded enough?" (Tune's "Compared enough?") in one word above the bar, whose mark is at 10 scored takes.
struct RecordedEnough: View {
    static let setupHelp = ["Every phrase you keep makes the ranking firmer, and the bar grows.",
                            "You can stop at the mark, after \(VoiceRanking.minimum) phrases. When it says Yes, more phrases are unlikely to change your top 4.",
                            "The light bar behind a score shows where it could still land."]
    let standing: VoiceRanking.Standing
    var label = "Recorded enough?"
    var noun = "phrases"
    var help: [String]?
    var body: some View {
        let yes = standing.settled
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
            HStack(spacing: Spacing.s) {
                if yes { Glyph(kind: .done).scaleEffect(1.25) }
                Text(standing.word).font(.system(size: 22, weight: .bold))
                Spacer()
                if let help {
                    InfoButton(label: "About \(label.dropLast().lowercased())", help: true) { ForEach(help, id: \.self) { Text($0) } }
                }
            }.accessibilityHidden(true)
            Meter(label: label, text: standing.word + (yes ? ", your top 4 is settled." : standing.phrases < VoiceRanking.minimum ? ", \(standing.phrases) of \(VoiceRanking.minimum) \(noun) before you can stop." : "."),
                  value: standing.fill, goal: VoiceRanking.mark).padding(.top, Spacing.s)
        }
    }
}

/// Where the ranking stands, on an introduction coming back to it: how settled it is and the top 4 so far.
struct RankingSoFar: View {
    let enough: RecordedEnough
    let names: [String]
    var topHelp: [String]?
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            enough.padding(.bottom, Spacing.s)
            HStack(spacing: Spacing.xs) {
                Text("Your top 4 so far").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                if let topHelp { InfoButton(label: "About the top 4") { ForEach(topHelp, id: \.self) { Text($0) } } }
            }
            ForEach(Array(names.enumerated()), id: \.offset) { place, name in Text("\(place + 1). \(name)").font(.system(size: 15)) }
        }
        .padding(Spacing.l).frame(maxWidth: .infinity, alignment: .leading).cardStyle()
        .accessibilityElement(children: .contain).accessibilityLabel("Where the ranking stands")
        .padding(.top, Spacing.s).padding(.bottom, Spacing.xl)
    }
}

/// The live ranking: Recorded enough?, every speech model the key can use with the top 4 first, and the footer.
struct RankingPanel: View {
    static let topHelp = ["The top 4 are the models that heard the most words right, one from each lab: a model from a lab already in the top 4 makes way for the next best."]
    @ObservedObject var ranking: LiveRanking
    @ObservedObject var dictation: Dictation
    var enough = "Recorded enough?"
    var enoughHelp = RecordedEnough.setupHelp
    /// "phrase" or "dictation".
    let noun: String
    /// The newest take's number.
    let count: Int
    let trouble: String?
    let spent: Double
    let retry: () -> Void
    var topHelp = RankingPanel.topHelp
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let standing = ranking.standing, ranked = standing.phrases > 0
        VStack(alignment: .leading, spacing: 0) {
            RecordedEnough(standing: standing, label: enough, noun: noun + "s", help: enoughHelp).padding(.bottom, Spacing.l)
            Divider()
            HStack {
                Text("Speech model")
                Spacer()
                Text(ranked ? "Words heard right, \(Int(standing.floor))% to 100%" : "Words heard right").monospacedDigit()
            }.font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).padding(.leading, 36).padding(.trailing, Spacing.s).padding(.vertical, Spacing.s).accessibilityHidden(true)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(standing.order.enumerated()), id: \.element) { place, id in
                        let row = ScoreRow(ranking: ranking, name: dictation.name(id), id: id, place: place, standing: standing, noun: noun, count: count)
                        // With Reduce Motion a row that changes place is drawn afresh, so it fades in where it now is.
                        // Best on top: a rising row passes over the others and over the Top 4 line.
                        Group { if reduceMotion { row.id("\(id)-\(place)").transition(.opacity) } else { row } }.zIndex(Double(standing.order.count - place))
                        if ranked, place == standing.top.count - 1 {
                            HStack(spacing: Spacing.s) {
                                Rectangle().fill(Color(nsColor: .tertiaryLabelColor)).frame(height: 1)
                                Text("Top 4").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel)
                                InfoButton(label: "About the top 4") { ForEach(topHelp, id: \.self) { Text($0) } }
                                Rectangle().fill(Color(nsColor: .tertiaryLabelColor)).frame(height: 1)
                            }.frame(height: 22).padding(.horizontal, Spacing.s)
                        }
                    }
                }.animation(reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: 0.45), value: standing.order)
            }.accessibilityElement(children: .contain).accessibilityLabel("Speech models, best first")
            Divider()
            footer.frame(minHeight: 36, alignment: .topLeading).padding(.top, Spacing.s)
        }
        .padding(Spacing.l)
        .cardStyle()
        .accessibilityElement(children: .contain).accessibilityLabel("Live ranking")
    }
    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            if let trouble {
                HStack(alignment: .top, spacing: Spacing.s) {
                    Glyph(kind: ranking.unreachable && dictation.key != .rejected ? .warning : .failed)
                    Text(trouble).fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
                Spacer()
                keyButton("Try again", "⌘R", shortcut: KeyboardShortcut("r", modifiers: .command), action: retry)
            } else {
                Spacer()
                Text(dollars(spent) + " spent").foregroundStyle(Palette.secondaryLabel).monospacedDigit()
            }
        }.font(.system(size: 13))
    }
}

/// One model in the ranking: place, name, the score on the shared scale, the figure and a status glyph.
private struct ScoreRow: View {
    @ObservedObject var ranking: LiveRanking
    let name: String
    let id: String
    let place: Int
    let standing: VoiceRanking.Standing
    let noun: String
    let count: Int
    var body: some View {
        let row = standing.rows[id], ranked = standing.phrases > 0, top = ranked && standing.top.contains(id)
        let glyph = self.glyph
        HStack(spacing: Spacing.s) {
            Text(ranked ? "\(place + 1)" : "").font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).frame(width: 20, alignment: .trailing).monospacedDigit()
            // Long names wrap, so models that share a family's first words can be told apart.
            Text(name).font(.system(size: 15, weight: top ? .semibold : .regular)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            ScorePlot(value: ranked ? row?.score : nil, low: row?.low, high: row?.high, floor: standing.floor, accent: top, width: 72)
            Text(ranked ? row.map { scorePercent($0.score) } ?? "—" : "—").font(.system(size: 15)).monospacedDigit()
                .foregroundStyle(ranked ? AnyShapeStyle(.primary) : AnyShapeStyle(Palette.secondaryLabel)).frame(width: 56, alignment: .trailing)
            Group { if let glyph { Glyph(kind: glyph) } else { Color.clear } }.frame(width: 16, height: 16)
        }
        // New figures swap at once while the row moves, so old and new never show together.
        .contentTransition(.identity)
        .padding(.horizontal, Spacing.s).padding(.vertical, Spacing.xs).frame(minHeight: 28)
        // Opaque, so a row passing over another while the ranking reorders never overprints it.
        .background(top ? AnyShapeStyle(Palette.accentSoft) : AnyShapeStyle(Color(nsColor: .textBackgroundColor)), in: .rect(cornerRadius: Radius.row))
        .accessibilityElement(children: .ignore).accessibilityLabel(label(row: row, ranked: ranked, top: top, glyph: glyph))
    }
    private var glyph: Glyph.Kind? {
        if ranking.stalled.contains(id) { return .waiting }
        if ranking.running.contains(id) { return .running }
        if ranking.failed.contains(id) || ranking.timedOut.contains(id) { return .failed }
        guard let before = ranking.previousStanding?.order.firstIndex(of: id), ranking.previousStanding?.phrases ?? 0 > 0 else { return nil }
        return place < before ? .up : place > before ? .down : nil
    }
    private func label(row: VoiceRanking.Row?, ranked: Bool, top: Bool, glyph: Glyph.Kind?) -> String {
        var parts = [(ranked ? "\(place + 1). " : "") + name]
        if ranked, let row {
            parts.append(scorePercent(row.score) + " of words heard right")
            if let low = row.low, let high = row.high { parts.append("likely between \(Int(low.rounded()))% and \(Int(high.rounded()))%") }
        } else { parts.append("not scored yet") }
        if top { parts.append("in your top 4") }
        switch glyph {
        case .running: parts.append("transcribing \(noun) \(count)")
        case .failed: parts.append("did not answer \(noun) \(count)")
        case .waiting: parts.append("waiting for the connection")
        case .up: parts.append("moved up")
        case .down: parts.append("moved down")
        default: break
        }
        return parts.joined(separator: ", ")
    }
}

/// The models in the ranking's order with Use ticks, as Setup's and Tune's Results show them; Tune adds Now.
struct ResultsTable: View {
    let standing: VoiceRanking.Standing
    let dictation: Dictation
    @Binding var selected: Set<String>
    /// Tune: the models in use, for the Now column.
    var inUse: Set<String>?
    var topHelp = RankingPanel.topHelp
    /// Tune: models that didn't answer, with the glyph in their score cell.
    var failed: [String] = []
    /// A tune's stored Results: models no longer in the catalog or that the key can't use, struck through and never ticked,
    /// and the prices it showed.
    var unavailable: Set<String> = []
    var prices: [String: Double]?
    private static let widths: (use: CGFloat, lab: CGFloat, top: CGFloat, now: CGFloat, words: CGFloat, speed: CGFloat, price: CGFloat) = (28, 96, 76, 52, 200, 52, 72)
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(standing.order, id: \.self) { id in row(id); Divider() }
                }
            }
        }
        .cardStyle()
    }
    private var header: some View {
        let w = Self.widths
        return HStack(spacing: Spacing.s) {
            Text("Use").frame(width: w.use, alignment: .leading)
            Text("Speech model").frame(maxWidth: .infinity, alignment: .leading)
            Text("Lab").frame(width: w.lab, alignment: .leading)
            HStack(spacing: 2) { Text("Top 4"); InfoButton(label: "About the top 4") { ForEach(topHelp, id: \.self) { Text($0) } } }.frame(width: w.top, alignment: .leading)
            if inUse != nil { Text("Now").frame(width: w.now, alignment: .leading) }
            Text("Words heard right, \(Int(standing.floor))% to 100%").lineLimit(1).frame(width: w.words, alignment: .trailing)
            Text("Speed").frame(width: w.speed, alignment: .trailing)
            Text("Per minute").frame(width: w.price, alignment: .trailing)
        }.font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).padding(.horizontal, Spacing.m).frame(height: 32)
    }
    private func row(_ id: String) -> some View {
        let w = Self.widths, model = dictation.models.catalog.first { $0.id == id }, row = standing.rows[id], top = standing.top.contains(id)
        let name = dictation.name(id), used = inUse?.contains(id) == true, gone = unavailable.contains(id)
        return HStack(spacing: Spacing.s) {
            Toggle(name, isOn: Binding(get: { selected.contains(id) }, set: { if $0 { selected.insert(id) } else { selected.remove(id) } })).labelsHidden().toggleStyle(.checkbox).frame(width: w.use, alignment: .leading)
                .disabled(gone).accessibilityLabel("Use \(name)")
            Text(name).font(.system(size: 15, weight: top ? .semibold : .regular)).strikethrough(gone).lineLimit(2).help(name).frame(maxWidth: .infinity, alignment: .leading)
            Text(model?.labName ?? "").lineLimit(1).frame(width: w.lab, alignment: .leading)
            Group { if top { HStack(spacing: Spacing.xs) { Image(systemName: "star.fill").foregroundStyle(Palette.accent).accessibilityHidden(true); Text("Top 4") } } else { Text("") } }.frame(width: w.top, alignment: .leading)
            if inUse != nil { Text(used ? "In use" : "").frame(width: w.now, alignment: .leading) }
            HStack(spacing: Spacing.s) {
                if failed.contains(id) { Glyph(kind: .failed) }
                ScorePlot(value: row?.score, low: row?.low, high: row?.high, floor: standing.floor, accent: top)
                Text(row.map { scorePercent($0.score) } ?? "—").monospacedDigit().frame(width: 54, alignment: .trailing)
            }.frame(width: w.words, alignment: .trailing)
            Text(row?.median.map(seconds) ?? "—").monospacedDigit().frame(width: w.speed, alignment: .trailing)
            Text(perMinute(prices.map { $0[id] } ?? model?.pricePerMinute)).monospacedDigit().frame(width: w.price, alignment: .trailing)
        }
        .font(.system(size: 13)).padding(.horizontal, Spacing.m).padding(.vertical, Spacing.xs).frame(minHeight: 32)
        // A click anywhere on the row ticks it, not only on the checkbox.
        .contentShape(.rect).onTapGesture { if !gone, selected.remove(id) == nil { selected.insert(id) } }
        .accessibilityElement(children: .combine)
        .accessibilityValue([gone ? "can’t be turned on" : nil, top ? "in your top 4" : nil, used ? "in use now" : nil, failed.contains(id) ? "didn’t answer a dictation, counts as hearing nothing on it" : nil,
                             row.map { scorePercent($0.score) + " of words heard right" },
                             row?.low.flatMap { low in row?.high.map { "likely between \(Int(low.rounded()))% and \(Int($0.rounded()))%" } }].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Tune's Models to compare and Setup's Pick your models: every cloud speech model the key can use, the models in use
/// on top, ticked and fixed (Tune only, with the Now column), the rest in catalog order. The ticks are a draft until the
/// default button.
struct ModelPicker: View {
    let steps: [String]
    let current: Int
    let title: String
    let models: [Model]
    var inUse: Set<String>?
    @Binding var chosen: Set<String>
    var aside: String?
    let primary: String
    let back: () -> Void
    var message = ""
    let done: () -> Void
    private static let widths: (use: CGFloat, lab: CGFloat, now: CGFloat, price: CGFloat) = (60, 140, 72, 96)
    var body: some View {
        let all = chosen.count == models.count, w = Self.widths
        WizardWindow(steps: steps, current: current, title: title, aside: aside, onBack: back, primary: primary, primaryDisabled: chosen.isEmpty, onPrimary: done) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                VStack(spacing: 0) {
                    HStack(spacing: Spacing.s) {
                        Text(inUse == nil ? "Use" : "Compare").frame(width: w.use, alignment: .leading)
                        Text("Speech model").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Lab").frame(width: w.lab, alignment: .leading)
                        if inUse != nil {
                            HStack(spacing: 2) { Text("Now"); InfoButton("The models you use now are always compared.") }.frame(width: w.now, alignment: .leading)
                        }
                        Text("Per minute").frame(width: w.price, alignment: .trailing)
                    }.font(.system(size: 13)).foregroundStyle(Palette.secondaryLabel).padding(.horizontal, Spacing.m).frame(height: 32)
                    Divider()
                    ScrollView {
                        VStack(spacing: 0) { ForEach(models) { row($0); Divider() } }
                    }
                }
                .cardStyle()
                HStack {
                    Text(chosen.isEmpty ? "Choose at least one model." : all ? "Every model chosen" : chosen.count == 1 ? "1 model chosen" : "\(chosen.count) models chosen")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    if inUse != nil, !all {
                        keyButton("Choose every model", "⌘A", shortcut: KeyboardShortcut("a", modifiers: .command)) { chosen = Set(models.map(\.id)) }
                    }
                }.frame(minHeight: 28).accessibilityElement(children: .contain)
                if !message.isEmpty { StatusLine(kind: .warning, text: message) }
            }
        }
    }
    private func row(_ model: Model) -> some View {
        let w = Self.widths, fixed = inUse?.contains(model.id) == true
        return HStack(spacing: Spacing.s) {
            Toggle(model.name, isOn: Binding(get: { fixed || chosen.contains(model.id) }, set: { if $0 { chosen.insert(model.id) } else { chosen.remove(model.id) } }))
                .labelsHidden().toggleStyle(.checkbox).disabled(fixed).frame(width: w.use, alignment: .leading)
                .accessibilityLabel("\(inUse == nil ? "Use" : "Compare") \(model.name)")
            Text(model.name).font(.system(size: 15)).lineLimit(1).help(model.name).frame(maxWidth: .infinity, alignment: .leading)
            Text(model.labName).lineLimit(1).frame(width: w.lab, alignment: .leading)
            if inUse != nil { Text(fixed ? "In use" : "").frame(width: w.now, alignment: .leading) }
            Text(perMinute(model.pricePerMinute)).monospacedDigit().frame(width: w.price, alignment: .trailing)
        }
        .font(.system(size: 13)).padding(.horizontal, Spacing.m).frame(height: 32)
        // A click anywhere on the row ticks it, not only on the checkbox.
        .contentShape(.rect).onTapGesture { if !fixed, chosen.remove(model.id) == nil { chosen.insert(model.id) } }
        .accessibilityElement(children: .combine).accessibilityValue(fixed ? "in use, always compared" : "")
    }
}

/// A live ranking of speech models on takes, as Setup's voice test and Tune show it: scores, order and the bar move
/// only when a take has every model's answer, timeout or failure for good, so the comparison is always on the same
/// takes, which may complete out of order. A take some model couldn't reach OpenRouter for, or that every model timed
/// out on, waits for Try again.
@MainActor
final class LiveRanking: ObservableObject {
    /// A take not in the ranking yet, and the share of its models that answered, timed out or failed.
    struct Pending: Equatable, Identifiable { let id: String; let fill: Double }
    /// One standing per scored take, the newest last.
    @Published private(set) var standings = [VoiceRanking.Standing()]
    /// The newest take: the models still transcribing it, those that failed on it for good, and those that timed out.
    @Published private(set) var running = Set<String>()
    @Published private(set) var failed: [String] = []
    @Published private(set) var timedOut = Set<String>()
    /// The models whose request on a take couldn't reach OpenRouter: they wait for Try again.
    @Published private(set) var stalled = Set<String>()
    /// Takes not scored yet: still transcribing, or heard by no model.
    @Published private(set) var unscored = 0
    /// Takes not in the ranking yet, oldest first.
    @Published private(set) var queue: [Pending] = []
    private(set) var task: Task<Void, Never>?
    /// The takes `standings` were computed from, and the ones asked for last.
    private var ranked: [VoiceRanking.Phrase] = []
    private var requested: [VoiceRanking.Phrase]?
    /// Every take's fill and whether it is scored, and the takes the standings hold, so a pill stays until the ranking has its take.
    private var fills: [(id: String, scored: Bool, fill: Double)] = []
    private var rankedIDs = Set<String>()
    /// The takes the standings hold: every model answered, timed out or failed for good on them.
    var scored: Set<String> { rankedIDs }

    var standing: VoiceRanking.Standing { standings.last! }
    /// The standing before the newest scored take, for the up and down glyphs.
    var previousStanding: VoiceRanking.Standing? { standings.count > 1 ? standings[standings.count - 2] : nil }
    var unreachable: Bool { !stalled.isEmpty }
    /// The ranking is being computed.
    var pending: Bool { task != nil }

    /// Ranks `models` on `takes`, oldest first, never two versions of one model in the top 4; `ranked` runs once the new standings are in.
    func refresh(_ takes: [TestResults.Take], models catalog: [Model], ranked done: @escaping () -> Void = {}) {
        let models = catalog.map(\.id), families = Dictionary(uniqueKeysWithValues: catalog.compactMap { m in m.family.map { (m.id, $0) } }), ids = Set(models)
        let labs = Dictionary(uniqueKeysWithValues: catalog.compactMap { m in m.lab.map { (m.id, $0) } })
        // An answer counts once it is a transcript, a timeout or a failure for good; a network failure leaves the model
        // pending for Try again, and so does every model timing out, which is OpenRouter, not the models.
        var scored: [VoiceRanking.Phrase] = [], waiting = Set<String>()
        fills = []
        for take in takes {
            let answers = take.results.filter { ids.contains($0.key) }
            let held = answers.count == ids.count && answers.values.allSatisfy(\.timedOut) ? Set(answers.keys) : Set(answers.filter { $0.value.unreachable }.keys)
            waiting.formUnion(held)
            let fill = ids.isEmpty ? 0 : Double(answers.count) / Double(ids.count)
            guard !ids.isEmpty, answers.count == ids.count, held.isEmpty else { fills.append((take.id, false, fill)); continue }
            scored.append(.init(reference: take.reference, answers: answers.mapValues { .init(text: $0.text, latency: $0.latency) }))
            fills.append((take.id, true, 1))
        }
        let newest = takes.last?.results.filter { ids.contains($0.key) } ?? [:]
        // Published only on change, so the window isn't drawn again for nothing.
        let running = takes.isEmpty ? [] : ids.subtracting(newest.keys), timedOut = Set(newest.filter(\.value.timedOut).keys).subtracting(waiting)
        let failed = models.filter { newest[$0].map { $0.text == nil && !$0.unreachable && !$0.timedOut } ?? false }
        if running != self.running { self.running = running }
        if failed != self.failed { self.failed = failed }
        if timedOut != self.timedOut { self.timedOut = timedOut }
        if waiting != stalled { stalled = waiting }
        if takes.count - scored.count != unscored { unscored = takes.count - scored.count }
        updateQueue()
        guard scored != requested || standing.order.sorted() != models.sorted() else { return }
        requested = scored
        let earlier = standings, earlierPhrases = ranked, scoredIDs = Set(fills.filter(\.scored).map(\.id))
        task?.cancel()
        task = Task {
            let result = await Self.rank(scored, models: models, families: families, labs: labs, earlier: earlier, earlierPhrases: earlierPhrases)
            guard !Task.isCancelled else { return }
            standings = result; ranked = scored; rankedIDs = scoredIDs; task = nil
            updateQueue()
            done()
        }
    }
    private func updateQueue() {
        let new = fills.filter { !$0.scored || !rankedIDs.contains($0.id) }.map { Pending(id: $0.id, fill: $0.fill) }
        if new != queue { queue = new }
    }
    /// 400 resamples per take run off the main thread.
    @concurrent private nonisolated static func rank(_ phrases: [VoiceRanking.Phrase], models: [String], families: [String: String], labs: [String: String], earlier: [VoiceRanking.Standing], earlierPhrases: [VoiceRanking.Phrase]) async -> [VoiceRanking.Standing] {
        VoiceRanking.standings(phrases, models: models, families: families, labs: labs, earlier: earlier, earlierPhrases: earlierPhrases)
    }
}

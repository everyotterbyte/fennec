import AppKit
import Combine
import FennecKit

/// Tune (spec › Tune): chooses the cloud speech models by sending past dictations to them, newest first, and ranking
/// them against the corrected text, as Setup's voice test does with phrases. Each dictation goes to every chosen model
/// with no result on it, and the next is sent once all have answered; it stops when the top 4 settles, at 50, or when
/// the dictations run out. It is kept as a tune (spec › Tuning): what it compared as it goes, and its Results once it
/// finishes. One Tune lives as long as Fennec: closing its window keeps it where it was, and an unfinished tune goes on
/// after Fennec quits.
@MainActor
final class Tune: ObservableObject {
    enum Screen { case start, models, comparing, results }
    /// Why comparing stopped by itself.
    enum Stop {
        case settled, maximum, out
        var line: String { switch self { case .settled: "Your top 4 is settled"; case .maximum: "\(Tune.maximum) dictations compared"; case .out: "Every dictation compared" } }
    }
    static let steps = ["Compare", "Results"]
    nonisolated static let maximum = 50
    static let enoughHelp = ["Every dictation compared makes the ranking firmer, and the bar grows.",
                             "You can stop at the mark, after \(VoiceRanking.minimum) dictations. When it says Yes, more dictations are unlikely to change your top 4, and Tune stops by itself.",
                             "The light bar behind a score shows where it could still land."]
    static let topHelp = ["The top 4 are the models Fennec would pick. Nothing changes until you choose Use these models.",
                          "The models you use now start ahead: the text you corrected began as their guess, so a mistake you didn’t catch counts for them."]

    @Published var screen = Screen.start
    /// Models to compare left unticked; every other model the key can use is compared.
    @Published var unticked = Set<String>()
    /// The dictations sent, in the order sent.
    @Published private(set) var compared: [Recording] = []
    @Published private(set) var stopped: Stop?
    /// Offline, no credit or a rejected key: comparing waits for Try again or Replace the key….
    @Published private(set) var trouble: OpenRouterKey.Status?
    /// Models that failed for good on a dictation (its number): they count as hearing nothing on it until Try again.
    @Published private(set) var gaveUp: (models: [String], number: Int)?
    /// A dictation is recording: Tune waits.
    @Published private(set) var waiting = false
    @Published private(set) var spent = 0.0
    /// Results' ticks.
    @Published var selected = Set<String>()
    /// Usable dictations, and what the rest of a Tune of 50 could cost at most; read on Start.
    @Published private(set) var usable: [Recording] = []
    @Published private(set) var estimate: Dictation.BatchPlan?
    let ranking = LiveRanking()
    let dictation: Dictation
    /// Closes the window.
    var close: () -> Void = {}
    /// The models compared, fixed once the first dictation is sent.
    private(set) var running: [String]?
    /// The tune this is, from Start until Results closes.
    private(set) var tuneID: String?
    /// Compare more dictations started here: the top 4 has to settle again on new dictations.
    private(set) var from = 0
    private var task: Task<Void, Never>?
    private var retry = false
    private var observation: AnyCancellable?
    private let defaults: UserDefaults

    init(dictation: Dictation, defaults: UserDefaults = .standard) {
        self.dictation = dictation; self.defaults = defaults
        observation = ranking.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        load()
        if let tune = (try? dictation.store.tunes())?.first(where: { !$0.finished && $0.source == .dictations }) { resume(tune.id) }
    }
    /// An unfinished tune on past dictations carries on where it was, with its models and what it compared; another one
    /// running is paused first.
    func resume(_ id: String) {
        guard id != tuneID, let items = try? dictation.store.tuneItems(id), let tune = try? dictation.store.tune(id) else { return }
        reset()
        let byID = Dictionary(uniqueKeysWithValues: usable.map { ($0.id, $0) })
        tuneID = tune.id; running = tune.models; compared = items.compactMap { byID[$0] }; from = min(tune.from, compared.count)
        load()
    }
    /// New tune…: a fresh tune; an unfinished one stays paused on its card.
    func startNew() { reset() }
    /// End on its card: from 10 compared it finishes with the ranking so far, not used; before that it is removed.
    func end(_ id: String) async {
        if tuneID == id, screen == .comparing { pause() }
        resume(id)
        guard tuneID == id else { return }
        // The ranking of every dictation it compared; a newer refresh replaces an older one.
        while ranking.pending, tuneID == id { await ranking.task?.value }
        // Another tune started or continued meanwhile: this End no longer holds it.
        guard tuneID == id else { return }
        if standing.canStop { showResults() } else { try? dictation.store.removeTune(id); dictation.refreshTunes() }
        reset()
    }

    /// Every cloud speech model the key can use, the models in use first, then in catalog order.
    var models: [Model] {
        let speech = Setup.speechModels(dictation.models.catalog, defaults: defaults).filter { dictation.models.isReady($0) }, used = inUse
        return speech.filter { used.contains($0.id) } + speech.filter { !used.contains($0.id) }
    }
    var inUse: Set<String> { Set(dictation.models.active.filter { $0.isCloud }.map(\.id)) }
    /// The models a Tune compares: those in use always, and every other model not unticked.
    var chosen: [String] { running ?? models.map(\.id).filter { inUse.contains($0) || !unticked.contains($0) } }
    var resumed: Bool { !compared.isEmpty }
    /// The newest standing; the top 4 counts as settled again after Compare more only on two new dictations running.
    var standing: VoiceRanking.Standing { ranking.standing }
    var settled: Bool {
        let all = ranking.standings, n = all.count - 1
        guard n > 0, all[n].settled else { return false }
        guard from > 0, from <= n, all[from].settled else { return true }
        return n >= from + 2 && VoiceRanking.agrees(all[n], after: all[n - 1])
    }
    /// The dictations still to compare, newest first, up to 50 in all.
    var remaining: [Recording] {
        let sent = Set(compared.map(\.id))
        return Array(usable.filter { !sent.contains($0.id) }.prefix(max(0, Self.maximum - compared.count)))
    }
    /// How many a Tune can compare in all.
    var total: Int { min(Self.maximum, compared.count + remaining.count) }

    /// Reads the usable dictations and the estimate again.
    func load() {
        usable = (try? dictation.store.testRecordings(sets: [TestSet.dictationsID])) ?? []
        estimate = plan(Set(chosen))
        refresh()
    }
    /// What comparing the rest of a Tune of 50 on `selected` could cost at most.
    func plan(_ selected: Set<String>) -> Dictation.BatchPlan? { try? dictation.backfillPlan(remaining, selected: selected, retry: false) }
    private func refresh() {
        let names = Set(chosen)
        ranking.refresh((try? dictation.store.testResults(compared)) ?? [], models: models.filter { names.contains($0.id) })
    }

    // MARK: Comparing

    /// Start or Continue: sends nothing until pressed.
    func start() {
        if running == nil { running = chosen }
        if tuneID == nil, let models = running { tuneID = try? dictation.store.createTune(language: Language.english, source: .dictations, models: models); dictation.refreshTunes() }
        screen = .comparing; stopped = nil; trouble = nil
        task?.cancel()
        task = Task { await compare() }
    }
    private func compare() async {
        guard let models = running else { return }
        while !Task.isCancelled {
            waiting = dictation.phase != .idle || dictation.backfilling
            if waiting { try? await Task.sleep(for: .milliseconds(500)); continue }
            // A model the key can no longer use: the key's trouble.
            guard let plan = await send(models) else { trouble = dictation.keyProblem ?? .rejected; return }
            guard !Task.isCancelled else { return }
            if ranking.unreachable {
                trouble = dictation.keyProblem ?? .offline
                return
            }
            guard standing.phrases == compared.count else {
                // Nothing left to send and still unscored: its audio couldn't be prepared, so it is left out.
                if plan.count == 0, let last = compared.popLast() { usable.removeAll { $0.id == last.id } }
                continue
            }
            if !ranking.failed.isEmpty { gaveUp = (ranking.failed, compared.count) }
            // Every chosen model has answered every dictation sent: the newest counts as compared.
            if let tuneID, let last = compared.last { try? dictation.store.addTuneItem(tuneID, recording: last.id); dictation.refreshTunes() }
            let stop: Stop? = compared.count > from && settled ? .settled : compared.count >= Self.maximum ? .maximum : remaining.isEmpty ? .out : nil
            if let stop {
                stopped = stop
                // The settled ranking stays a moment, then Results opens.
                try? await Task.sleep(for: .seconds(1.6))
                if !Task.isCancelled { showResults() }
                return
            }
            compared.append(remaining[0])
            refresh()
        }
    }
    /// That's enough, from 10 compared: Results, with the answers so far.
    func enough() {
        guard standing.phrases >= VoiceRanking.minimum else { return }
        halt(); showResults()
    }
    /// Pause, or closing the window: every answer is kept, and Start says Continue tuning.
    func pause() { halt(); screen = .start; load() }
    /// Try again: the models that couldn't reach OpenRouter, or that failed for good, are asked again.
    func tryAgain() {
        retry = true; gaveUp = nil
        // While answers are being sent, the comparison asks again once they are in; restarting it would cancel them.
        guard !dictation.backfilling else { return }
        if screen == .comparing { start() } else {
            Task {
                guard let models = running, let plan = await send(models), plan.count > 0 else { return }
                if !ranking.failed.isEmpty { gaveUp = (ranking.failed, compared.count) }
            }
        }
    }
    /// Sends the compared dictations to `models` where an answer is missing, and ranks them again once in; nil when the
    /// key can no longer use one of them.
    private func send(_ models: [String]) async -> Dictation.BatchPlan? {
        guard let plan = try? dictation.backfillPlan(compared, selected: Set(models), retry: retry) else { return nil }
        if plan.count > 0 { retry = false; spent += await dictation.backfill(plan) }
        refresh(); await ranking.task?.value
        return plan
    }
    private func halt() {
        if task != nil, dictation.backfilling { dictation.cancelBackfill() }
        task?.cancel(); task = nil; waiting = false
    }

    // MARK: Results

    /// Results: the tune finishes, with its Results and the models in use stored for its card.
    func showResults() {
        task = nil
        selected = settled ? Set(standing.top) : inUse.intersection(chosen)
        screen = .results
        var stored = standing; stored.settled = settled
        if let tuneID { try? dictation.store.finishTune(tuneID, standing: stored, inUse: Array(inUse).sorted(), prices: dictation.prices(stored.order)) }
        dictation.refreshTunes()
    }
    var unchanged: Bool { selected == inUse }
    /// Use these models turns on exactly the ticked cloud models and records the tune as used; Done keeps them.
    func use() -> [String] {
        let changed = !unchanged, off = changed ? dictation.models.useCloud(selected) : []
        guard off.isEmpty else { return off }
        if changed, let tuneID { try? dictation.store.useTune(tuneID); dictation.refreshTunes() }
        reset(); close()
        return []
    }
    /// Not now: Tune closes and nothing changes; the recommendation waits on its card.
    func cancel() { reset(); close() }
    /// Compare more dictations: Continue tuning, the cost first, unfinishing the same tune.
    func compareMore() {
        if let tuneID { try? dictation.store.unfinishTune(tuneID, from: compared.count); dictation.refreshTunes() }
        from = compared.count; stopped = nil; screen = .start; load()
    }
    /// Compare more is off once every usable dictation, or 50, is compared.
    var canCompareMore: Bool { !remaining.isEmpty }
    private func reset() {
        halt()
        compared = []; running = nil; tuneID = nil; from = 0; stopped = nil; trouble = nil; gaveUp = nil; spent = 0; screen = .start
        load()
    }
}

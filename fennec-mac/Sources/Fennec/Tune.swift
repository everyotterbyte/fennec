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
    /// Run again: the dictations the tune it runs again compared, in that order, and the newest answer when it started.
    /// Every model is asked again on each, and it goes through all of them rather than stopping once settled.
    private(set) var again: (dictations: [String], after: Int64?)?
    private var after: Int64? { again?.after }
    private var task: Task<Void, Never>?
    private var retry = false
    /// How many dictations are out at once: a pill each.
    static let out = 5
    /// The dictations whose requests are out; meanwhile Dictations deletes nothing and held-out comparisons wait.
    private var sending = Set<String>() { didSet { dictation.backfilling = !sending.isEmpty } }
    /// New requests may still go; Pause, a stop or OpenRouter ending a batch turns it off.
    private var accepting = false
    /// OpenRouter or the connection ended a batch.
    private var halted = false
    /// The dictations recorded as compared on the tune's card.
    private var recorded = Set<String>()
    /// Models that didn't answer a compared dictation, and the newest one they missed; Try again asks them again.
    private var failures: (models: [String], number: Int)?
    /// Each comparison's number: a request still in line from an earlier one isn't sent.
    private var run = 0
    /// Wakes the comparison when a dictation's batch is done.
    private var wake: AsyncStream<Void>.Continuation?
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
        tuneID = tune.id; running = tune.models; compared = items.compactMap { byID[$0] }; from = min(tune.from, compared.count); recorded = Set(items)
        if let original = tune.rerunOf { again = ((try? dictation.store.tuneItems(original)) ?? [], tune.answersAfter) }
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
    /// The dictations still to compare, newest first, up to 50 in all; run again, the ones its tune compared, in order.
    var remaining: [Recording] {
        let sent = Set(compared.map(\.id))
        if let again {
            let byID = Dictionary(uniqueKeysWithValues: usable.map { ($0.id, $0) })
            return again.dictations.filter { !sent.contains($0) }.compactMap { byID[$0] }
        }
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
    func plan(_ selected: Set<String>) -> Dictation.BatchPlan? { try? dictation.backfillPlan(remaining, selected: selected, retry: false, after: after) }
    private func refresh() {
        let names = Set(chosen), results = (try? dictation.store.testResults(compared, after: after)) ?? []
        ranking.refresh(results, models: models.filter { names.contains($0.id) })
        // Models that failed for good or timed out on a dictation every model has answered, and the newest such dictation.
        var failed: [String] = [], number = 0
        for (n, take) in results.enumerated() where names.allSatisfy({ take.results[$0] != nil }) {
            let missed = chosen.filter { take.results[$0]?.text == nil && take.results[$0]?.unreachable == false }
            if !missed.isEmpty { failed += missed.filter { !failed.contains($0) }; number = n + 1 }
        }
        failures = failed.isEmpty ? nil : (failed, number)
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
    /// Up to five dictations are out at once, each its own batch through the app's OpenRouter limit, so a slow model
    /// holds up only its own dictation; each is a pill until every chosen model has answered it, and the next goes out.
    /// Without `more` (Try again on Results), only the compared dictations are asked again, and nothing stops.
    private func compare(more: Bool = true) async {
        guard let models = running else { return }
        let (events, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.wake = wake; accepting = true; halted = false; run += 1
        // What is compared already is ranked first, so only dictations not yet scored count as out.
        refresh(); await ranking.task?.value
        var done = events.makeAsyncIterator(), idle = false
        while !Task.isCancelled {
            // Nothing new went out last time: a dictation's batch finishing is waited for.
            if idle, !sending.isEmpty { guard await done.next() != nil, !Task.isCancelled else { return } }
            waiting = dictation.phase != .idle
            if waiting { idle = false; try? await Task.sleep(for: .milliseconds(500)); continue }
            // A model the key can no longer use: the key's trouble.
            guard let moved = send(models, more: more) else { trouble = dictation.keyProblem ?? .rejected; return halt() }
            // A dictation every model had answered before is ranked at once.
            idle = !moved && !sending.isEmpty
            refresh(); await ranking.task?.value
            guard !Task.isCancelled else { return }
            if halted || ranking.unreachable { trouble = dictation.keyProblem ?? .offline; return halt() }
            gaveUp = failures
            recordScored()
            guard more else { if sending.isEmpty { return } else { continue } }
            if again == nil, standing.phrases > from, settled { stopped = .settled; break }
            if sending.isEmpty, standing.phrases == compared.count, compared.count >= Self.maximum || remaining.isEmpty {
                stopped = compared.count >= Self.maximum ? .maximum : .out
                break
            }
        }
        // Nothing more is sent; the requests already out finish and are kept, and the dictations they are for go back
        // in line.
        accepting = false; keepScored()
        guard stopped != nil, !Task.isCancelled else { return }
        // The settled ranking stays a moment, then Results opens.
        try? await Task.sleep(for: .seconds(1.6))
        if !Task.isCancelled { showResults() }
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
        if screen == .comparing { return start() }
        task?.cancel()
        task = Task { await compare(more: false) }
    }
    /// Sends each compared dictation to the models with no answer on it (with `retry`, also those that failed), then,
    /// with `more`, the next dictations while fewer than five are out. Whether a dictation was added or sent; nil when
    /// the key can no longer use a model.
    private func send(_ models: [String], more: Bool) -> Bool? {
        let before = compared.count, out = compared.filter { !ranking.scored.contains($0.id) }.count
        if more { compared += remaining.prefix(max(0, Self.out - out)) }
        let unsent = compared.filter { !sending.contains($0.id) && (retry || !ranking.scored.contains($0.id)) }
        guard let plan = try? dictation.backfillPlan(unsent, selected: Set(models), retry: retry, after: after) else { return nil }
        retry = false
        if !plan.jobs.isEmpty { dictation.askKeyAgain() }
        let mine = run
        for job in plan.jobs {
            sending.insert(job.take.id)
            Task {
                defer { sending.remove(job.take.id); wake?.yield() }
                guard let input = try? await dictation.prepare(job.take) else {
                    // Its audio couldn't be prepared: it is left out.
                    compared.removeAll { $0.id == job.take.id }; usable.removeAll { $0.id == job.take.id }
                    return
                }
                // Each answer fills its pill; the comparison goes on once the dictation's batch is done.
                // A request still in line goes only for this run, and not while a dictation records.
                let ended = try? await dictation.transcribe(job.models, input: input, language: Language.english,
                                                            wanted: { @MainActor [self] _ in accepting && run == mine && dictation.phase == .idle },
                                                            each: { transcript, _ in spent += transcript.cost; refresh() })
                if ended == true, run == mine { halted = true; accepting = false }
            }
        }
        return compared.count > before || !plan.jobs.isEmpty
    }
    private func halt() {
        accepting = false; keepScored()
        task?.cancel(); task = nil; waiting = false
    }
    /// Every chosen model has answered it: a dictation counts as compared, for its card, in the order sent, so Continue
    /// and Run again keep that order.
    private func recordScored() {
        guard let tuneID else { return }
        let new = compared.prefix { ranking.scored.contains($0.id) }.filter { !recorded.contains($0.id) }
        guard !new.isEmpty else { return }
        for take in new { try? dictation.store.addTuneItem(tuneID, recording: take.id); recorded.insert(take.id) }
        dictation.refreshTunes()
    }
    /// Compared are the dictations every chosen model has answered; the ones still out go back in line.
    private func keepScored() { compared.removeAll { !ranking.scored.contains($0.id) }; recordScored(); refresh() }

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
        compared = []; running = nil; tuneID = nil; from = 0; again = nil; recorded = []; stopped = nil; trouble = nil; gaveUp = nil; spent = 0; screen = .start
        load()
    }
}

import AppKit
import AVFoundation
import ApplicationServices
import Combine
import FennecKit

@MainActor
final class Dictation: ObservableObject {
    enum Phase { case idle, starting, listening, transcribing, combining, review, error, copied }
    /// Problems the panel names (spec › Dictation panel); any other failure shows its message.
    enum Problem: Equatable { case microphone, offline, keyRejected, noCredit }
    /// A model's progress: Waiting, Running, Done or Failed, with its latency or a short reason, and the full error.
    struct Chip: Identifiable { let model: Model; var status: String; var value = ""; var detail = ""; var id: String { model.id } }
    @Published var phase = Phase.idle { didSet { if phase == .idle, oldValue != .idle { idleSince = Date() } } }
    /// When the last dictation or batch ended; background work on this Mac starts only after `quiet` seconds of it.
    private(set) var idleSince = Date()
    var quiet = 5.0
    @Published var text = "" { didSet { if text != oldValue { replacedRange = nil; highlighted = nil; relocate() } } }
    @Published var message = ""
    @Published var levels = [Double](repeating: -60, count: 129)
    @Published var elapsed = 0.0
    @Published var history: [Recording] = []
    @Published var historicalNames: [String: String] = [:]
    var recoveredCount: Int { history.count { $0.toCheck == .recovered } }
    /// The OpenRouter key as its last check or dictation found it: nil before either; `.rejected` and `.noCredit` are problems.
    @Published var key: OpenRouterKey.Status?
    @Published private(set) var suggestions = Suggestions(recordings: [])
    /// Every tune (spec › Tuning), the unfinished first, then newest first.
    @Published private(set) var tunes: [TuneRecord] = []
    /// When Fennec server deletes a session with fixes or models not yet in Fennec, from a day before (Train sets it).
    @Published var serverExpiring: Date?
    /// The active session on Fennec server, for Home's suggestions (Train sets it).
    @Published var serverSession = Suggestions.Session() { didSet { if serverSession != oldValue { updateSuggestions() } } }
    var busy: Bool { !inFlight.isEmpty }
    /// A batch of past dictations, or Tune's requests, is out.
    @Published var backfilling = false { didSet { if oldValue, !backfilling { idleSince = Date() } } }
    /// The speaker's own model being run on its held-out dictations, and how far it got.
    @Published private(set) var comparing: (model: String, done: Int, of: Int)?
    private var comparison: Task<Void, Never>?
    private var compareAgain = false
    private var backfillCost = 0.0
    private(set) var cancelBackfillRequested = false
    private var lastBackfillHistoryRefresh = Date.distantPast
    @Published var approving = false
    @Published var chips: [Chip] = []
    @Published var selection = NSRange(location: 0, length: 0) { didSet {
        // Tab, a click or the native selection: a mark selected is looked at, and VoiceOver hears its word and why.
        guard selection != oldValue else { return }
        highlighted = nil
        if let i = selectedMark { looked.insert(i); announce("\(marks[i].word), \(why(marks[i]))") }
    } }
    /// The text the marks were computed on.
    var guess = ""
    /// The guess's marked words and their outcomes so far, stored with the final text.
    @Published var marks: [Mark] = [] { didSet { relocate() } }
    /// Where each mark is in the text now; nil while its words are edited. Recomputed from the text, so undo brings it back.
    @Published var ranges: [NSRange?] = []
    /// The reading of the selected mark the arrow keys highlight, previewed in the text; nil is Keep.
    @Published var highlighted: Int?
    @Published var replacedRange: NSRange?
    @Published var problem: Problem?
    /// The LLM didn't answer, so the text is the consensus.
    @Published var fallback = false
    /// A model on this Mac's text, reviewed uncombined.
    @Published var uncombined = false
    /// The text of a model on this Mac that can be reviewed uncombined when the cloud can't be used.
    @Published var heardHere: Transcript?
    /// This dictation's combining LLM, taken when it started combining; nil for Consensus.
    @Published var combiner: String?
    @Published var results: [Transcript] = []
    /// What each model heard (⌘E) is open.
    @Published var heardOpen = false
    /// What is around the cursor (spec › Combining › Context), in memory only and dropped when the panel closes.
    var context: ScreenContext?
    /// The first request's LLM, its route (the maker's key or OpenRouter), prompt version, transcripts and the language
    /// they were asked in, which Try again with context sends again; nil when no LLM was asked.
    var asked: (method: String, direct: Bool, version: String, inputs: [Transcript], language: String)?
    /// Try again with context, once per dictation: not used, answering, used, or failed with its reason.
    enum ContextRetry: Equatable { case unused, running, used, failed(String) }
    @Published var contextRetry = ContextRetry.unused
    private var contextToken = UUID()
    private var contextTask: Task<Void, Never>?
    var canTryWithContext: Bool { phase == .review && !approving && context != nil && asked != nil && !uncombined && contextRetry == .unused }
    /// Where Try again with context goes, for its ⓘ: "GPT-6 Luna through OpenRouter".
    var contextRoute: String? {
        guard let asked, let model = Combiner.models.first(where: { $0.id == asked.method }) else { return nil }
        return "\(model.name) through \(asked.direct ? model.lab : "OpenRouter")"
    }
    /// What a review shows besides its text, which ⌘Z puts back as a whole.
    struct ReviewState { var guess: String; var marks: [Mark]; var looked: Set<Int>; var consolidationID: Int64?; var fallback: Bool; var message: String; var selection: NSRange }
    var reviewState: ReviewState {
        get { ReviewState(guess: guess, marks: marks, looked: looked, consolidationID: consolidationID, fallback: fallback, message: message, selection: selection) }
        set {
            guess = newValue.guess; looked = newValue.looked; consolidationID = newValue.consolidationID; fallback = newValue.fallback; message = newValue.message
            marks = newValue.marks; selection = newValue.selection
        }
    }
    /// Why hearing the dictation again failed, in Review's status line; nil when it didn't.
    @Published var notHeardAgain: String?
    /// The language the dictation in review is being heard again as, and the review's answers, which the new ones replace
    /// only once its guess is there; the rest of the review is left as it is until then.
    private var hearing: (language: String, results: [Transcript])?
    var hearingAgain: Bool { hearing != nil }
    /// Marks the speaker selected, so a mark left as it was counts as kept, not as never looked at.
    private var looked = Set<Int>()
    let store: Store
    let models: Models
    var showPanel: ((CGRect?) -> Void)?
    var hidePanel: (() -> Void)?
    /// The review field, which makes a pick one undoable edit.
    weak var editor: ReviewTextView?
    /// The tests' models: the model, the audio and the language it is asked in.
    var inferenceOverride: ((Model, URL, String?) async throws -> Inference)?
    /// While set, the global shortcut records in this voice test or training-speech window instead of dictating.
    weak var shortcutOwner: VoiceTest?
    /// The voice test or training speech window whose take holds the microphone, claimed before it asks for permission and
    /// released when the take ends; only it stops capture, and nothing else starts one meanwhile. A dictation holds it
    /// by its phase.
    weak var captureOwner: VoiceTest?
    var combiningOverride: ((String, String, String) async throws -> Inference)?
    /// Every OpenRouter request that costs money: speech and combining.
    let openRouter = OpenRouterLimit()
    /// Recordings in a backfill's batches at once.
    private static let backfillTakes = 6
    /// The dictation's cloud batch and combining, which Esc cancels.
    private var uploads: [Task<Void, Never>] = []
    private var modelObserver: AnyCancellable?
    private var packageObserver: AnyCancellable?
    private let recorder: any AudioCapture
    private(set) var recording: Recording?
    private var target = PasteTarget(app: nil, element: nil, screenFrame: nil)
    private var consolidationID: Int64?
    private var captureToken = UUID()
    private var pipelineID = UUID()
    private var pending: Int { remaining[pipelineID] ?? 0 }
    private var combined = Set<UUID>()
    private var inFlight = Set<UUID>()
    /// Why each cloud model of this dictation failed, when it is a problem the panel names.
    private var causes: [String: Problem] = [:]
    private let defaults: UserDefaults
    static let noneReady = "No enabled model is ready. Choose a model in Models."
    var modelStatus: String { models.ready.isEmpty ? Self.noneReady : "Ready" }
    /// Why no model runs on a dictation in `language`: none is ready, or none in use hears it.
    private func noModel(_ language: String) -> String {
        models.ready.isEmpty ? modelStatus : "No model in use hears \(Language.name(language)). Turn one on in Models."
    }
    var canCombine: Bool { phase == .transcribing && results.contains { $0.text?.isEmpty == false && $0.error == nil } }
    var recordingID: String? { recording?.id }
    init(store: Store, models: Models? = nil, defaults: UserDefaults = .standard, recorder: any AudioCapture = Recorder.capture()) throws {
        self.recorder = recorder
        self.store = store; self.defaults = defaults; self.models = try models ?? Models(root: store.root)
        try store.recover()
        if !store.recoveryErrors.isEmpty { message = "A recording needs recovery attention. Its files are kept; see Dictations." }
        try loadHistory()
        // A model imported from a package is compared on its held-out dictations at once.
        self.models.imported = { [weak self] in self?.compareHeldout() }
        modelObserver = self.models.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        // Importing, removing or turning on a model of your voice changes Turn on and Train; the publishers deliver new values before they are stored.
        packageObserver = self.models.$packages.combineLatest(self.models.$enabled).dropFirst().sink { [weak self] packages, enabled in
            MainActor.assumeIsolated { self?.updateSuggestions(packages, enabled) }
        }
    }
    func name(_ id: String) -> String { models.catalog.first { $0.id == id }?.name ?? historicalNames[id] ?? id }

    // MARK: Languages (spec › Languages)

    /// The speaker's languages: English, then the ones added in Settings, in the order added.
    var languages: [String] { [Language.english] + (defaults.stringArray(forKey: DefaultsKey.languages) ?? []) }
    /// What the dictation language can be; with English alone, English.
    var languageChoices: [String] { Language.choices(languages) { models.active($0, speaker: languages) } }
    /// What the next dictation is heard as, kept between dictations and launches; a stored language that isn't a choice
    /// counts as English.
    var language: String {
        get { defaults.string(forKey: DefaultsKey.dictationLanguage).flatMap { languageChoices.contains($0) ? $0 : nil } ?? Language.english }
        set {
            objectWillChange.send(); defaults.set(newValue, forKey: DefaultsKey.dictationLanguage)
            // While listening it is the recording's at once, so a recording recovered after a crash has it; Done writes it again.
            if phase == .starting || phase == .listening, let id = recording?.id, (try? store.setLanguage(id, newValue)) != nil { recording?.language = newValue }
            announce("Dictation language, \(Language.name(newValue))")
        }
    }
    /// The languages Settings can add: those a cloud model in the catalog hears that the speaker doesn't have yet, by name,
    /// but those written without spaces between words, which scoring can't rank.
    var addableLanguages: [String] {
        Set(models.catalog.filter(\.isCloud).flatMap { $0.languages ?? [] }).subtracting(languages).subtracting(Language.unspaced).sorted { Language.name($0) < Language.name($1) }
    }
    /// The models a dictation in `language` goes to: that language's that hear it, Mixed's those that hear every choice.
    func models(for language: String) -> [Model] {
        let choices = languageChoices.filter { $0 != Language.mixed }
        return models.active(language, speaker: languages).filter { $0.hears(language, speaker: choices) }
    }
    func addLanguage(_ code: String) { setLanguages(languages.dropFirst() + [code]) }
    /// Remove: its voice test closes (`languageRemoved`); its chosen models and takes are kept for when it is added again.
    func removeLanguage(_ code: String) { setLanguages(languages.dropFirst().filter { $0 != code }); languageRemoved(code) }
    var languageRemoved: (String) -> Void = { _ in }
    private func setLanguages(_ added: some Collection<String>) { objectWillChange.send(); defaults.set(Array(added), forKey: DefaultsKey.languages) }
    /// Checks the saved OpenRouter key with OpenRouter, at launch and after it changes; without one, `key` is nil and
    /// `noKey` is set. A newer check replaces an older one, whose answer is dropped, and the status is unknown until the
    /// newer one answers. The models the key can use are kept with its status, as Setup keeps them.
    func checkKey() {
        keyCheck?.cancel(); keyGeneration += 1
        let generation = keyGeneration, speech = Set(models.cloudSpeech)
        key = nil
        let saved = (try? readKey("openrouter")) ?? nil
        noKey = saved == nil
        keyCheck = Task {
            guard let value = saved else { return }
            let check = await (checkKeyOverride ?? { await OpenRouterKey.check($0, speech: speech) })(value)
            guard !Task.isCancelled, generation == keyGeneration else { return }
            if check.status != .rejected, check.status != .offline { defaults.set(check.models.sorted(), forKey: DefaultsKey.openRouterKeyModels) }
            if case .works = check.status { keepCombining(check.models) }
            key = check.status
        }
    }
    /// No OpenRouter key is saved: Add a key… is the fix.
    @Published private(set) var noKey = false
    /// A check made elsewhere (Setup's Key step) of the key it just saved: it replaces any check still running.
    func keyChecked(_ status: OpenRouterKey.Status) { keyCheck?.cancel(); keyGeneration += 1; noKey = false; key = status }
    /// Keeps a combining choice the key can use (or Consensus), otherwise Luna if the key allows it, else Haiku: after
    /// Setup's check and each later one, so a key that lost the chosen LLM (a guardrail without a new Haiku) still combines.
    func keepCombining(_ allowed: Set<String>) {
        let current = defaults.string(forKey: DefaultsKey.combining) ?? "openai"
        guard let model = Combiner.models.first(where: { $0.id == current }), !allowed.contains(model.slug) else { return }
        defaults.set(allowed.contains(Combiner.models[0].slug) ? "openai" : "anthropic", forKey: DefaultsKey.combining)
    }
    private var keyCheck: Task<Void, Never>?
    private var keyGeneration = 0
    /// Reads a key: the Keychain, or the tests' own.
    var readKey: (String) throws -> String? = Keys.get
    var checkKeyOverride: ((String) async -> OpenRouterKey.Check)?
    /// The key's problem, rejected or out of credit; nil when it has none.
    var keyProblem: OpenRouterKey.Status? { key == .rejected || key == .noCredit ? key : nil }
    /// New requests ask a key problem again; a 402 or 401 among them sets it back.
    func askKeyAgain() { if keyProblem != nil { key = .works(left: nil) } }
    func refreshHistory() { do { try loadHistory() } catch { message = error.localizedDescription } }
    private func loadHistory() throws { history = try store.recordings(); historicalNames = try store.knownModels(); tunes = try store.tunes(); updateSuggestions() }
    /// The cloud models in use for a language, or for the mix of the speaker's languages.
    func cloudInUse(_ language: String) -> [String] { models.active(language, speaker: languages).filter(\.isCloud).map(\.id).sorted() }
    /// A language's or a mix's current voice test set: English's pointer, or another's newest.
    func currentSet(_ language: String, languages mix: [String] = []) -> String? {
        language == Language.english ? defaults.string(forKey: DefaultsKey.onboardingTestSet) : (try? store.newestRecordedSet(language: language, languages: mix)) ?? nil
    }
    /// How many takes the current voice test set of a language, or of the mix of the speaker's languages, has kept: New
    /// tune…'s Use your earlier takes.
    func earlierTakes(_ language: String) -> Int {
        currentSet(language, languages: language == Language.mixed ? languages : []).flatMap { try? store.keptTestTakes(set: $0).count } ?? 0
    }
    /// Use these models: exactly the `selected` cloud models for English, another language or the mix of `mix`. Returns
    /// the English ones that couldn't come on for want of a working key.
    func useCloud(_ selected: Set<String>, for language: String, mix: [String]) -> [String] {
        guard language != Language.english else { return models.useCloud(selected) }
        models.useCloud(selected, for: language == Language.mixed ? Models.mix(mix) : language)
        return []
    }
    /// A model a tune recommends can come on: still in the catalog, one the key can use, and ready.
    /// Run again (spec › Run a tune again): a new tune on what `tune` compared, with its models the key can still use.
    func rerunTune(_ tune: TuneRecord) -> TuneRecord? {
        let models = tune.models.filter(canRun)
        guard !models.isEmpty, let id = try? store.rerunTune(tune, models: models) else { return nil }
        refreshTunes()
        return tunes.first { $0.id == id }
    }
    func canRun(_ id: String) -> Bool { Setup.speechModels(models.catalog, defaults: defaults).contains { $0.id == id && models.isReady($0) } }
    /// Each model's price per minute now, for a tune's stored Results.
    func prices(_ ids: [String]) -> [String: Double] {
        Dictionary(models.catalog.compactMap { model in model.pricePerMinute.flatMap { ids.contains(model.id) ? (model.id, $0) : nil } }) { $1 }
    }
    /// A tune started, compared, finished or was used.
    func refreshTunes() { do { tunes = try store.tunes(); updateSuggestions() } catch { message = error.localizedDescription } }
    /// Home's next card, the menu's line and the notification. `packages` and `enabled` are passed while they change.
    private func updateSuggestions(_ packages: [(ModelPackage, URL)]? = nil, _ enabled: Set<String>? = nil) {
        let own = (packages ?? models.packages).map { manifest, directory in
            let id = "imported:" + directory.lastPathComponent
            return Suggestions.Own(id: id, name: manifest.name, createdAt: manifest.created_at, on: (enabled ?? models.enabled).contains(id))
        }
        // Counted from Setup, Not now or the last finished tune on past dictations, used or not.
        let tuned = tunes.filter { $0.source == .dictations }.compactMap(\.finishedAt).max()
        let tune = [defaults.string(forKey: DefaultsKey.tunedAt), defaults.string(forKey: DefaultsKey.tuneNotNow), tuned].compactMap(\.self).max()
        let next = Suggestions(recordings: history, own: own, postponed: .init(tune: tune, train: defaults.string(forKey: DefaultsKey.trainNotNow), turnOn: defaults.string(forKey: DefaultsKey.turnOnNotNow),
                                                                              download: defaults.string(forKey: DefaultsKey.downloadNotNow)), session: serverSession)
        if next != suggestions { suggestions = next }
    }
    /// Not now: Tune waits for 20 more dictations, Train for 30 more minutes, Turn on for another model.
    func notNow() {
        let now = ISO8601DateFormatter().string(from: Date())
        switch suggestions.next {
        case .tune: defaults.set(now, forKey: DefaultsKey.tuneNotNow)
        case .train: defaults.set(now, forKey: DefaultsKey.trainNotNow)
        case .turnOn: defaults.set(suggestions.newest?.id, forKey: DefaultsKey.turnOnNotNow)
        case .download: defaults.set(serverSession.ready?.id, forKey: DefaultsKey.downloadNotNow)
        default: return
        }
        updateSuggestions()
    }
    /// Setup compared the models: the next Tune is 20 dictations from now.
    func tuned() { defaults.set(ISO8601DateFormatter().string(from: Date()), forKey: DefaultsKey.tunedAt); updateSuggestions() }

    struct BatchPlan: Sendable {
        struct Job: Sendable { let take: Recording; let models: [Model]; let duration: Double }
        let jobs: [Job]
        var count: Int { jobs.reduce(0) { $0 + $1.models.count } }
        var durationCost: Double { jobs.reduce(0) { total, job in total + job.models.reduce(0) { $0 + ($1.pricePerMinute ?? 0) * job.duration / 60 } } }
        var hasTokenPrices: Bool { jobs.contains { $0.models.contains { $0.pricePerMinute == nil } } }
        /// The cloud models sent something, and the minutes it takes at about two seconds a request, six at a time.
        var modelCount: Int { Set(jobs.flatMap { $0.models.map(\.id) }).count }
        var minutes: Int { max(1, Int((Double(count) * 2 / 6 / 60).rounded(.up))) }
    }
    /// Cloud models only. Without `retry`, failed results are skipped like successes. `after`: only answers after this
    /// one count, as for a tune run again.
    func backfillPlan(set: String, selected: Set<String>, retry: Bool = true) throws -> BatchPlan {
        try backfillPlan(store.testRecordings(sets: [set]), selected: selected, retry: retry)
    }
    func backfillPlan(_ takes: [Recording], selected: Set<String>, retry: Bool = true, after: Int64? = nil) throws -> BatchPlan {
        let chosen = models.catalog.filter { selected.contains($0.id) && $0.isCloud }
        guard !selected.isEmpty, chosen.count == selected.count else { throw FennecError("Choose cloud models to backfill.") }
        guard chosen.allSatisfy({ models.isReady($0) }) else { throw FennecError("Add your OpenRouter key in Settings first.") }
        let done = try store.resulted(takes.map(\.id), succeeded: retry, after: after)
        var jobs: [BatchPlan.Job] = []
        for take in takes {
            let missing = chosen.filter { done[take.id]?.contains($0.id) != true }
            if !missing.isEmpty { jobs.append(.init(take: take, models: missing, duration: try store.latestProcessed(take.id)?.duration ?? take.duration)) }
        }
        return BatchPlan(jobs: jobs)
    }
    func cancelBackfill() { cancelBackfillRequested = true }
    /// What the batch cost.
    @discardableResult func backfill(_ plan: BatchPlan) async -> Double {
        guard !backfilling else { return 0 }
        backfilling = true; cancelBackfillRequested = false
        // A key problem is asked again with each batch; a 402 or 401 in it sets it back, whichever request ends last.
        askKeyAgain()
        backfillCost = 0
        lastBackfillHistoryRefresh = .distantPast
        defer { backfilling = false; refreshHistory() }
        // Its own task: Tune's Pause stops sending, and the answers already paid for are still saved.
        await Task { await backfillTakes(plan) }.value
        return backfillCost
    }
    /// A batch failure that OpenRouter or the connection ends stops it; what was saved stays, and Tune and the voice test
    /// read what is missing from the store.
    private func backfillTakes(_ plan: BatchPlan) async {
        do {
            var inputs: [BatchInput] = []
            for job in plan.jobs {
                if cancelBackfillRequested { break }
                inputs.append(try await prepare(job.take, models: Set(job.models.map(\.id))))
            }
            var queue = inputs.makeIterator()
            // Each recording goes to its models as one batch, six recordings at a time; the requests share the app's
            // OpenRouter limit, so a slow model holds up only its own recording's batch.
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<Self.backfillTakes {
                    guard !cancelBackfillRequested, let input = queue.next() else { break }
                    group.addTask { try await self.backfillTake(input) }
                }
                while try await group.next() != nil {
                    if !cancelBackfillRequested, let input = queue.next() {
                        group.addTask { try await self.backfillTake(input) }
                    }
                }
            }
        } catch {}
    }
    /// Runs each of the speaker's own models on its held-out dictations (spec › Models) that still score and have no
    /// answer of it, one at a time on this Mac, each only after a few quiet seconds without a dictation or a batch. A
    /// model not in use is loaded for it (when it fits in memory beside the models in use) and the batch holds it
    /// loaded until it is done; a model removed meanwhile stops. A failure is saved like any result and asked again at
    /// the next run: at launch, or when new held-out dictations arrive.
    func compareHeldout() {
        guard comparison == nil else { compareAgain = true; return }
        comparison = Task {
            repeat {
                compareAgain = false
                let since = models.own.mapValues(\.created_at)
                // Texts the trainer's rule has yet to slice, sliced off the main actor first (normalizing is slow).
                if let texts = try? store.unslicedTexts(since: since), !texts.isEmpty {
                    store.addSlices(await Task.detached(priority: .utility) {
                        Dictionary(uniqueKeysWithValues: texts.map { ($0, TrainerSlice.of(String(decoding: $0, as: UTF8.self))) })
                    }.value)
                    refreshHistory()
                }
                for (id, held) in ((try? store.heldoutTakes(since: since)) ?? [:]).sorted(by: { $0.key < $1.key }) {
                    await compare(id, on: held)
                }
            } while compareAgain
            comparison = nil; comparing = nil
        }
    }
    private func compare(_ id: String, on held: Set<String>) async {
        guard let model = models.catalog.first(where: { $0.id == id }), models.limitations(model).isEmpty, fits(model),
              let takes = try? store.testRecordings(sets: [TestSet.dictationsID]).filter({ held.contains($0.id) }),
              let done = try? store.resulted(takes.map(\.id), succeeded: true) else { return }
        let todo = takes.filter { done[$0.id]?.contains(id) != true }
        guard !todo.isEmpty else { return }
        comparing = (id, takes.count - todo.count, takes.count)
        await models.local.hold(id)
        // Removed or cancelled meanwhile: it stops, checked while it waits too.
        func gone() -> Bool { Task.isCancelled || models.directory(model) == nil || !models.catalog.contains { $0.id == id } }
        var failures = 0, loaded = false
        for take in todo {
            while !gone(), phase != .idle || backfilling || Date().timeIntervalSince(idleSince) < quiet { try? await Task.sleep(for: .milliseconds(500)) }
            guard !gone(), let directory = models.directory(model) else { break }
            if !loaded, inferenceOverride == nil {
                // Asked again just before the load: turned off since, or other models loaded meanwhile.
                guard fits(model) else { break }
                do { try await models.local.prepare(model, directory: directory); loaded = true } catch { break }
            }
            // On the audio the models in use heard: new audio would hide their answers. A store failure stops it.
            let processed: (id: Int64, path: String, duration: Double)?
            do { processed = try store.latestProcessed(take.id) } catch { break }
            if processed != nil {
                if let input = try? await prepare(take) {
                    // Its answer or failure is saved; only saving it can throw.
                    do { failures = try await transcribe(model, input: input).error == nil ? 0 : failures + 1 } catch { break }
                } else { failures += 1 }
                if failures == 3 { break }
            }
            comparing = (id, (comparing?.done ?? 0) + 1, takes.count)
        }
        await models.local.release(id)
        if !models.enabled.contains(id) { await models.local.unload(id) }
        comparing = nil; refreshHistory()
    }
    /// A model in use is loaded already; another must fit in memory beside the models in use on this Mac.
    private func fits(_ model: Model) -> Bool {
        models.enabled.contains(model.id) || models.memory + (model.memory ?? 0) <= Int64(ProcessInfo.processInfo.physicalMemory)
    }
    struct BatchInput: Sendable {
        let take: Recording
        let models: Set<String>
        let audio: URL
        let processedID: Int64
        let duration: Double
    }
    /// A take's processed audio, made once; a dictation's (`live`) is made again each time, sooner.
    func prepare(_ take: Recording, models: Set<String> = [], live: Bool = false) async throws -> BatchInput {
        if !live, let processed = try store.latestProcessed(take.id) {
            return BatchInput(take: take, models: models, audio: try store.url(for: processed.path), processedID: processed.id, duration: processed.duration)
        }
        let path = String(take.path.dropLast(4)) + ".processed.\(UUID().uuidString).wav"
        let raw = try store.url(for: take.path), destination = try store.url(for: path)
        // A failure, or a take deleted while its audio was processed, leaves no file behind.
        let audio: ProcessedAudio, id: Int64
        do {
            audio = try await Task.detached(priority: live ? .userInitiated : .utility) { try AudioProcessor.process(raw: raw, destination: destination) }.value
            id = try store.addProcessed(recordingID: take.id, path: path, result: audio)
        } catch {
            for file in [destination, destination.appendingPathExtension("tmp")] { try? FileManager.default.removeItem(at: file) }
            throw error
        }
        return BatchInput(take: take, models: models, audio: destination, processedID: id, duration: audio.duration)
    }
    /// A Stop sends nothing more; the requests already sent are saved.
    private func backfillTake(_ input: BatchInput) async throws {
        let done = try store.resulted([input.take.id], succeeded: true)[input.take.id] ?? []
        let todo = models.catalog.filter { input.models.contains($0.id) && !done.contains($0.id) }
        let ended = try await transcribe(todo, input: input, wanted: { @MainActor [self] _ in !cancelBackfillRequested }, each: { transcript, _ in backfillCost += transcript.cost })
        if ended { cancelBackfillRequested = true }
    }
    /// One model on this Mac on one take: its answer or failure saved, and the failure. `live`, a dictation: words even if
    /// only spaces, and every failure saved as an error. `language`: what the take is heard as, a code or Mixed; the model is
    /// asked in it, or in none for Mixed, and its answer is stored with it (spec › Languages).
    func transcribe(_ model: Model, input: BatchInput, live: Bool = false, language: String = Language.english) async throws -> (transcript: Transcript, error: Error?) {
        let start = Date(), result: Result<Inference, any Error>
        do { result = .success(try await ask(model, input: input, live: live, language: language)) } catch { result = .failure(error) }
        return try save(model, result, started: start, seconds: Date().timeIntervalSince(start), input: input, live: live, language: language)
    }
    /// Cloud models on one take, as one batch (`Fanout`): each answer or failure saved as it comes and handed to `each`.
    /// `deadline`: the seconds a model's request may be out, retries included; past it the answer is saved as a timeout.
    /// `live`, a dictation: sent ahead of the rest, the request's own timeout, and every failure saved as an error, never as
    /// unreachable or a timeout, which Tune waits on. `wanted`, asked as each request is about to go: a model no longer
    /// wanted isn't sent. True when OpenRouter or the connection ended the batch.
    @discardableResult func transcribe(_ cloud: [Model], input: BatchInput, deadline: Double? = nil, live: Bool = false, language: String = Language.english,
                                       wanted: @escaping @Sendable (Model) async -> Bool = { _ in true }, each: (Transcript, Error?) -> Void = { _, _ in }) async throws -> Bool {
        let ask = { @MainActor @Sendable [self] (model: Model) async throws -> Inference in try await self.ask(model, input: input, live: live, language: language) }
        var ended = false
        for await answer in Fanout.run(cloud, through: openRouter, live: live, deadline: deadline, wanted: wanted, ask: ask) {
            let (transcript, error) = try save(answer.model, answer.result, started: answer.started ?? Date(), seconds: answer.seconds, input: input, live: live, language: language)
            if let error, Fanout.trouble(error) != nil { ended = true }
            each(transcript, error)
        }
        return ended
    }
    private func ask(_ model: Model, input: BatchInput, live: Bool, language: String) async throws -> Inference {
        let asked = Language.asked(language), result: Inference
        if let inferenceOverride { result = try await inferenceOverride(model, input.audio, asked) }
        else if model.isLocal { result = try await models.queue.transcribe(model, audio: input.audio, language: asked, apple: models.apple, local: models.local, live: live) }
        else {
            guard let provider = model.provider, let key = try Keys.get(provider) else { throw FennecError("Needs key") }
            result = try await CloudSpeech.transcribe(model, audio: input.audio, language: asked, key: key, duration: input.duration, http: HTTP(timeout: live ? 300 : max(90, min(300, input.duration * 2)), attempts: 1))
        }
        if (live ? result.text : result.text.trimmingCharacters(in: .whitespacesAndNewlines)).isEmpty { throw FennecError("No words returned") }
        return result
    }
    private func save(_ model: Model, _ answer: Result<Inference, any Error>, started: Date, seconds: Double, input: BatchInput, live: Bool, language: String) throws -> (transcript: Transcript, error: Error?) {
        let result = try? answer.get()
        var failure: Error?, unreachable = false, timedOut = false
        if case .failure(let error) = answer {
            failure = error
            // A network failure (after the request's retries), a rejected key or no credit is OpenRouter, not the model:
            // the voice test and Tune wait for Try again. A model past the deadline, or whose request timed out while
            // the others answered, is the model's; every model timing out is still OpenRouter (`LiveRanking`).
            if !live {
                timedOut = error is TimedOut || (error as? URLError)?.code == .timedOut
                unreachable = error is URLError && !timedOut
                switch Self.cause(error) { case .keyRejected: key = .rejected; unreachable = true; case .noCredit: key = .noCredit; unreachable = true; default: break }
            }
        }
        let text = result?.text, error = failure?.localizedDescription, latency = result?.latency ?? seconds, cost = result?.cost ?? 0
        let id = try store.addTranscript(recordingID: input.take.id, processedID: input.processedID, model: model.id, text: text, error: error, startedAt: ISO8601DateFormatter().string(from: started),
            latency: latency, cost: cost, raw: result?.raw, params: models.parameters(model), unreachable: unreachable, timedOut: timedOut, language: language)
        if !live, Date().timeIntervalSince(lastBackfillHistoryRefresh) >= 1 {
            lastBackfillHistoryRefresh = Date(); refreshHistory()
        }
        return (Transcript(id: id, model: model.id, text: text, error: error, latency: latency, cost: cost), failure)
    }
    func toggle() {
        if phase == .idle, let shortcutOwner { shortcutOwner.toggleRecording(); return }
        switch phase {
        case .idle: start()
        case .starting, .listening: stop()
        // A stray press during review must never lose a correction.
        case .review: return
        default: showPanel?(target.screenFrame)
        }
    }
    func start() {
        guard phase == .idle else { showPanel?(target.screenFrame); return }
        recording = nil; consolidationID = nil
        text = ""; selection = NSRange(location: 0, length: 0); results = []
        phase = .starting
        let token = UUID(); captureToken = token
        Task {
            guard captureToken == token, phase == .starting else { return }
            // Keep the panel from taking focus until the original application's
            // accessibility tree has exposed its focused field.
            let destination = await PasteTarget.capture()
            guard captureToken == token, phase == .starting else { return }
            target = destination; context = destination.context; contextRetry = .unused
            showPanel?(target.screenFrame)
            beginCapture()
        }
    }
    private func beginCapture() {
        let heard = models(for: language)
        guard heard.contains(where: models.isReady) else { fail(heard.isEmpty ? noModel(language) : Self.noneReady); return }
        guard captureOwner == nil else { fail("Finish the voice test’s recording first."); return }
        message = ""; problem = nil; elapsed = 0; levels = [Double](repeating: -60, count: 129); phase = .starting
        let token = UUID(); captureToken = token
        Task {
            let allowed = await recorder.requestAccess()
            guard captureToken == token, phase == .starting else { return }
            guard allowed else { captureFailed("Nothing was recorded. Allow the microphone once in System Settings, then press \(GlobalShortcut.label) again."); problem = .microphone; return }
            do {
                let mic = try recorder.microphone()
                let take = try store.beginRecording(microphone: mic, targetName: target.name, targetBundleID: target.bundleID, language: language)
                recording = take
                if defaults.object(forKey: DefaultsKey.soundCues) as? Bool ?? true { await playCue(rising: true) }
                guard captureToken == token, phase == .starting else { return }
                try recorder.start(destination: store.url(for: take.path), inputUID: mic.uid, onLevel: { [weak self = self] level in
                    Task { @MainActor in
                        guard let self, self.captureToken == token, self.phase == .starting || self.phase == .listening else { return }
                        self.phase = .listening; self.elapsed = level.elapsed
                        self.levels.removeFirst(); self.levels.append(level.db)
                    }
                }, onError: { [weak self = self] error in Task { @MainActor in guard let self, self.captureToken == token else { return }; self.captureFailed(error) } })
            } catch { captureFailed(error.localizedDescription) }
        }
    }
    func stop() {
        guard phase == .starting || phase == .listening else { return }
        captureToken = UUID()
        do {
            guard var take = recording, let info = try recorder.stop() else { cancel(); return }
            try store.finishRecording(take.id, info: info)
            // A language chosen while listening is the recording's.
            if take.language != language { try store.setLanguage(take.id, language); take.language = language; recording = take }
            if defaults.object(forKey: DefaultsKey.soundCues) as? Bool ?? true { Task { await playCue(rising: false) } }
            run(take)
        } catch { fail("\(error.localizedDescription) Your recording is kept for recovery.") }
        refreshHistory()
    }
    /// Esc and the panel's Cancel: while Try again with context answers, it stops that and keeps the review as it was.
    func escape() {
        guard contextRetry == .running else { cancel(); return }
        contextToken = UUID(); contextTask?.cancel(); contextRetry = .used
    }
    func cancel() {
        guard !approving else { return }
        // The text is already saved and on the clipboard.
        if phase == .copied { dismiss(); return }
        // Esc while it is heard again: the review comes back as it was.
        if hearing != nil { keepReview(nil); return }
        // Its requests waiting or out are stopped, so nothing is sent once the panel closes.
        uploads.forEach { $0.cancel() }; uploads = []
        captureToken = UUID(); pipelineID = UUID()
        do {
            if let take = recording {
                if let info = try recorder.stop() { try store.finishRecording(take.id, info: info, status: .cancelled) }
                try store.markCancelled(take.id)
            }
            dismiss()
        } catch { fail("\(error.localizedDescription) Your recording is kept. Try Cancel again after checking disk space.") }
        refreshHistory()
    }
    private func captureFailed(_ reason: String) {
        captureToken = UUID()
        var reason = reason
        do {
            if let take = recording {
                if let info = try recorder.stop() { try store.finishRecording(take.id, info: info, error: reason) }
                try store.markFailed(take.id, error: reason); reason += " Your recording is saved."
            }
        } catch { reason += " \(error.localizedDescription) Audio is kept for recovery." }
        fail(reason); refreshHistory()
    }
    func retry() {
        guard !busy else { return }
        if let recording { run(recording) } else { dismiss(); start() }
    }
    func reviewFromHistory(_ take: Recording) {
        guard phase == .idle else { showPanel?(target.screenFrame); return }
        target = PasteTarget(app: nil, element: nil, screenFrame: nil); context = nil
        recording = take; text = ""; message = ""; results = []
        showPanel?(nil); run(take)
    }
    /// The dictation language's models that hear it, asked in it (spec › Languages), Mixed's those that hear every choice;
    /// heard again, its other language.
    private func run(_ take: Recording) {
        let again = hearing != nil, language = hearing?.language ?? take.language
        let active = models(for: language)
        guard !active.isEmpty else { fail(noModel(language)); return }
        let pipeline = UUID(); pipelineID = pipeline; inFlight.insert(pipeline); remaining[pipeline] = active.count
        phase = .transcribing; message = "Cutting pauses…"; results = []; problem = nil; causes = [:]; notHeardAgain = nil
        if !again {
            consolidationID = nil; heardHere = nil; asked = nil; marks = []; looked = []; fallback = false; uncombined = false; heardOpen = false
            combiner = Combiner.models.first { $0.id == defaults.string(forKey: DefaultsKey.combining) ?? "openai" }?.name
        }
        chips = active.map { Chip(model: $0, status: "Waiting") }
        Task {
            do {
                // Heard again, it is the same processed audio.
                let input = try await prepare(take, live: !again)
                // The cloud models are one batch; the one local loop keeps local inference serial.
                // Esc meanwhile: nothing is sent.
                let cloud = active.filter(\.isCloud)
                if pipelineID != pipeline { for _ in cloud { finished(pipeline) } }
                else if !cloud.isEmpty { uploads.append(Task { await execute(cloud, input: input, pipeline: pipeline, language: language) }) }
                for model in active where model.isLocal { await execute([model], input: input, pipeline: pipeline, language: language) }
            } catch {
                if again { if pipelineID == pipeline { keepReview(error.localizedDescription) } } else {
                    try? store.markFailed(take.id, error: error.localizedDescription, noModelAnswered: true)
                    if pipelineID == pipeline { fail("\(error.localizedDescription) Your recording is saved.") }
                }
                inFlight.remove(pipeline); remaining[pipeline] = nil; pipelineResults[pipeline] = nil
                refreshHistory()
            }
        }
    }
    private var remaining: [UUID: Int] = [:]
    private var pipelineResults: [UUID: [Transcript]] = [:]
    /// One model on this Mac, or the cloud models as one batch.
    private func execute(_ batch: [Model], input: BatchInput, pipeline: UUID, language: String) async {
        if pipelineID == pipeline { for i in chips.indices where batch.contains(chips[i].model) { chips[i].status = "Running" } }
        var left = batch.count
        func show(_ transcript: Transcript, _ error: Error?) {
            left -= 1
            let model = transcript.model, isCloud = batch.first?.isCloud == true
            let failure = transcript.error, cause = error.flatMap(Self.cause), timedOut = (error as? URLError)?.code == .timedOut
            pipelineResults[pipeline, default: []].append(transcript)
            if pipelineID == pipeline, recording?.id == input.take.id {
                results = pipelineResults[pipeline] ?? []
                if isCloud, failure == nil { askKeyAgain() }
                if isCloud, let cause { causes[model] = cause }
                if let i = chips.firstIndex(where: { $0.id == model }) {
                    let reason: String? = switch cause { case .offline: "Offline"; case .keyRejected: "Key rejected"; case .noCredit: "No credit"; default: timedOut ? "Timed out" : failure }
                    chips[i].status = failure == nil ? "Done" : "Failed"; chips[i].detail = failure ?? ""
                    chips[i].value = reason ?? seconds(transcript.latency)
                }
            }
            finished(pipeline)
        }
        do {
            if let model = batch.first, model.isLocal {
                let (transcript, error) = try await transcribe(model, input: input, live: true, language: language)
                show(transcript, error)
            } else { try await transcribe(batch, input: input, live: true, language: language, each: show) }
        } catch { failHere(pipeline, "\(error.localizedDescription) Audio is kept.") }
        if let model = batch.first, model.engine == .apple, models.enabled.contains(model.id) { models.prepare(model) }
        // A model whose answer couldn't be saved is done too.
        for _ in 0..<left { finished(pipeline) }
    }
    private func finished(_ pipeline: UUID) {
        remaining[pipeline, default: 1] -= 1
        if remaining[pipeline] == 0 {
            if pipelineID == pipeline, phase == .transcribing { combineNow() }
            inFlight.remove(pipeline); remaining[pipeline] = nil; pipelineResults[pipeline] = nil
            refreshHistory()
        }
    }
    /// The problems the panel names: offline, a rejected key, no credit.
    static func cause(_ error: Error) -> Problem? {
        switch Fanout.trouble(error) { case .offline: .offline; case .keyRejected: .keyRejected; case .noCredit: .noCredit; case nil: nil }
    }
    func combineNow() {
        guard phase == .transcribing, !combined.contains(pipelineID), let take = recording else { return }
        let inputs = results.filter { $0.error == nil && $0.text?.isEmpty == false }
        // Why no model answered, for To check.
        let failures = results.compactMap { t in t.error.map { "\(name(t.model)): \($0)" } }.joined(separator: " · ")
        // Every cloud model failed because the Mac is offline or OpenRouter refused: say so, and offer a model on this Mac's text.
        let cloud = chips.filter { $0.model.isCloud }.map(\.id)
        // Heard again, a model on this Mac that answered is combined as usual.
        if pending == 0, !cloud.isEmpty, cloud.allSatisfy({ causes[$0] != nil }), hearing == nil || inputs.isEmpty {
            let found = cloud.compactMap { causes[$0] }
            let problem: Problem = found.contains(.keyRejected) ? .keyRejected : found.contains(.noCredit) ? .noCredit : .offline
            if problem == .keyRejected { key = .rejected } else if problem == .noCredit { key = .noCredit }
            if hearing != nil {
                keepReview(problem == .keyRejected ? "OpenRouter didn’t accept your key" : problem == .noCredit ? "your OpenRouter credit has run out" : "this Mac is offline")
                return
            }
            self.problem = problem
            let local = inputs.filter { t in chips.contains { $0.id == t.model && $0.model.isLocal } }
            heardHere = ranked(local).first.map { local[$0] }
            message = heardHere.map { "\(name($0.model)), on this Mac, heard you. Nothing was combined, so check its text with extra care." } ?? "Try again when you’re connected. To dictate offline, download a model in Models."
            if heardHere == nil { try? store.markFailed(take.id, error: failures, noModelAnswered: true) }
            phase = .error; return
        }
        guard !inputs.isEmpty else {
            guard pending == 0 else { return }
            if hearing != nil { keepReview("no model answered") } else {
                try? store.markFailed(take.id, error: failures, noModelAnswered: true); fail("Every model failed. Your recording is saved. Retry or check Models in Settings.")
            }
            return
        }
        let pipeline = pipelineID; combined.insert(pipeline); phase = .combining
        let version = Prompts.combiningVersion(defaults: defaults), language = hearing?.language ?? take.language
        uploads.append(Task {
            var result: Inference
            var failure: String?
            // Settings may change while the LLM answers; this dictation keeps the LLM it asked.
            let method = defaults.string(forKey: DefaultsKey.combining) ?? "openai", llm = Combiner.models.first { $0.id == method }?.name
            do {
                if method == "consensus" { result = Inference(text: consensus(inputs), latency: 0) }
                else { result = try await combine(method: method, version: version, input: labelled(inputs, language: language)) }
            } catch {
                // Esc: nothing more is saved.
                if Task.isCancelled { return }
                failure = error.localizedDescription
                do { _ = try store.addConsolidation(recordingID: take.id, inputs: inputs.map(\.id), method: method, version: version, result: nil, error: failure) }
                catch { failHere(pipeline, "\(error.localizedDescription) Audio is kept."); return }
                result = Inference(text: consensus(inputs), latency: 0)
            }
            let route = combineRoute
            do {
                let id = try store.addConsolidation(recordingID: take.id, inputs: inputs.map(\.id), method: failure == nil ? method : "consensus", version: version, result: result, error: nil)
                guard pipelineID == pipeline, phase == .combining else { return }
                // Heard again: the recording takes the new language, and the new guess replaces the review as a whole, with no
                // undo back to the earlier one.
                if let hearing {
                    try store.setLanguage(take.id, hearing.language); recording?.language = hearing.language; self.hearing = nil; editor?.undoManager?.removeAllActions()
                    // Try again with context stays used once per dictation; a failure's reason belonged to the earlier review.
                    heardHere = nil; uncombined = false; if case .failed = contextRetry { contextRetry = .used }
                }
                asked = method == "consensus" ? nil : (method, route.map { $0 != "OpenRouter" } ?? false, version, inputs, language)
                consolidationID = id; combiner = llm; fallback = failure != nil && llm != nil
                review(result.text, marks: Mark.marks(guess: result.text, transcripts: inputs.map { ($0.model, $0.text ?? "") }, llm: failure == nil ? llm : nil))
                phase = .review
                message = failure.map { "Consensus fallback · \($0)" } ?? (llm.map { "Combined · \($0)" + (combineRoute.map { " via \($0)" } ?? "") } ?? "Consensus")
            } catch { failHere(pipeline, "\(error.localizedDescription) Your recording is kept.") }
            refreshHistory()
        })
    }
    /// A write that failed: the panel shows it only while it still shows this run, and a run heard again goes back to its review.
    private func failHere(_ pipeline: UUID, _ reason: String) {
        guard pipelineID == pipeline else { return }
        if hearing != nil { keepReview(reason) } else { fail(reason) }
    }
    /// Opens a model on this Mac's text in review, uncombined, when the cloud couldn't be used.
    func reviewHeard() {
        guard phase == .error, let heard = heardHere, let text = heard.text, let take = recording else { return }
        do { consolidationID = try store.addConsensus(recordingID: take.id, transcriptID: heard.id, text: text) }
        catch { fail("\(error.localizedDescription) Your recording is kept."); return }
        review(text, marks: []); problem = nil; uncombined = true; message = ""; phase = .review
    }
    /// Review's pop-up button: the same processed audio goes to the models again as `language`, another of the choices,
    /// asks, and the new guess replaces the review as a whole. The dictation language changes at once; the recording's only
    /// once the new guess is there (spec › Review › Hearing it again).
    func hearAgain(as language: String) {
        guard phase == .review, !approving, contextRetry != .running, let take = recording, language != take.language, languageChoices.contains(language) else { return }
        self.language = language
        hearing = (language, results)
        run(take)
    }
    /// Hearing it again stopped (Esc) or failed (`reason`): the review, its undo and the recording's language stay as they were.
    private func keepReview(_ reason: String?) {
        pipelineID = UUID(); results = hearing?.results ?? results; hearing = nil
        problem = nil; notHeardAgain = reason; phase = .review
    }
    /// Most trusted first: the speaker's own fine-tuned models, then the fewest words wrong on dictations.
    private func ranked(_ inputs: [Transcript]) -> [Int] {
        let wer = ((try? store.scores(models: inputs.map(\.model), fair: false, since: models.own.mapValues(\.created_at))) ?? [:]).compactMapValues(\.wer)
        func rank(_ i: Int) -> (Int, Double, Int) { (Model.isOwn(inputs[i].model) ? 0 : 1, wer[inputs[i].model] ?? .infinity, i) }
        return inputs.indices.sorted { rank($0) < rank($1) }
    }
    /// Consensus combining, where an even split goes to the most trusted model.
    private func consensus(_ inputs: [Transcript]) -> String { Words.consensus(inputs.compactMap(\.text), ranking: ranked(inputs)) }
    private var combineRoute: String?
    private func combine(method: String, version: String, input: String) async throws -> Inference {
        try await send(method: method, instructions: Prompts.load(version, root: store.root), input: input, directKey: Keys.get(method))
    }
    /// One combining request: with the maker's `directKey`, otherwise through OpenRouter, within the app's one limit.
    private func send(method: String, instructions: String, input: String, directKey: String?, withContext: Bool = false) async throws -> Inference {
        if let combiningOverride { combineRoute = nil; return try await combiningOverride(method, instructions, input) }
        combineRoute = Combiner.route(method: method, directKey: directKey)
        let key = try Keys.get("openrouter")
        guard combineRoute == "OpenRouter" else {
            return try await Combiner.run(method: method, instructions: instructions, input: input, key: key, directKey: directKey, withContext: withContext)
        }
        let sent = await openRouter.send(live: true) {
            try await Combiner.run(method: method, instructions: instructions, input: input, key: key, withContext: withContext, http: HTTP(attempts: 1))
        }
        guard let sent else { throw CancellationError() }
        return try sent.result.get()
    }
    /// The combining LLM that writes another language's voice test phrases: the one chosen in Models if the key can use it,
    /// else Luna, else Haiku, as Setup keeps one; nil when the key can use neither. Before the key's first check, any.
    var phraseWriter: (id: String, slug: String)? {
        let allowed = Set(defaults.stringArray(forKey: DefaultsKey.openRouterKeyModels) ?? []), chosen = defaults.string(forKey: DefaultsKey.combining) ?? "openai"
        return (Combiner.models.filter { $0.id == chosen } + Combiner.models).first { allowed.isEmpty || allowed.contains($0.slug) }.map { ($0.id, $0.slug) }
    }
    /// `phraseWriter` asked by itself; returns its answer and its OpenRouter ID.
    func ask(instructions: String, input: String) async throws -> (answer: Inference, llm: String) {
        guard let model = phraseWriter else { throw FennecError("This key can’t use Luna or Haiku.") }
        if let combiningOverride { return (try await combiningOverride(model.id, instructions, input), model.slug) }
        return (try await Combiner.run(method: model.id, instructions: instructions, input: input, key: Keys.get("openrouter"), directKey: Keys.get(model.id)), model.slug)
    }
    /// The transcripts for the LLM; a dictation not heard as English also names its language, or the speaker's languages
    /// for Mixed, and asks to keep every word as it was said (spec › Combining › Other languages); Try again with context adds
    /// the context.
    private func labelled(_ inputs: [Transcript], language: String, context: ScreenContext? = nil) throws -> String {
        let scores = try store.scores(models: inputs.map(\.model), fair: false, since: models.own.mapValues(\.created_at))
        // In model order, not the order they answered in, so the same take always asks the same thing.
        var payload: [String: Any] = ["transcripts": inputs.sorted { $0.model < $1.model }.map { t -> [String: Any] in
            ["model": name(t.model), "dictation_wer": scores[t.model]?.wer.map { percent($0) } ?? "unavailable", "text": t.text ?? ""]
        }]
        if language != Language.english {
            let english = Locale(identifier: "en")
            if language == Language.mixed { payload["languages"] = languages.map { Language.name($0, in: english) } } else { payload["language"] = Language.name(language, in: english) }
            payload["note"] = "Keep every word in the language and script it was said in. Never translate."
        }
        if let context { payload["screen_context"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(context)) }
        return String(data: try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]), encoding: .utf8)!
    }
    /// Try again with context ⌘T (spec › Review): the first request again, to the same LLM and route with the same
    /// transcripts and prompt version, with the context added. The new guess replaces the review as a whole, and ⌘Z
    /// brings the earlier one back.
    func tryWithContext() {
        guard canTryWithContext, let context, let asked, let take = recording, let llm = combiner else { return }
        // The request is made here, so a failure before sending stores nothing; the key is read once, and a route that's
        // gone fails rather than sending another way.
        let directKey: String?, instructions: String, input: String
        do {
            directKey = asked.direct ? try Keys.get(asked.method) : nil
            guard !asked.direct || directKey?.isEmpty == false else { throw FennecError("The key that made the first guess was removed.") }
            instructions = try Prompts.load(asked.version, root: store.root) + "\n\n" + ScreenContext.instructions
            input = try labelled(asked.inputs, language: asked.language, context: context)
        } catch { contextRetry = .failed(error.localizedDescription); return }
        let token = UUID(); contextToken = token; contextRetry = .running
        contextTask = Task {
            var result: Inference?, failure: String?
            do { result = try await send(method: asked.method, instructions: instructions, input: input, directKey: directKey, withContext: true) }
            catch {
                // Esc while it waited for OpenRouter's limit: nothing was sent, so nothing is stored and it can be tried again.
                if error is CancellationError {
                    if recording?.id == take.id, contextToken == token || contextRetry == .used { contextRetry = .unused }
                    return
                }
                failure = error.localizedDescription
            }
            let id: Int64
            do { id = try store.addConsolidation(recordingID: take.id, inputs: asked.inputs.map(\.id), method: asked.method, version: asked.version, result: result, error: failure, withContext: true) }
            catch { if contextToken == token { contextRetry = .failed(error.localizedDescription) }; return }
            guard contextToken == token, phase == .review else { return }
            guard let result else { contextRetry = .failed(failure ?? ""); return }
            let before = reviewState
            if let editor { editor.replace(NSRange(location: 0, length: (text as NSString).length), with: result.text) }
            consolidationID = id; fallback = false; looked = []; replacedRange = nil
            review(result.text, marks: Mark.marks(guess: result.text, transcripts: asked.inputs.map { ($0.model, $0.text ?? "") }, llm: llm))
            editor?.registerReview(before: before, after: reviewState)
            contextRetry = .used
            message = "Combined with context · \(llm)" + (combineRoute.map { " via \($0)" } ?? "")
        }
    }

    // MARK: Review: walking the marks (spec › Review)

    /// Shows a guess and its marks, with the cursor at the end.
    func review(_ guess: String, marks: [Mark]) {
        self.guess = guess; text = guess; self.marks = marks
        selection = NSRange(location: (guess as NSString).length, length: 0)
    }
    /// Finds each mark in the text: the guess with the picks so far, aligned word by word with the text. A mark is found
    /// while all its words are still there, side by side, wherever the edits around it moved them.
    private func relocate() {
        var base = guess as NSString, offset = 0, places = [NSRange](repeating: NSRange(location: 0, length: 0), count: marks.count)
        for i in marks.indices.sorted(by: { marks[$0].location < marks[$1].location }) {
            let range = NSRange(location: marks[i].location + offset, length: marks[i].length)
            guard NSMaxRange(range) <= base.length else { continue }
            let value = marks[i].picked?.text ?? base.substring(with: range)
            base = base.replacingCharacters(in: range, with: value) as NSString
            places[i] = NSRange(location: range.location, length: (value as NSString).length); offset += places[i].length - range.length
        }
        let a = Words.tokens(base as String, normalized: true), b = Words.tokens(text, normalized: true)
        var match = [Int?](repeating: nil, count: a.count)
        for pair in Words.align(a.map(\.text), b.map(\.text)) { if let r = pair.reference, let h = pair.hypothesis, a[r].text == b[h].text { match[r] = h } }
        ranges = places.map { place in
            let found = a.indices.filter { NSIntersectionRange(a[$0].range, place).length > 0 }.map { match[$0] }
            guard let first = found.first ?? nil, let last = found.last ?? nil, found.allSatisfy({ $0 != nil }), last - first == found.count - 1 else { return nil }
            return Mark.trimmed(text, NSRange(location: b[first].range.location, length: NSMaxRange(b[last].range) - b[first].range.location))
        }
    }
    /// The mark the selection is on.
    var selectedMark: Int? { selection.length > 0 ? ranges.firstIndex { $0 == selection } : nil }
    /// Marks still worth a look: neither kept nor picked, nor edited away.
    var openMarks: [Int] { marks.indices.filter { ranges[$0] != nil && marks[$0].outcome == .notLookedAt } }
    /// The marks as stored with the final: one selected and left as it was counts as kept.
    var outcomes: [Mark] {
        marks.enumerated().map { i, mark in var mark = mark; if mark.outcome == .notLookedAt, looked.contains(i) { mark.outcome = .kept }; return mark }
    }
    /// Why a mark is marked, for its ⓘ and VoiceOver.
    func why(_ mark: Mark) -> String {
        guard mark.kind == .unsure else { return "no model heard it" }
        return fallback || combiner == nil ? "the models didn’t all agree" : "the models disagreed"
    }
    /// Tab: keeps the selected mark and selects the next one still open, from the start again after the last.
    func nextMark() {
        guard phase == .review else { return }
        let current = selectedMark
        if let current, marks[current].outcome == .notLookedAt { marks[current].outcome = .kept }
        let from = NSMaxRange(selection), open = openMarks
        if let next = open.first(where: { ranges[$0]!.location >= from }) ?? open.first { select(next) }
        else if current != nil { selection = NSRange(location: from, length: 0) }
    }
    /// ⇧Tab: the mark before the selection, kept ones included.
    func previousMark() {
        guard phase == .review else { return }
        if let previous = marks.indices.last(where: { ranges[$0] != nil && marks[$0].outcome != .picked && ranges[$0]!.location < selection.location }) { select(previous) }
    }
    func select(_ index: Int) {
        if let range = ranges[index] { selection = range }
    }
    /// ⌘E, in any review state: opens What each model heard, leaving a selected mark so the list can show.
    func toggleHeard() {
        guard phase == .review else { return }
        if selectedMark != nil { selection = NSRange(location: NSMaxRange(selection), length: 0); heardOpen = true } else { heardOpen.toggle() }
    }
    /// The arrow keys: Keep, then each reading, previewed in the text.
    func moveHighlight(_ delta: Int) {
        guard phase == .review, let i = selectedMark, !marks[i].readings.isEmpty else { return }
        let next = (highlighted ?? -1) + delta
        highlighted = next < 0 ? nil : min(next, marks[i].readings.count - 1)
        let reading = highlighted.map { marks[i].readings[$0] }
        announce(reading.map { "\($0.text), \($0.sources.map(name).joined(separator: ", ")), previewed" } ?? "Keep \(marks[i].word)")
    }
    /// ⌘1–⌘9, a click on a reading, or Paste while one is previewed.
    func pick(_ reading: Int) {
        guard phase == .review, let i = selectedMark, marks[i].readings.indices.contains(reading), let range = ranges[i] else { return }
        let value = marks[i].readings[reading].text, before = reviewState
        if let editor { editor.replace(range, with: value) } else { text = (text as NSString).replacingCharacters(in: range, with: value) }
        marks[i].outcome = .picked; marks[i].picked = marks[i].readings[reading]
        let placed = ranges[i] ?? NSRange(location: range.location, length: (value as NSString).length)
        replacedRange = placed
        editor?.registerReview(before: before, after: reviewState)
        selection = NSRange(location: NSMaxRange(placed), length: 0)
        if let next = openMarks.first(where: { ranges[$0]!.location >= selection.location }) { select(next) }
    }
    private func announce(_ text: String) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    func approve() {
        guard phase == .review, !approving, contextRetry != .running, recording != nil, consolidationID != nil else { return }
        // Return pastes the text as shown, a previewed reading included.
        if let highlighted { pick(highlighted) }
        guard let recording, let consolidationID, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        approving = true; let approvedText = text, marks = outcomes
        Task {
            defer { approving = false }
            do {
                let finalID = try store.approve(recordingID: recording.id, consolidationID: consolidationID, text: approvedText, marks: marks)
                hidePanel?()
                if try await target.deliver(approvedText) {
                    do { try store.markPasted(finalID: finalID) } catch { message = "Text pasted; delivery status could not be saved. \(error.localizedDescription)" }
                    dismiss()
                } else { phase = .copied; message = "Copied. Press ⌘V where you want it."; showPanel?(target.screenFrame) }
            } catch { message = "\(error.localizedDescription) Your corrected text is kept in the review."; phase = .review; showPanel?(target.screenFrame) }
            refreshHistory()
        }
    }
    func dismiss() {
        hidePanel?(); target.restoreFocus(); phase = .idle; recording = nil; consolidationID = nil; highlighted = nil; problem = nil; pipelineID = UUID()
        target.context = nil; context = nil; asked = nil; contextRetry = .unused; contextToken = UUID(); contextTask?.cancel()
        hearing = nil; notHeardAgain = nil
    }
    private func fail(_ reason: String) {
        // A late storage failure must not leave a newly opened microphone
        // running invisibly behind the error panel.
        if phase == .starting || phase == .listening {
            captureToken = UUID()
            if let take = recording, let info = try? recorder.stop() {
                try? store.finishRecording(take.id, info: info, error: reason)
            }
        }
        message = reason; phase = .error
    }
    private var cuePlayer: AVAudioPlayer?
    func playCue(rising: Bool) async {
        // A 100 ms cue with a soft sine envelope, played completely outside capture.
        var data = Data()
        let rate = 24_000, count = 2_400
        data.append(contentsOf: Array("RIFF".utf8))
        func integer<T: FixedWidthInteger>(_ value: T) {
            var value = value.littleEndian
            withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
        }
        integer(UInt32(36 + count * 2)); data.append(contentsOf: Array("WAVEfmt ".utf8)); integer(UInt32(16))
        integer(UInt16(1)); integer(UInt16(1)); integer(UInt32(rate)); integer(UInt32(rate * 2)); integer(UInt16(2)); integer(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); integer(UInt32(count * 2))
        for index in 0..<count {
            let t = Double(index) / Double(rate)
            let frequency = rising ? 440.0 : 660.0
            let slope = rising ? 2_200.0 : -2_200.0
            let envelope = sin(.pi * Double(index) / Double(count))
            integer(Int16(sin(2 * .pi * (frequency * t + slope * t * t / 2)) * envelope * 1_200))
        }
        cuePlayer = try? AVAudioPlayer(data: data)
        cuePlayer?.play()
        try? await Task.sleep(for: .milliseconds(130))
        cuePlayer?.stop(); cuePlayer = nil
    }
}

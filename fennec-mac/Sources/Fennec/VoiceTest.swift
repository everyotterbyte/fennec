import AppKit
import AVFoundation
import Combine
import FennecKit

/// Setup's voice test: short phrases read aloud, each kept take sent to every
/// cloud model the key can use and ranked live, and the chosen models applied
/// from Results. Progress is saved after every phrase; closing the window
/// finishes later.
///
/// A tune with a voice test is the same session (spec › Tune with a voice
/// test): in English on the bundled phrases, or in another language or a mix
/// on phrases the combining LLM wrote for it, once. Its takes are in that
/// language (Mixed for a mix), asked in it, only the models that hear it are
/// ranked, and Results chooses that language's or mix's cloud models.
///
/// Record training speech is the same session over the bundled training
/// sentences: each kept take becomes an approved For-training recording whose
/// final text is the sentence, and nothing is evaluated. It adds Previous,
/// Remove, Replace and Finished (spec › Record training speech).
@MainActor
final class VoiceTest: ObservableObject {
    enum Take: Equatable { case idle, starting, recording, review(String) }
    /// What Undo ⌘Z brings back: the take just kept, discarded or removed, and the kept take a Replace set aside.
    struct Undo {
        enum Kind { case kept, discarded, removed }
        let take: Recording, info: WAVInfo?, index: Int, kind: Kind
        var over: Recording?
        var kept: Bool { kind == .kept }
    }

    @Published var session = false { didSet { updateShortcut() } }
    @Published var showingResults = false { didSet { updateShortcut(); if showingResults { message = "" } } }
    @Published private(set) var setID: String?
    @Published private(set) var kept: [String: String] = [:]
    @Published private(set) var index = 0
    /// A take that ends gives up the microphone (`Dictation.captureOwner`).
    @Published private(set) var take = Take.idle { didSet { updateShortcut(); if !recording, dictation.captureOwner === self { dictation.captureOwner = nil } } }
    @Published private(set) var levels = [Double](repeating: -60, count: 129)
    @Published private(set) var elapsed = 0.0
    @Published private(set) var info: WAVInfo?
    @Published var message = ""
    @Published var selected = Set<String>()
    @Published private(set) var spent = 0.0
    @Published private(set) var undoable: Undo?
    /// Training speech: after the last sentence, until Previous, Undo or another round.
    @Published private(set) var finished = false
    /// Training speech: the take playing, for Play's Stop.
    @Published private(set) var playing: String?
    /// Training speech: a new take was discarded over a kept one, which stays.
    @Published private(set) var note: String?
    /// Setup's live ranking of the kept phrases.
    let ranking = LiveRanking()
    /// The tune this voice test is (spec › Tuning), from its first kept take until Use these models.
    private(set) var tuneID: String?
    /// Record new takes made this set: its tune says so.
    private var freshSet = false
    /// Run again: the tune that runs its set's kept takes again on its models, and the newest answer when it started.
    private var rerun: (id: String, models: Set<String>, after: Int64?)?
    /// Only answers after this one count while the tune is one run again, so every model is asked again.
    private var after: Int64? { rerun?.id == tuneID ? rerun?.after : nil }
    /// A tune with a voice test (not Setup's): Results open by themselves once the earlier takes settle the top 4, before
    /// a new phrase is recorded, or once every phrase is kept and ranked.
    var opensResults = false
    /// This session has recorded nothing yet: only earlier takes are in the ranking.
    private var earlierOnly = false
    let dictation: Dictation
    /// The phrases; in another language, none until the combining LLM has written them.
    @Published private(set) var phrases: [TestPhrase]
    /// English's, the language another voice test is in, or `Language.mixed`.
    let language: String
    /// A mix's languages: the speaker's when it opened.
    let languages: [String]
    /// Another language: its phrases are being written, or the LLM couldn't write them (Try again).
    @Published private(set) var writing = false
    @Published private(set) var notWritten = false
    /// " in Bulgarian" for another language's voice test, " in English + Bulgarian" for a mix's, in its titles; nothing for English's.
    var inLanguage: String { language == Language.english ? "" : " in " + languageName }
    /// "Bulgarian", or a mix's "English + Bulgarian".
    var languageName: String { Language.name(language, mix: languages) }
    let training: Bool
    /// The speech models a take goes to; Setup leaves out those the key can't use.
    var speechModels: () -> [Model]
    /// The window is focused. Only then, or while a take is recording, does the shortcut record the voice test.
    var active = false { didSet { updateShortcut() } }
    private let recorder: any AudioCapture
    private let defaults: UserDefaults
    private var token = UUID()
    private var selectionEdited = false
    /// Requests sent or waiting for the app's OpenRouter limit, as "take model", and the phrases' batches still out.
    private var inFlight = Set<String>()
    private var batches = 0
    /// A batch that OpenRouter or the connection ended: nothing more is sent until Try again.
    private var halted = false
    /// A kept take's audio couldn't be prepared, so its requests weren't sent: the footer says so until Try again.
    @Published private(set) var audioError: String?
    /// Each take's audio, prepared once for all its requests.
    private var audio: [String: Task<Dictation.BatchInput, Error>] = [:]
    /// Per model, the takes it timed out on while another model answered; three drop it for this voice test.
    private var timeouts: [String: Set<String>] = [:]
    /// Models dropped this voice test: nothing more is sent to them and they leave the ranking.
    @Published private(set) var dropped = Set<String>()
    private var player: AVAudioPlayer?
    private var observation: AnyCancellable?
    private var rankingObservation: AnyCancellable?
    private var current: Recording?
    /// Recording again: the take under review, kept until the new one is done.
    private var prior: (take: Recording, info: WAVInfo?)?
    /// Training speech: where Previous started walking back; Keep and Next go on towards it.
    private var from: Int?
    /// Training speech: Record the skipped walks only the sentences without a kept take.
    private var skippedOnly = false

    /// `tune` opens that tune's own set, its mix and the tune; otherwise the language's current set.
    init(dictation: Dictation, defaults: UserDefaults = .standard, recorder: any AudioCapture = Recorder.capture(), training: Bool = false, phrases supplied: [TestPhrase]? = nil,
         language: String = Language.english, tune: TuneRecord? = nil) throws {
        self.dictation = dictation; self.defaults = defaults; self.recorder = recorder; self.training = training
        self.language = tune?.language ?? language
        languages = tune?.languages ?? (language == Language.mixed ? dictation.languages : [])
        speechModels = { [unowned dictation] in dictation.models.catalog.filter { $0.isCloud } }
        if let set = tune?.set {
            phrases = try dictation.store.recordedSetPhrases(set) ?? []
            setID = set
        } else if language != Language.english {
            // Another language's or a mix's current set is its newest, with the phrases written for it.
            let set = dictation.currentSet(language, languages: languages)
            phrases = try set.flatMap(dictation.store.recordedSetPhrases) ?? []
            setID = set
        } else if let supplied { phrases = supplied }
        else { phrases = try Self.bundled(training ? "training-set" : "test-set") }
        // A set made with other phrases (an older bundled test set) is kept; a new one starts. Order doesn't count.
        if !training, tune == nil, language == Language.english, let id = defaults.string(forKey: DefaultsKey.onboardingTestSet),
           try dictation.store.recordedSetPhrases(id)?.sorted(by: { $0.id < $1.id }) == phrases.sorted(by: { $0.id < $1.id }) { setID = id }
        if let tune { tuneID = tune.finished ? nil : tune.id; if tune.rerunOf != nil { rerun = (tune.id, Set(tune.models), tune.answersAfter) } }
        else if !training, let setID { tuneID = (try? dictation.store.tunes())?.first { !$0.finished && $0.set == setID }?.id }
        reload()
        rankingObservation = ranking.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        observation = dictation.$history.sink { [weak self] _ in DispatchQueue.main.async { training ? self?.reload() : self?.refreshResults() } }
    }

    static func bundled(_ name: String) throws -> [TestPhrase] {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json") else { throw FennecError("The \(name == "training-set" ? "training sentences" : "voice test phrases") are missing. Rebuild Fennec.") }
        return try TestPhrase.read(Data(contentsOf: url))
    }

    // MARK: Another language's phrases (spec › Languages › Phrases)

    /// The prompts that write another language's phrases and a mix's.
    static let phrasesPrompt = "voice-test-phrases", mixedPhrasesPrompt = "voice-test-mixed-phrases"
    /// Another language's or a mix's phrases, written once by the combining LLM from the bundled prompt, the language's
    /// name (or the mix's) and English's set, and kept in its test set with the LLM and prompt that wrote them. Nothing of
    /// the speaker's is sent.
    func writePhrases() {
        guard language != Language.english, phrases.isEmpty, !writing else { return }
        writing = true; notWritten = false
        Task {
            defer { writing = false }
            do {
                let example = try Self.bundled("test-set"), english = Locale(identifier: "en"), mixed = language == Language.mixed
                let named: (String, Any) = mixed ? ("languages", languages.map { Language.name($0, in: english) }) : ("language", Language.name(language, in: english))
                let prompt = mixed ? Self.mixedPhrasesPrompt : Self.phrasesPrompt
                let input = try JSONSerialization.data(withJSONObject: [named.0: named.1, "example": JSONSerialization.jsonObject(with: JSONEncoder().encode(example))], options: [.sortedKeys])
                let (answer, llm) = try await dictation.ask(instructions: Prompts.load(prompt, root: dictation.store.root), input: String(decoding: input, as: UTF8.self))
                guard let written = TestPhrase.written(answer.text, example: example) else { notWritten = true; return }
                setID = try dictation.store.createRecordedSet(name: "Voice test\(inLanguage) · \(Date().formatted(date: .abbreviated, time: .omitted))", phrases: written,
                                                             language: language, languages: languages, writtenBy: ["llm": llm, "prompt": prompt])
                phrases = written; dictation.refreshHistory(); reload()
            } catch { notWritten = true }
        }
    }

    // MARK: Takes

    var keptCount: Int { phrases.filter { kept[$0.id] != nil }.count }
    var recording: Bool { take == .starting || take == .recording }
    var done: Bool { keptCount == phrases.count }
    var phrase: TestPhrase { phrases[index] }

    func startVoiceTest() {
        guard !phrases.isEmpty else { return }
        do {
            if setID == nil && !training && language == Language.english {
                let id = try dictation.store.createRecordedSet(name: "Voice test · \(Date().formatted(date: .abbreviated, time: .omitted))", phrases: phrases)
                setID = id; defaults.set(id, forKey: DefaultsKey.onboardingTestSet); dictation.refreshHistory()
            }
            // A tune that finished (Results, then the window closed) stays on its card: this is a new one.
            if let tuneID, try dictation.store.tune(tuneID)?.finished != false { self.tuneID = nil }
            reload(); session = true; showingResults = false; message = ""; earlierOnly = keptCount > 0
            // Earlier takes are compared first: the tune starts now, with them.
            syncTune(create: true)
            if take == .idle { index = nextPending(after: -1) ?? 0 }
            evaluate()
        } catch { message = error.localizedDescription }
    }
    /// Record new takes: a new set with the same phrases becomes the current one (English's pointer moves to it), so
    /// the ranking starts again; the earlier set and its takes are kept.
    func newTakes() {
        // A set with no kept take is new already.
        guard !training, let old = setID, !recording, keptCount > 0 else { freshSet = setID != nil; return }
        do {
            let id = try dictation.store.copyRecordedSet(old, name: "Voice test\(inLanguage) · \(Date().formatted(date: .abbreviated, time: .omitted))")
            if language == Language.english { defaults.set(id, forKey: DefaultsKey.onboardingTestSet) }
            setID = id; tuneID = nil; freshSet = true
            leaveReview(); current = nil; prior = nil; undoable = nil; message = ""; index = 0; finished = false
            levels = [Double](repeating: -60, count: 129); elapsed = 0
            audio = [:]; audioError = nil; timeouts = [:]; dropped = []; selectionEdited = false; selected = []
            dictation.refreshHistory(); reload()
        } catch { message = error.localizedDescription }
    }
    /// Start over…: Setup's unfinished tune is removed and new takes begin; the earlier set and its takes are kept.
    func startOver() {
        guard !training, !recording else { return }
        if let tuneID { try? dictation.store.removeTune(tuneID); dictation.refreshTunes() }
        newTakes()
    }
    func pause() {
        if take == .recording || take == .starting { stop() }
        session = false
    }
    func toggleRecording() {
        switch take {
        case .idle, .review: record()
        case .starting, .recording: stop()
        }
    }
    func record() {
        earlierOnly = false
        guard training || setID != nil, dictation.phase == .idle else { message = "Finish your dictation before recording \(training ? "training speech" : "the voice test")."; return }
        // One take holds the microphone at a time, whichever window it is in.
        guard dictation.captureOwner == nil || dictation.captureOwner === self else { message = "Finish the recording in the other window first."; return }
        if case .review = take {
            // Recording again keeps the take under review until the new one is done, so Cancel brings it back.
            prior = current.map { ($0, info) }
        } else { guard take == .idle else { return }; prior = nil }
        undoable = nil; note = nil; stopPlaying()
        let phrase = phrase
        // Claimed before the permission is asked, so no other window starts a take meanwhile.
        dictation.captureOwner = self
        current = nil; take = .starting; info = nil; message = ""; elapsed = 0; levels = [Double](repeating: -60, count: 129)
        let token = UUID(); self.token = token
        Task {
            let allowed = await recorder.requestAccess()
            guard self.token == token else { return }
            guard allowed else { restorePrior(); message = "Allow microphone access in System Settings → Privacy & Security → Microphone."; return }
            do {
                let mic = try recorder.microphone()
                let recording = try setID.map { try dictation.store.beginTestTake(set: $0, phrase: phrase, microphone: mic) }
                    ?? dictation.store.beginRecording(microphone: mic, targetName: "Training speech", targetBundleID: Store.trainingSpeech)
                current = recording
                if defaults.object(forKey: DefaultsKey.soundCues) as? Bool ?? true { await dictation.playCue(rising: true) }
                guard self.token == token else { try? dictation.store.markCancelled(recording.id); return }
                try recorder.start(destination: dictation.store.url(for: recording.path), inputUID: mic.uid, onLevel: { [weak self = self] level in
                    Task { @MainActor in
                        guard let self, self.token == token, self.take == .starting || self.take == .recording else { return }
                        self.take = .recording; self.elapsed = level.elapsed
                        self.levels.removeFirst(); self.levels.append(level.db)
                    }
                }, onError: { [weak self = self] error in Task { @MainActor in guard let self, self.token == token else { return }; self.captureFailed(error) } })
            } catch { captureFailed(error.localizedDescription) }
        }
    }
    func stop() {
        guard take == .starting || take == .recording else { return }
        guard let id = current?.id else { token = UUID(); restorePrior(); return }
        token = UUID()
        do {
            guard let info = try stopCapture() else { try dictation.store.markCancelled(id); restorePrior(); return }
            try dictation.store.finishRecording(id, info: info)
            // The new take replaces the one recorded again, which is rejected; its audio is kept.
            if let prior { try dictation.store.markCancelled(prior.take.id); self.prior = nil }
            self.info = info; take = .review(id)
            if defaults.object(forKey: DefaultsKey.soundCues) as? Bool ?? true { Task { await dictation.playCue(rising: false) } }
        } catch { take = .idle; message = "\(error.localizedDescription) The audio is kept." }
    }
    /// Esc while recording: the take is kept, marked cancelled, and never scored.
    func cancelTake() {
        guard take == .starting || take == .recording else { return }
        token = UUID()
        if let id = current?.id {
            do {
                if let info = try stopCapture() { try dictation.store.finishRecording(id, info: info, status: .cancelled) }
                try dictation.store.markCancelled(id)
            } catch { message = "\(error.localizedDescription) The audio is kept." }
        }
        restorePrior()
    }
    /// Back to the take that was being recorded again, or to no take.
    private func restorePrior() {
        if let prior { current = prior.take; info = prior.info; take = .review(prior.take.id); self.prior = nil } else { take = .idle }
    }
    private func captureFailed(_ reason: String) {
        token = UUID()
        if let id = current?.id, let info = try? stopCapture() { try? dictation.store.finishRecording(id, info: info, status: .cancelled, error: reason) }
        restorePrior(); message = reason
    }
    /// Only the take that holds the microphone stops it.
    private func stopCapture() throws -> WAVInfo? { dictation.captureOwner === self ? try recorder.stop() : nil }
    func keep() {
        guard case .review(let id) = take, !revisiting else { return }
        do {
            var kept = current.map { Undo(take: $0, info: info, index: index, kind: .kept) }
            if training {
                // Replace: the kept take is set aside first, and Undo keeps it again.
                kept?.over = replacing
                if let over = kept?.over { try dictation.store.unkeepTrainingTake(over.id) }
                try dictation.store.keepTrainingTake(id, text: phrase.text); dictation.refreshHistory()
            } else { try dictation.store.keepTestTake(id) }
            reload(); leaveReview(); undoable = kept
            if training { onward(); return }
            index = nextPending(after: index) ?? index
            evaluate()
        } catch { message = error.localizedDescription }
    }
    /// Discard Esc: the take is set aside (cancelled), its audio kept, and Undo brings it back.
    func discard() {
        guard case .review(let id) = take, !revisiting else { return }
        do {
            try dictation.store.markCancelled(id)
            // Over a kept take, Discard goes back to the kept take, which stays.
            if let over = replacing { stopPlaying(); current = over; info = nil; take = .review(over.id); note = "New take discarded. The kept take stays."; return }
            undoable = current.map { Undo(take: $0, info: info, index: index, kind: .discarded) }; leaveReview()
        } catch { message = error.localizedDescription }
    }
    /// Undo ⌘Z: the take just kept or discarded is under review again; a removed one is kept again.
    func undo() {
        guard take == .idle, let undoable else { return }
        do {
            switch undoable.kind {
            case .kept where training:
                try dictation.store.unkeepTrainingTake(undoable.take.id)
                if let over = undoable.over { try dictation.store.keepTrainingTake(over.id, text: phrases[undoable.index].text) }
                dictation.refreshHistory(); reload()
            case .kept: try dictation.store.unkeepTestTake(undoable.take.id); reload()
            case .removed: try dictation.store.keepTrainingTake(undoable.take.id, text: phrases[undoable.index].text); dictation.refreshHistory(); reload()
            case .discarded: break
            }
            finished = false
            index = undoable.index; current = undoable.take; info = undoable.info; take = .review(undoable.take.id)
            self.undoable = nil
        } catch { message = error.localizedDescription }
    }
    /// A take this quiet is recorded again on Return, so a stray Return can't keep it.
    var quiet: Bool { info.map { $0.peakDB < -45 } ?? false }
    /// Play P, or Play kept ⇧P over a kept take; pressing it again while it plays stops it.
    func play(kept: Bool = false) {
        guard case .review(let id) = take, let current, current.id == id, let take = kept ? replacing : current else { return }
        if playing == take.id { return stopPlaying() }
        do {
            player?.stop(); player = try AVAudioPlayer(contentsOf: dictation.store.url(for: take.path)); player?.play(); playing = take.id
            let duration = player?.duration ?? 0
            Task { try? await Task.sleep(for: .seconds(duration)); if playing == take.id, player?.isPlaying != true { playing = nil } }
        } catch { message = error.localizedDescription }
    }
    private func stopPlaying() { player?.stop(); playing = nil }
    func back() { guard take == .idle || isReviewing else { return }; leaveReview(); index = max(0, index - 1) }
    func skip() {
        guard take == .idle else { return }
        undoable = nil
        if training { onward() } else { index = nextPending(after: index) ?? min(phrases.count - 1, index + 1) }
    }
    private var isReviewing: Bool { if case .review = take { return true }; return false }
    private func leaveReview() { stopPlaying(); take = .idle; info = nil; note = nil }
    private func nextPending(after position: Int) -> Int? {
        let order = Array(phrases.indices.dropFirst(position + 1)) + Array(phrases.indices.prefix(max(0, position + 1)))
        return order.first { kept[phrases[$0].id] == nil }
    }
    private func reload() {
        guard training else {
            kept = (setID.flatMap { try? dictation.store.keptTestTakes(set: $0) }) ?? [:]
            syncTune(create: session)
            return refreshResults()
        }
        // A sentence is kept in this round once it has more kept takes than the round's number: the least-read sentence's
        // count the first time, then the most-read one's at Record another round. A finished round stays finished.
        let (counts, newest) = sentenceTakes()
        let round = defaults.object(forKey: DefaultsKey.trainingRound) as? Int ?? phrases.map { counts[$0.text] ?? 0 }.min() ?? 0
        defaults.set(round, forKey: DefaultsKey.trainingRound)
        let current = Dictionary(uniqueKeysWithValues: phrases.filter { (counts[$0.text] ?? 0) > round }.map { ($0.id, newest[$0.text]!) })
        if current != kept { kept = current }
    }
    /// The tune's items are the kept takes. In a session, a kept take starts one: the first in a new set, or the earlier
    /// takes once a session on them starts.
    private func syncTune(create: Bool) {
        guard let setID, tuneID != nil || create && !kept.isEmpty else { return }
        do {
            if tuneID == nil {
                tuneID = try dictation.store.createTune(language: language, languages: languages, source: .voiceTest, set: setID, newTakes: freshSet, models: rankingModels.map(\.id))
                freshSet = false
            }
            // Compared once every model has answered: the takes the ranking holds.
            if let tuneID { try dictation.store.setTuneItems(tuneID, recordings: kept.values.filter(ranking.scored.contains)) }
            dictation.refreshTunes()
        } catch { message = error.localizedDescription }
    }
    private func updateShortcut() {
        let wants = recording || active && session && !showingResults
        // The voice test and training speech share the shortcut: a take recording in the other window keeps it.
        if let owner = dictation.shortcutOwner, owner !== self, owner.recording || !wants { return }
        dictation.shortcutOwner = wants ? self : nil
    }
    /// The window closed: a running take is stopped and saved for review later, and the next opening starts at the introduction.
    func close() {
        if take == .starting || take == .recording { stop() }
        // Closing on Results is Not now: the finished tune stays on its card.
        if showingResults { tuneID = nil }
        stopPlaying(); active = false; session = false; showingResults = false
    }

    // MARK: Training speech

    /// The sentence's kept take in this round.
    func keptTake(_ index: Int) -> Recording? { kept[phrases[index].id].flatMap { id in dictation.history.first { $0.id == id } } }
    /// The take under review is the sentence's kept take, opened again with Previous.
    var revisiting: Bool { training && take == .review(kept[phrase.id] ?? "") }
    /// The kept take a new take under review would replace.
    var replacing: Recording? {
        guard training, case .review(let id) = take, let over = keptTake(index), over.id != id else { return nil }
        return over
    }
    /// Opens: Finished when every sentence of the round is kept, else the first sentence without a kept take.
    func startTraining() {
        startVoiceTest()
        finished = done && take == .idle
    }
    /// Previous B: the sentence before, with its kept take to review.
    func previous() {
        guard training, index > 0 || finished, take == .idle || revisiting else { return }
        undoable = nil; leaveReview()
        if finished { finished = false; from = phrases.count } else { from = from ?? index; index -= 1 }
        if let kept = keptTake(index) { current = kept; take = .review(kept.id) }
    }
    /// Next ↩ on a kept take opened with Previous.
    func next() { guard revisiting else { return }; undoable = nil; leaveReview(); onward() }
    /// Remove ⌘⌫ on a kept take: set aside at once, and Undo keeps it again.
    func remove() {
        guard revisiting, let current else { return }
        do {
            try dictation.store.unkeepTrainingTake(current.id); dictation.refreshHistory(); reload()
            leaveReview(); undoable = Undo(take: current, info: nil, index: index, kind: .removed)
        } catch { message = error.localizedDescription }
    }
    /// Record the N skipped: walks only the sentences without a kept take.
    func recordSkipped() {
        guard finished, let first = phrases.indices.first(where: { kept[phrases[$0].id] == nil }) else { return }
        finished = false; undoable = nil; skippedOnly = true; from = nil; index = first
    }
    /// Record another round…: a new round starts at the first sentence, from the introduction.
    func anotherRound() {
        guard finished else { return }
        let counts = sentenceTakes().counts
        defaults.set(phrases.map { counts[$0.text] ?? 0 }.max() ?? 0, forKey: DefaultsKey.trainingRound)
        reload(); finished = false; undoable = nil; skippedOnly = false; from = nil; index = 0; session = false
    }
    /// Kept takes per sentence text, counted from the final texts, and the newest one's recording.
    private func sentenceTakes() -> (counts: [String: Int], newest: [String: String]) {
        var counts: [String: Int] = [:], newest: [String: String] = [:]
        for take in dictation.history where take.isTrainingSpeech && take.status == .approved {
            guard let text = take.finalText else { continue }
            counts[text, default: 0] += 1; if newest[text] == nil { newest[text] = take.id }
        }
        return (counts, newest)
    }
    /// After a sentence: the next one, or back towards where Previous started (showing a kept take on the way); after
    /// the last sentence, Finished.
    private func onward() {
        var next = index + 1
        if skippedOnly { while next < phrases.count, kept[phrases[next].id] != nil { next += 1 } }
        guard next < phrases.count else { finished = true; from = nil; skippedOnly = false; return }
        index = next
        if let from, next < from, let kept = keptTake(next) { current = kept; info = nil; take = .review(kept.id) }
        else if let from, next >= from { self.from = nil }
    }

    // MARK: Evaluation and results

    /// Kept takes go to every cloud model with a key, each phrase's models as one batch, oldest phrase first, all at once
    /// through the app's OpenRouter limit, so no phrase waits behind another phrase's slow model. A model has 15 seconds
    /// on a phrase once its request is out. Failures are not retried
    /// automatically, so one failing provider cannot repeat on every phrase; Try again asks again what has failed
    /// when it is pressed.
    func evaluate(retry: Bool = false) {
        guard let setID else { return }
        if retry { audioError = nil }
        let cloud = Set(rankingModels.map(\.id)).subtracting(dropped)
        guard !cloud.isEmpty, let takes = try? dictation.store.testRecordings(sets: [setID]),
              let plan = try? dictation.backfillPlan(takes, selected: cloud, retry: retry, after: after) else { return }
        let jobs = plan.jobs.map { job in (job.take, job.models.filter { !inFlight.contains("\(job.take.id) \($0.id)") && wanted(job.take, $0) }) }.filter { !$0.1.isEmpty }
        guard !jobs.isEmpty else { return }
        // A key problem is asked again with new requests; a 402 or 401 sets it back.
        dictation.askKeyAgain(); halted = false
        // The kept takes, newest first, in the order they were recorded even within a second.
        let age = Dictionary(uniqueKeysWithValues: takes.enumerated().map { ($1.id, -$0) })
        for (take, models) in jobs.sorted(by: { age[$0.0.id, default: .max] < age[$1.0.id, default: .max] }) {
            inFlight.formUnion(models.map { "\(take.id) \($0.id)" }); batches += 1
            Task { await send(take, models); batches -= 1 }
        }
    }
    /// Seconds a model has to answer a phrase once its request is out, retries included.
    var deadline = 15.0
    var evaluating: Bool { batches > 0 }
    private func send(_ take: Recording, _ models: [Model]) async {
        // Each model can be asked again as soon as its answer is in.
        defer { inFlight.subtract(models.map { "\(take.id) \($0.id)" }) }
        do {
            let input = try await prepared(take)
            // Undo, Discard, a drop or a halt before a request goes: not sent.
            if try await dictation.transcribe(models, input: input, deadline: deadline, language: language, wanted: { @MainActor [weak self] model in self.map { !$0.halted && $0.wanted(take, model) } ?? false },
                                              each: { transcript, _ in inFlight.remove("\(take.id) \(transcript.model)"); refreshResults() }) { halted = true }
        } catch { if kept.values.contains(take.id) { audioError = error.localizedDescription }; return }
        countTimeouts(take)
        refreshResults()
    }
    /// Still worth sending: its take kept, its model not dropped and one the current key can use.
    private func wanted(_ take: Recording, _ model: Model) -> Bool {
        kept.values.contains(take.id) && !dropped.contains(model.id) && rankingModels.contains { $0.id == model.id }
    }
    /// A take's audio, prepared once for all its requests; a failure is forgotten, so Try again prepares it again.
    private func prepared(_ take: Recording) async throws -> Dictation.BatchInput {
        let task = audio[take.id] ?? Task { try await dictation.prepare(take) }
        audio[take.id] = task
        do { return try await task.value } catch { audio[take.id] = nil; throw error }
    }
    /// A timeout counts on a take another model answered, so OpenRouter being slow for everyone drops no one. The third
    /// drops the model, for the rest of this voice test, but never the last model left.
    private func countTimeouts(_ take: Recording) {
        guard let results = try? dictation.store.testResults([take], after: after).first?.results, results.values.contains(where: { $0.text != nil }) else { return }
        for (model, result) in results where result.timedOut { timeouts[model, default: []].insert(take.id) }
        for model in rankingModels.map(\.id) where !dropped.contains(model) && timeouts[model, default: []].count >= 3 {
            guard rankingModels.count - dropped.count > 1 else { break }
            dropped.insert(model)
        }
        selected.subtract(dropped)
    }
    // MARK: Setup's live ranking

    var standing: VoiceRanking.Standing { ranking.standing }
    var running: Set<String> { ranking.running }
    var failed: [String] { ranking.failed }
    var stalled: Set<String> { ranking.stalled }
    var unreachable: Bool { ranking.unreachable }
    var unscored: Int { ranking.unscored }
    /// Kept phrases not in the ranking yet, oldest first: how much of each has every model's answer.
    var queue: [LiveRanking.Pending] { ranking.queue }
    /// The cloud models the key can use that hear the test's language.
    var rankingModels: [Model] {
        let only = rerun?.id == tuneID ? rerun?.models : nil
        return speechModels().filter { dictation.models.isReady($0) && $0.hears(language, speaker: languages) && only?.contains($0.id) != false }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func refreshResults() {
        spent = (setID.flatMap { try? dictation.store.cost(set: $0, after: after) }) ?? 0
        ranking.refresh(Array(((setID.flatMap { try? dictation.store.testResults(set: $0, after: after) }) ?? []).reversed()), models: rankingModels.filter { !dropped.contains($0.id) }) { [weak self] in
            self?.syncTune(create: false)
            self?.openResultsWhenDone()
            // Results follow the newest top 4 until the ticks are edited.
            guard let self, showingResults, !selectionEdited else { return }
            selected = Set(standing.top)
        }
    }
    /// Results open by themselves (`opensResults`): the earlier takes settled the top 4, or no phrase is left to record,
    /// once every kept take is ranked and nothing is under review.
    private func openResultsWhenDone() {
        guard opensResults, session, !showingResults, take == .idle, standing.phrases > 0, ranking.scored.count == keptCount else { return }
        // Run again ranks only its kept takes.
        if earlierOnly && standing.settled || done || after != nil { showResults() }
    }
    /// The ranking footer's trouble: OpenRouter out of reach, the key rejected or out of credit, a phrase whose audio
    /// couldn't be prepared, or models that failed for good on the newest phrase.
    var trouble: String? {
        if unreachable {
            switch dictation.keyProblem {
            case .rejected: return "OpenRouter didn’t accept this key."
            case .noCredit: return "Your OpenRouter credit has run out."
            default: return "Can’t reach OpenRouter."
            }
        }
        if let audioError { return "A phrase couldn’t be sent: \(audioError)" }
        guard !failed.isEmpty else { return nil }
        // The models are marked failed in the list, so the footer stays one line however long their names are.
        return "\(failed.count == 1 ? "1 model" : "\(failed.count) models") didn’t answer phrase \(keptCount)."
    }
    /// The ranking is being computed.
    var rankingPending: Bool { ranking.pending }
    /// That's enough: Results, starting from the top 4 unless the choice was edited. The tune finishes, not used yet.
    func showResults() {
        if !selectionEdited { selected = Set(standing.top) }
        showingResults = true
        if let tuneID, standing.phrases > 0 { try? dictation.store.finishTune(tuneID, standing: standing, inUse: inUse, prices: dictation.prices(standing.order)); dictation.refreshTunes() }
    }
    /// Record more phrases: the same tune goes on.
    func recordMore() {
        showingResults = false
        if let tuneID { try? dictation.store.unfinishTune(tuneID); dictation.refreshTunes() }
    }
    /// Not now: the finished tune's recommendation waits on its card, and a later voice test is a new tune.
    func leaveResults() { showingResults = false; tuneID = nil }
    func chooseTop() { selectionEdited = true; selected = Set(standing.top) }

    func setSelected(_ id: String, _ on: Bool) {
        selectionEdited = true
        if on { selected.insert(id) } else { selected.remove(id) }
    }
    /// Turns on exactly the selected cloud models; local and fine-tuned choices are unchanged. Another language's are
    /// that language's cloud models.
    /// False, with the reason in `message`, when a selected model could not come on.
    /// The tune finishes as used, with its Results and the models in use before.
    @discardableResult func applySelection() -> Bool {
        selectionEdited = true
        selected.subtract(dropped)
        let before = (tuneID.flatMap { try? dictation.store.tune($0) }).flatMap { $0.finished ? $0.inUse : nil } ?? inUse
        let off = dictation.useCloud(selected, for: language, mix: languages)
        message = off.isEmpty ? "" : "Not turned on, because a working key is missing in Cloud: \(ListFormatter.localizedString(byJoining: off))."
        guard off.isEmpty else { return false }
        endTune(before: before, used: true)
        return true
    }
    /// The cloud models in use for the test's language.
    var inUse: [String] { dictation.cloudInUse(language) }
    /// End on its card: once the ranking has every kept take, it finishes, not used, or before 10 phrases is removed.
    func end() async {
        if session { pause() }
        refreshResults()
        while ranking.pending { await ranking.task?.value }
        endTune(used: false)
    }
    /// Finishes the tune with the ranking so far, as used or not; before 10 phrases one not used is removed.
    func endTune(before: [String]? = nil, used: Bool) {
        guard let tuneID else { return }
        do {
            if used || standing.canStop {
                try dictation.store.finishTune(tuneID, standing: standing, inUse: before ?? inUse, prices: dictation.prices(standing.order))
                if used { try dictation.store.useTune(tuneID) }
            } else { try dictation.store.removeTune(tuneID) }
            self.tuneID = nil; dictation.refreshTunes()
        } catch { message = error.localizedDescription }
    }
}

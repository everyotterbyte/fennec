import AppKit
import FennecKit
import SwiftUI

// MARK: Gallery

#if DEBUG
/// `Fennec --gallery <dir>` renders every component in light, dark and Increase Contrast to PNGs, and nothing else.
/// A windowless hosting view draws them, because ImageRenderer can't draw AppKit controls (the spinner) and
/// lays out `accessibilityFocused` wrongly. The system can't be put in Increase Contrast, so only Fennec's tokens follow it.
enum Gallery {
    @MainActor static func render(to directory: URL) throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { scratches.forEach { try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent($0)); UserDefaults.standard.removePersistentDomain(forName: $0) } }
        let models = try Models.bundled()
        let setup = try setupScreens(models: models) + languageScreens(models: models) + tuneScreens(models: models), panel = try panelStates(), window = try windowScreens(), modelScreens = try modelsScreens()
        let train = try trainScreens()
        // The window's screens come last: their lists make rows on later run-loop passes, which would move the panel's text.
        for windows in [false, true] { for (name, dark, increased) in [("light", false, false), ("dark", true, false), ("light-increased-contrast", false, true), ("dark-increased-contrast", true, true)] {
            // Ruby's colours are its own, so Increase Contrast doesn't change it; Setup's screens are drawn light and dark,
            // Train's in Increase Contrast too.
            let parts: [(String, () -> AnyView)] = [("components", { AnyView(Sheet(models: models)) })] + train + (increased ? [] : [("ruby", { AnyView(ruby) })] + setup + panel + window + modelScreens)
            for (part, make) in parts where part.hasPrefix("window-") == windows {
                let view = make()
                let host = NSHostingView(rootView: view.frame(width: part.hasPrefix("window-") ? 1_000 : 880).background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, dark ? .dark : .light).environment(\.increasedContrast, increased).environment(\.stillRuby, true).modifier(FennecTheme()))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame.size = host.fittingSize
                host.layoutSubtreeIfNeeded()
                // Lists and tables make their rows in a window, on the next pass.
                let offscreen = part.hasPrefix("window-") ? NSWindow(contentRect: host.bounds, styleMask: .borderless, backing: .buffered, defer: false) : nil
                if let offscreen {
                    offscreen.appearance = host.appearance; offscreen.contentView = host
                    RunLoop.main.run(until: Date().addingTimeInterval(0.2)); host.layoutSubtreeIfNeeded()
                }
                defer { offscreen?.contentView = nil }
                guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw FennecError("Could not render the \(part) gallery.") }
                host.cacheDisplay(in: host.bounds, to: image)
                // In sRGB, so the PNG holds the tokens' and Ruby's exact values rather than Generic RGB conversions of them.
                guard let png = image.converting(to: .sRGB, renderingIntent: .default)?.representation(using: .png, properties: [:]) else { throw FennecError("Could not render the \(part) gallery.") }
                try png.write(to: directory.appendingPathComponent("\(part)-\(name).png"))
            }
        } }
    }
    /// The fixtures' data folders and preferences, removed once the PNGs are written.
    @MainActor private static var scratches: [String] = []
    /// An empty data folder, and preferences of its own.
    @MainActor private static func scratch() -> (root: URL, defaults: UserDefaults) {
        let name = "fennec-gallery-\(UUID().uuidString)"
        scratches.append(name)
        return (FileManager.default.temporaryDirectory.appendingPathComponent(name), UserDefaults(suiteName: name)!)
    }
    private static let microphone = Microphone(uid: "gallery", name: "MacBook Pro Microphone")
    /// Finishes a take of `seconds` with its processed audio, without writing any audio.
    @MainActor private static func finish(_ store: Store, _ take: Recording, seconds: Double) throws -> Int64 {
        try store.finishRecording(take.id, info: WAVInfo(sampleRate: 16_000, frames: UInt64(seconds * 16_000), peakDB: -6, rmsDB: -20, clipped: false))
        return try store.addProcessed(recordingID: take.id, path: take.path, result: ProcessedAudio(duration: seconds, pausesShortened: 0, noSpeech: false))
    }
    /// `text` as a model heard it: about `percent` of its words become "um", the same ones for the same `seed` and take.
    private static func misheard(_ text: String, seed: Int, take i: Int, percent: Int) -> String {
        text.split(separator: " ").enumerated().map { w, word in
            var x = UInt64(truncatingIfNeeded: seed &* 2_654_435_761 ^ w &* 40_503 ^ i &* 97 ^ 0x5bd1); x ^= x >> 13; x &*= 0x5bd1_e995; x ^= x >> 15
            return Int(x % 100) < percent ? "um" : String(word)
        }.joined(separator: " ")
    }
    private static func testPhrases() throws -> [TestPhrase] {
        guard let url = Bundle.module.url(forResource: "test-set", withExtension: "json") else { throw FennecError("The voice test phrases are missing.") }
        return try TestPhrase.read(Data(contentsOf: url))
    }
    /// The catalog with every cloud model on a provider with no Keychain entry, so the gallery never reads a real key.
    private static func offline(_ models: [Model]) -> [Model] {
        models.map { model in var model = model; if model.isCloud { model.provider = "fennec-gallery" }; return model }
    }
    /// Setup's screens in the 880 × 720 window, on an empty data folder that is removed afterwards, with no key and no requests.
    /// The voice test has 19 kept phrases whose transcripts are made up: each model mishears its own share of words, and the
    /// last model didn't answer the newest phrase. Each closure sets the state its screen shows. The explainer is a web page,
    /// which this renderer can't draw.
    @MainActor private static func setupScreens(models: [Model]) throws -> [(String, () -> AnyView)] {
        let (root, defaults) = scratch(), fresh = scratch().defaults
        let entries = offline(models), store = try Store(root: root), cloud = entries.filter { $0.isCloud }
        let dictation = try Dictation(store: store, models: Models(root: root, entries: entries, defaults: defaults, prepareAtLaunch: false), defaults: defaults)
        for model in cloud { dictation.models.states[model.id] = "Ready" }
        let phrases = try testPhrases(), set = try store.createRecordedSet(name: "Voice test", phrases: phrases)
        defaults.set(set, forKey: DefaultsKey.onboardingTestSet)
        for (i, phrase) in phrases.prefix(19).enumerated() {
            let take = try store.beginTestTake(set: set, phrase: phrase, microphone: microphone), processed = try finish(store, take, seconds: 4)
            for (k, model) in cloud.enumerated() {
                let failed = i == 18 && k == cloud.count - 1
                _ = try store.addTranscript(recordingID: take.id, processedID: processed, model: model.id, text: failed ? nil : misheard(phrase.text, seed: k, take: i, percent: 7 + 3 * (k % 8)),
                                            error: failed ? "Provider unavailable" : nil, startedAt: "gallery", latency: 0.8 + Double(k % 5) * 0.4, cost: (model.pricePerMinute ?? 0.004) * 4 / 60)
            }
            try store.keepTestTake(take.id)
        }
        dictation.readKey = { _ in nil }
        let setup = Setup(dictation: dictation, defaults: defaults, writeKey: { _, _ in }, check: { _, _ in .init(status: .offline) })
        let empty = try VoiceTest(dictation: dictation, defaults: fresh), voiceTest = try VoiceTest(dictation: dictation, defaults: defaults)
        for test in [empty, voiceTest] { test.refreshResults() }
        let training = try VoiceTest(dictation: dictation, defaults: defaults, training: true)
        for _ in 0..<600 where voiceTest.rankingPending { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        func screen(_ step: Setup.Step, _ test: VoiceTest? = nil, _ prepare: @escaping () -> Void = {}) -> () -> AnyView {
            { prepare(); setup.step = step; return AnyView(SetupView(setup: setup, voiceTest: test ?? voiceTest, training: training, dictation: dictation).frame(width: 880, height: 720)) }
        }
        func key(_ status: OpenRouterKey.Status?) -> () -> Void {
            { setup.key = status == nil ? "" : "sk-or-v1-9f2c4be17d03a58e6c2f19b7d4a0e5c83f61a71e"; setup.checking = false; setup.keyStatus = status }
        }
        return [
            ("setup-1-key", screen(.key, nil, key(nil))), ("setup-1-key-works", screen(.key, nil, key(.works(left: 18.4)))),
            ("setup-1-key-rejected", screen(.key, nil, key(.rejected))), ("setup-1-key-no-luna-or-haiku", screen(.key, nil, key(.noCombiner))),
            ("setup-2-voice-test", screen(.voiceTest, empty)),
            ("setup-2-voice-test-after-a-break", screen(.voiceTest) { voiceTest.session = false; voiceTest.showingResults = false }),
            ("setup-2-recording", screen(.voiceTest) { voiceTest.session = true; voiceTest.showingResults = false; voiceTest.skip() }),
            ("setup-2-results", screen(.voiceTest) { voiceTest.session = true; voiceTest.showResults() }),
            ("setup-3-your-model", screen(.yourModel) { setup.recordTraining = false; setup.recording = false }),
            ("setup-3-record-training", screen(.yourModel) { setup.recording = true; training.pause() }),
            ("setup-3-record-training-session", screen(.yourModel) { setup.recording = true; training.startTraining() }),
            ("setup-4-done", screen(.done))
        ]
    }
    /// The voice test in Bulgarian, on the catalog's cloud models that hear it: its first Introduction with the phrases
    /// written, the same with no model the key can use that hears it, with no key saved, and Results after 19 kept phrases whose made-up transcripts each model
    /// mishears in its own share. The phrases are English's, saved as Bulgarian's: no screen here shows their text.
    @MainActor private static func languageScreens(models: [Model]) throws -> [(String, () -> AnyView)] {
        let (root, defaults) = scratch(), entries = offline(models), cloud = entries.filter { $0.isCloud && $0.hears("bg") }
        let dictation = try Dictation(store: Store(root: root), models: Models(root: root, entries: entries, defaults: defaults, prepareAtLaunch: false), defaults: defaults), store = dictation.store
        for model in entries where model.isCloud { dictation.models.states[model.id] = "Ready" }
        let phrases = try testPhrases(), set = try store.createRecordedSet(name: "Voice test in Bulgarian", phrases: phrases, language: "bg")
        let other = try Dictation(store: Store(root: scratch().root), models: dictation.models, defaults: defaults)
        let unkeyed = try Dictation(store: Store(root: scratch().root), models: dictation.models, defaults: defaults)
        // Nothing is ever asked of an LLM; no key is saved for the last.
        for d in [dictation, other, unkeyed] { d.combiningOverride = { _, _, _ in throw FennecError("The gallery asks no LLM.") }; d.keyChecked(.works(left: nil)) }
        unkeyed.readKey = { _ in nil }; unkeyed.checkKey()
        _ = try other.store.createRecordedSet(name: "Voice test in Bulgarian", phrases: phrases, language: "bg")
        let fresh = try VoiceTest(dictation: other, defaults: defaults, language: "bg"), noKey = try VoiceTest(dictation: unkeyed, defaults: defaults, language: "bg")
        for (i, phrase) in phrases.prefix(19).enumerated() {
            let take = try store.beginTestTake(set: set, phrase: phrase, microphone: microphone), processed = try finish(store, take, seconds: 4)
            for (k, model) in cloud.enumerated() {
                _ = try store.addTranscript(recordingID: take.id, processedID: processed, model: model.id, text: misheard(phrase.text, seed: k, take: i, percent: 7 + 3 * (k % 8)), error: nil,
                                            startedAt: "gallery", latency: 0.8 + Double(k % 5) * 0.4, cost: (model.pricePerMinute ?? 0.004) * 4 / 60, language: "bg")
            }
            try store.keepTestTake(take.id)
        }
        let results = try VoiceTest(dictation: dictation, defaults: defaults, language: "bg"), none = try VoiceTest(dictation: other, defaults: defaults, language: "bg")
        none.speechModels = { entries.filter { $0.isCloud && !$0.hears("bg") } }
        for test in [fresh, results, none] { test.refreshResults() }
        for _ in 0..<600 where results.rankingPending { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        func screen(_ test: VoiceTest, _ prepare: @escaping () -> Void = {}) -> () -> AnyView {
            { prepare(); return AnyView(VoiceTestStep(voiceTest: test, dictation: test.dictation).frame(width: 880, height: 720)) }
        }
        return [("voice-test-bg-1-introduction", screen(fresh)), ("voice-test-bg-1-no-model", screen(none)), ("voice-test-bg-1-no-key", screen(noKey)),
                ("voice-test-bg-2-results", screen(results) { results.session = true; results.showResults() })]
    }
    /// Tune on 24 dictations of the test phrases, by four cloud models in use that heard each one as it was dictated.
    /// Start, Models to compare and Comparing share a data folder where the other models heard the 11 Tune sends first and
    /// never answer the next five, out as pills; Results has its own, where they heard all 24, once Tune stops by itself. The last of them
    /// didn't answer the newest dictation it heard.
    @MainActor private static func tuneScreens(models: [Model]) throws -> [(String, () -> AnyView)] {
        let entries = offline(models), cloud = entries.filter { $0.isCloud }, phrases = try testPhrases()
        let inUse = ["openrouter:assemblyai/universal-3-5-pro", "openrouter:mai-transcribe-2", "openrouter:mistralai/voxtral-small-24b-2507-stt", "openrouter:elevenlabs/scribe-v2"]
        let others = cloud.enumerated().filter { !inUse.contains($0.element.id) }
        func tune(heard: Int) throws -> (Tune, Tune) {
            let (root, defaults) = scratch()
            defaults.set(inUse, forKey: DefaultsKey.enabledModels)
            let dictation = try Dictation(store: Store(root: root), models: Models(root: root, entries: entries, defaults: defaults, prepareAtLaunch: false), defaults: defaults), store = dictation.store
            for model in cloud { dictation.models.states[model.id] = "Ready" }
            dictation.keyChecked(.works(left: nil))
            // The models never answer, so Comparing stays on the dictation after the last one they heard.
            dictation.inferenceOverride = { _, _, _ in try await Task.sleep(for: .seconds(3_600)); throw CancellationError() }
            for i in 0..<24 {
                let take = try store.beginRecording(microphone: microphone, targetName: "Notes", targetBundleID: "gallery"), text = phrases[i % phrases.count].text
                let processed = try finish(store, take, seconds: 50)
                let ids = try cloud.enumerated().filter { inUse.contains($0.element.id) }.map { k, model in
                    try store.addTranscript(recordingID: take.id, processedID: processed, model: model.id, text: misheard(text, seed: k, take: i, percent: 7 + 3 * (k % 8)), error: nil, startedAt: "gallery", latency: 1)
                }
                let guess = try store.addConsolidation(recordingID: take.id, inputs: ids, method: "openai", version: "consolidation-v2", result: Inference(text: text, latency: 0.6), error: nil)
                try store.markPasted(finalID: store.approve(recordingID: take.id, consolidationID: guess, text: text))
            }
            // Newest first, as Tune sends them.
            for (n, take) in try store.testRecordings(sets: [TestSet.dictationsID]).prefix(heard).enumerated() {
                guard let processed = try store.latestProcessed(take.id)?.id else { throw FennecError("A gallery dictation has no audio.") }
                for (k, model) in others {
                    let failed = n == heard - 1 && model.id == others.last?.element.id
                    _ = try store.addTranscript(recordingID: take.id, processedID: processed, model: model.id, text: failed ? nil : misheard(take.finalText ?? "", seed: k, take: n, percent: 7 + 3 * (k % 8)),
                                                error: failed ? "Provider unavailable" : nil, startedAt: "gallery", latency: 0.8 + Double(k % 5) * 0.4, cost: (model.pricePerMinute ?? 0.004) * 50 / 60)
                }
            }
            return (Tune(dictation: dictation, defaults: defaults), Tune(dictation: dictation, defaults: defaults))
        }
        let (start, comparing) = try tune(heard: 11), results = try tune(heard: 24).0, rerun = try tune(heard: 11).0
        comparing.start(); results.start()
        for _ in 0..<600 where comparing.ranking.queue.count < Tune.out || comparing.standing.phrases < 11 || results.screen != .results || comparing.ranking.pending {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        func screen(_ tune: Tune, _ prepare: @escaping () -> Void = {}) -> () -> AnyView {
            { prepare(); return AnyView(TuneView(tune: tune, dictation: tune.dictation).frame(width: 880, height: 720)) }
        }
        // Tuning: the finished tune above, replaced by a newer one that was used, and a paused one on top.
        let app = results.dictation, store = app.store, takes = try store.testRecordings(sets: [TestSet.dictationsID])
        guard let finished = app.tunes.first, let standing = finished.standing else { throw FennecError("The gallery's tune didn't finish.") }
        let newer = try store.createTune(language: Language.english, source: .dictations, models: finished.models)
        for take in takes.suffix(18) { try store.addTuneItem(newer, recording: take.id) }
        try store.finishTune(newer, standing: standing, inUse: inUse, prices: finished.prices); try store.useTune(newer)
        let paused = try store.createTune(language: Language.english, source: .dictations, models: finished.models)
        for take in takes.prefix(6) { try store.addTuneItem(paused, recording: take.id) }
        app.refreshTunes()
        // Run again, in a data folder of its own: a finished tune on the 11 dictations the other models heard.
        let ranAgain = try rerun.dictation.store.createTune(language: Language.english, source: .dictations, models: finished.models)
        for take in try rerun.dictation.store.testRecordings(sets: [TestSet.dictationsID]).prefix(11) { try rerun.dictation.store.addTuneItem(ranAgain, recording: take.id) }
        try rerun.dictation.store.finishTune(ranAgain, standing: standing, inUse: inUse, prices: finished.prices)
        rerun.dictation.refreshTunes()
        let tuning = { AnyView(LibraryView(dictation: app, section: .tuning, detail: AnyView(TuningView(dictation: app, newTune: .constant(nil)))).frame(width: 1_000, height: 680)) }
        return [("tune-1-start", screen(start) { start.screen = .start }), ("tune-2-models", screen(start) { start.screen = .models }),
                ("tune-3-comparing", screen(comparing)), ("tune-4-results", screen(results)),
                ("tune-5-results-from-card", { AnyView(StoredResults(dictation: app, tune: finished, close: {}).frame(width: 880, height: 720)) }),
                ("window-tuning", tuning), ("tuning-2-new-tune", { AnyView(NewTuneSheet(dictation: app, choice: NewTune()).modifier(FennecTheme())) }),
                ("tuning-3-new-voice-test", { AnyView(NewTuneSheet(dictation: app, choice: NewTune(source: .voiceTest)).modifier(FennecTheme())) }),
                ("tune-6-run-again", screen(rerun) { if rerun.again == nil, let record = rerun.dictation.tunes.first(where: { $0.id == ranAgain }), let new = rerun.dictation.rerunTune(record) { rerun.resume(new.id) } })]
    }
    /// The dictation panel in each of the Design 2.0 prototype's states, with its example models and
    /// dictation. The marks are computed from the example transcripts, as after a real dictation; nothing is recorded or sent.
    @MainActor private static func panelStates() throws -> [(String, () -> AnyView)] {
        let (root, defaults) = scratch(), xl = scratch().defaults
        xl.set("XL", forKey: DefaultsKey.textSize)
        // Name, kind and latency, in the prototype's order: your own model, then the cloud and this Mac.
        let examples: [(id: String, name: String, kind: String, latency: Double)] = [
            ("imported:fennec-v1", "Fennec v1", "local", 0.9), ("scribe", "Scribe v2", "cloud", 1.1), ("universal", "Universal-3.5 Pro", "cloud", 1.4),
            ("mai", "MAI-Transcribe 2", "cloud", 1.9), ("voxtral", "Voxtral Small", "cloud", 2.3), ("gpt", "GPT-6 Transcribe", "cloud", 1.6),
            ("parakeet", "Parakeet TDT 1.1", "local", 0.4), ("nova", "Nova-4", "cloud", 0.8), ("whisper", "Whisper large-v3 turbo", "local", 1.2)]
        // Two of them hear Bulgarian too, and can be sent no language.
        let entries = try JSONDecoder().decode([Model].self, from: JSONSerialization.data(withJSONObject: examples.map { example -> [String: Any] in
            var entry: [String: Any] = ["id": example.id, "name": example.name, "kind": example.kind, "provider": "fennec-gallery"]
            if ["scribe", "whisper"].contains(example.id) { entry["languages"] = ["en", "bg"]; entry["withoutLanguage"] = true }
            return entry
        }))
        let dictation = try Dictation(store: Store(root: root), models: Models(root: root, entries: entries, defaults: defaults, prepareAtLaunch: false), defaults: defaults)
        dictation.models.enabled = Set(entries.map(\.id))
        let review = "Can we move the physio appointment to Friday at half past ten?"
        let heard = ["Can we move the physio appointment to fry up at half past ten", "Can we move the physio appointment to fry up at half past ten?",
                     "Can we move the fizzy oh appointment to fry day at half past ten?", "Can we move the fizzy oh appointment to fry up at half passed ten?"]
        let long = "Hello Dr. Okafor, I’m writing about Thursday’s appointment. My carer can’t drive me that morning, so can we move the physio session to Friday at half past ten? If that doesn’t suit, any afternoon next week works, except Wednesday, when the lift is being serviced. I’d also like to ask about the new splint: it rubs at the wrist after about an hour. Thank you, and sorry for the short notice."
        let longHeard = [("Okafor", "fry up", "list"), ("Okafor", "fry up", "lift"), ("O’Connor", "fry day", "list"), ("O’Connor", "fry up", "lift")].map {
            long.replacingOccurrences(of: "Okafor", with: $0.0).replacingOccurrences(of: "Friday", with: $0.1).replacingOccurrences(of: "lift", with: $0.2)
        }
        func reset(_ phase: Dictation.Phase) {
            dictation.phase = phase; dictation.problem = nil; dictation.heardHere = nil; dictation.fallback = false; dictation.uncombined = false; dictation.heardOpen = false
            dictation.review("", marks: []); dictation.highlighted = nil; dictation.message = ""; dictation.combiner = "GPT-6 Luna"
            dictation.context = nil; dictation.asked = nil; dictation.contextRetry = .unused
            defaults.removeObject(forKey: DefaultsKey.languages)
        }
        /// A dictation into Mail, so Try again with context shows.
        func withContext(_ retry: Dictation.ContextRetry) {
            reviewing(review, heard: heard)
            dictation.context = ScreenContext(app: "Mail", window: "Re: Thursday’s appointment", beforeCursor: "Hello Dr. Okafor,\n\n")
            dictation.asked = ("openai", false, Prompts.defaultCombiningVersion, dictation.results, Language.english); dictation.contextRetry = retry
        }
        /// The speaker has added Bulgarian, so the language control shows.
        func bulgarian() { defaults.set(["bg"], forKey: DefaultsKey.languages) }
        func listening(quiet: Bool) {
            reset(.listening); dictation.elapsed = 12
            dictation.levels = (0..<129).map { (i: Int) -> Double in
                let x = Double(i)
                return quiet ? -57 + 3 * abs(sin(x / 3)) : -60 + 52 * abs(sin(x / 6)) * (0.5 + 0.5 * abs(cos(x / 17)))
            }
        }
        func working(many: Bool, combining: Bool) {
            reset(combining ? .combining : .transcribing)
            dictation.chips = examples.prefix(many ? 9 : 4).enumerated().map { i, example in
                let model = entries.first { $0.id == example.id }!
                if combining { return i == 3 ? .init(model: model, status: "Failed", value: "Timed out") : .init(model: model, status: "Done", value: seconds(example.latency)) }
                return i < (many ? 5 : 2) ? .init(model: model, status: "Done", value: seconds(example.latency)) : .init(model: model, status: "Running")
            }
            // The models that have answered, so Don't wait is available.
            dictation.results = dictation.chips.filter { $0.status == "Done" }.enumerated().map { Transcript(id: Int64($0), model: $1.id, text: review, error: nil, latency: 1, cost: 0) }
        }
        func reviewing(_ guess: String? = nil, heard: [String], llm: Bool = true, select word: String? = nil, preview: Bool = false, open: Bool = false) {
            reset(.review)
            dictation.results = heard.enumerated().map { Transcript(id: Int64($0), model: examples[$0].id, text: $1, error: nil, latency: examples[$0].latency, cost: 0) }
            let text = guess ?? Words.consensus(heard, ranking: Array(heard.indices))
            dictation.fallback = !llm; dictation.heardOpen = open
            dictation.review(text, marks: Mark.marks(guess: text, transcripts: heard.enumerated().map { (examples[$0].id, $1) }, llm: llm ? "GPT-6 Luna" : nil))
            dictation.selection = word.flatMap { w in dictation.marks.firstIndex { $0.word == w }.map { dictation.marks[$0].range } } ?? NSRange(location: (text as NSString).length, length: 0)
            if preview { dictation.highlighted = 0 }
        }
        func problem(_ problem: Dictation.Problem?, here: Bool = true) {
            reset(.error); dictation.problem = problem
            dictation.heardHere = here ? Transcript(id: 0, model: examples[0].id, text: heard[0], error: nil, latency: 0.9, cost: 0) : nil
            if problem == .microphone { dictation.message = "Nothing was recorded. Allow the microphone once in System Settings, then press ⌃R again." }
        }
        func screen(_ name: String, xlText: Bool = false, _ prepare: @escaping () -> Void) -> (String, () -> AnyView) {
            ("panel-\(name)", { prepare(); return AnyView(PanelView(dictation: dictation).defaultAppStorage(xlText ? xl : defaults).padding(Spacing.xxl).background(Color(nsColor: .underPageBackgroundColor))) })
        }
        return [
            screen("01-listening") { listening(quiet: false) }, screen("02-quiet") { listening(quiet: true) },
            screen("03-transcribing") { working(many: false, combining: false) }, screen("04-nine-models") { working(many: true, combining: false) },
            screen("05-combining") { working(many: false, combining: true) },
            screen("06-review") { reviewing(review, heard: heard) }, screen("07-a-marked-word") { reviewing(review, heard: heard, select: "Friday") },
            screen("08-another-reading") { reviewing(review, heard: heard, select: "Friday", preview: true) },
            screen("09-each-model") { reviewing(review, heard: heard, open: true) },
            screen("10-long") { reviewing(long, heard: longHeard) }, screen("11-long-a-word") { reviewing(long, heard: longHeard, select: "lift") },
            screen("12-long-xl", xlText: true) { reviewing(long, heard: longHeard) }, screen("13-xl-a-word", xlText: true) { reviewing(long, heard: longHeard, select: "lift") },
            screen("14-llm-failed") { reviewing(heard: heard, llm: false) }, screen("15-llm-failed-each-model") { reviewing(heard: heard, llm: false, open: true) },
            screen("16-no-microphone") { problem(.microphone, here: false) }, screen("17-offline") { problem(.offline) },
            screen("18-offline-no-model-here") { problem(.offline, here: false) }, screen("19-key-rejected") { problem(.keyRejected) },
            screen("20-no-credit") { problem(.noCredit) },
            screen("21-copied") { reset(.copied); dictation.text = review; dictation.message = "Copied. Press ⌘V where you want it." },
            screen("22-listening-language") { listening(quiet: false); bulgarian() }, screen("23-review-language") { reviewing(review, heard: heard); bulgarian() },
            screen("24-try-again-with-context") { withContext(.unused) }, screen("25-combining-with-context") { withContext(.running) },
            screen("26-context-didnt-help") { withContext(.failed("This Mac is offline.")) }
        ]
    }
    /// The Fennec window's screens on the Design 2.0 prototype's example dictations, in an empty
    /// data folder removed afterwards. Nothing is recorded from the microphone or sent; the times are today's.
    @MainActor private static func windowScreens() throws -> [(String, () -> AnyView)] {
        let (root, defaults) = scratch(), roots = [root, scratch().root]
        let examples = [("imported:fennec-v1", "Fennec v1", "local"), ("scribe", "Scribe v2", "cloud"), ("universal", "Universal-3.5 Pro", "cloud"), ("mai", "MAI-Transcribe 2", "cloud")]
        let entries = try JSONDecoder().decode([Model].self, from: JSONSerialization.data(withJSONObject: examples.map { ["id": $0.0, "name": $0.1, "kind": $0.2, "provider": "fennec-gallery"] }))
        func open(_ root: URL) throws -> Dictation { try Dictation(store: Store(root: root), models: Models(root: root, entries: entries, defaults: defaults, prepareAtLaunch: false), defaults: defaults) }
        let dictation = try open(roots[0]), empty = try open(roots[1]), store = dictation.store
        func record(_ app: String, _ seconds: Double, bundle: String = "gallery", finish: Bool = true) throws -> Recording {
            let take = try store.beginRecording(microphone: microphone, targetName: app, targetBundleID: bundle)
            let writer = try WAVWriter(destination: store.url(for: take.path), sampleRate: 16_000)
            try writer.append((0..<Int(seconds * 16_000)).map { Float(sin(Double($0) / 9) * 0.1) })
            if finish { try store.finishRecording(take.id, info: writer.finish()) }
            return take
        }
        func heard(_ take: Recording, _ texts: [String?], latency: Double = 1) throws -> [Int64] {
            let processed = try store.addProcessed(recordingID: take.id, path: take.path, result: ProcessedAudio(duration: take.duration, pausesShortened: 0, noSpeech: false))
            return try zip(examples, texts).map { model, text in
                try store.addTranscript(recordingID: take.id, processedID: processed, model: model.0, text: text, error: text == nil ? "Timed out" : nil, startedAt: "gallery", latency: latency)
            }
        }
        func pasted(_ app: String, _ seconds: Double, _ text: String, heard texts: [String]? = nil, guess: String? = nil, use: Use = .training) throws -> String {
            let take = try record(app, seconds), texts = texts ?? Array(repeating: text, count: examples.count), ids = try heard(take, texts)
            let consolidation = try store.addConsolidation(recordingID: take.id, inputs: ids, method: "openai", version: "consolidation-v2", result: Inference(text: guess ?? text, latency: 0.6), error: nil)
            let marks = Mark.marks(guess: guess ?? text, transcripts: zip(examples, texts).map { ($0.0, $1) }, llm: "GPT-6 Luna").map { var mark = $0; mark.outcome = .kept; return mark }
            try store.markPasted(finalID: store.approve(recordingID: take.id, consolidationID: consolidation, text: text, marks: marks))
            if use != .training { try store.setUse([take.id], use) }
            return take.id
        }
        // Oldest first, as the prototype lists them newest first.
        try store.markCancelled(record("Messages", 3).id)
        let speech = try record("Training speech", 5, bundle: Store.trainingSpeech)
        try store.keepTrainingTake(speech.id, text: "The ferry leaves the harbour a little after seven.")
        let out = try pasted("Mail", 15, "My account number is on the letter I sent on the third.", use: .leftOut)
        let slack = try pasted("Slack", 6, "The build is green again, thanks for the quick fix.")
        let failed = try record("Mail", 11)
        _ = try heard(failed, [nil, nil, nil, nil], latency: 90)
        try store.markFailed(failed.id, error: "The cloud models timed out, and Fennec v1 couldn’t load: this Mac was short of memory.", noModelAnswered: true)
        let recovered = try record("Safari", 9, finish: false)
        try store.recover()
        let notes = try pasted("Notes", 12, "Shopping: oat milk, two lemons, the good bread and washing-up liquid.")
        let rewrote = try pasted("Messages", 4, "Sorry, I can’t make it tonight. Let’s do next week instead.", heard: [
            "I’ll be there around eight if the bus is on time.", "I’ll be there around eight if the bus is on time.",
            "I’ll be there round eight if the bus is on time.", "I’ll be there around eight if the boss is on time"], guess: "I’ll be there around eight if the bus is on time.")
        let mail = try pasted("Mail", 7, "Can we move the physio appointment to Friday at half past ten?", heard: [
            "Can we move the physio appointment to fry up at half past ten", "Can we move the physio appointment to fry up at half past ten?",
            "Can we move the fizzy oh appointment to fry day at half past ten?", "Can we move the fizzy oh appointment to fry up at half passed ten?"])
        dictation.refreshHistory(); empty.refreshHistory()
        func window(_ dictation: Dictation, _ filter: DictationsView.Filter = .all, _ selection: [String], editing: Bool = false, deleting: Int? = nil) -> () -> AnyView {
            {
                AnyView(ZStack(alignment: .top) {
                    LibraryView(dictation: dictation, section: .dictations, filter: filter, selection: Set(selection), editing: editing)
                    if let deleting {
                        Color.black.opacity(0.2)
                        DeleteSheet(count: deleting, delete: {}, cancel: {}).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: Radius.textField)).shadow(radius: 20)
                    }
                }.frame(width: 1_000, height: 680))
            }
        }
        return [
            ("window-dictations", window(dictation, .all, [mail])), ("window-check", window(dictation, .check, [rewrote])),
            ("window-check-edit", window(dictation, .check, [rewrote], editing: true)),
            ("window-dictations-out", window(dictation, .all, [out])), ("window-dictations-failed", window(dictation, .all, [failed.id])),
            ("window-check-recovered", window(dictation, .check, [recovered.id])), ("window-dictations-delete", window(dictation, .all, [slack], deleting: 1)),
            ("window-dictations-multi", window(dictation, .all, [mail, notes, slack])), ("window-dictations-multi-delete", window(dictation, .all, [mail, notes, slack], deleting: 3)),
            ("window-dictations-empty", window(empty, .all, []))
        ]
    }
    /// Models on the Design 2.0 prototype's example models: four in use compared on 61 dictations since
    /// the speaker's Fennec v1 (some held out from its training), others tried on 24, a download in progress, and a new install scored on 23 test phrases.
    /// Every transcript is made up from the bundled test phrases, each model mishearing its own share of words.
    @MainActor private static func modelsScreens() throws -> [(String, () -> AnyView)] {
        let folders = [scratch(), scratch()], roots = folders.map(\.root), defaults = folders.map(\.defaults)
        func cloud(_ id: String, _ name: String, _ lab: String, _ price: Double) -> [String: Any] {
            ["id": id, "name": name, "kind": "cloud", "provider": "fennec-gallery", "lab": lab, "pricePerMinute": price, "source": "https://openrouter.ai/models"]
        }
        func local(_ id: String, _ name: String, _ lab: String, _ size: Int64, memory: Int64 = 3_000_000_000) -> [String: Any] {
            ["id": id, "name": name, "kind": "local", "runtime": "sherpa-onnx", "model": "parakeet", "lab": lab, "license": "cc-by-4.0", "memory": memory,
             "source": "https://huggingface.co/nvidia", "download": ["url": "https://example.invalid/\(id)", "bytes": size, "sha256": String(repeating: "0", count: 64), "file": id]]
        }
        let entries = try JSONDecoder().decode([Model].self, from: JSONSerialization.data(withJSONObject: [
            cloud("scribe", "Scribe v2", "ElevenLabs", 0.0067), cloud("universal", "Universal-3.5 Pro", "AssemblyAI", 0.0045), cloud("mai", "MAI-Transcribe 2", "Microsoft", 0.006),
            cloud("voxtral", "Voxtral Small", "Mistral", 0.003), cloud("gpt", "GPT-6 Transcribe", "OpenAI", 0.006), cloud("nova", "Nova-4", "Deepgram", 0.0043),
            cloud("chirp", "Chirp 4", "Google", 0.016), cloud("whisper-api", "Whisper API", "OpenAI", 0.006), cloud("rev", "Reverb ASR", "Rev", 0.003),
            local("parakeet", "Parakeet TDT 1.1", "NVIDIA", 2_400_000_000), local("turbo", "Whisper large-v3 turbo", "OpenAI", 1_600_000_000),
            local("canary", "Canary 1B", "NVIDIA", 3_100_000_000), local("large", "Whisper large-v3", "OpenAI", 3_100_000_000),
            local("riva", "Riva Conformer", "NVIDIA", 1_000_000_000, memory: 1 << 50)]))
        // The speaker's model: a package of Parakeet made before every example dictation, and two downloads.
        let modelsRoot = roots[0].appendingPathComponent("models")
        for folder in ["fennec-v1.fennecmodel", "parakeet", "turbo"] { try FileManager.default.createDirectory(at: modelsRoot.appendingPathComponent(folder), withIntermediateDirectories: true) }
        try JSONSerialization.data(withJSONObject: ["format": 1, "name": "Fennec v1", "base": "parakeet", "runtime": "sherpa-onnx", "files": [], "trained_on": ["fennec-export"], "created_at": "2026-11-02T09:00:00Z"])
            .write(to: modelsRoot.appendingPathComponent("fennec-v1.fennecmodel/manifest.json"))
        for folder in ["parakeet", "turbo"] { try Data().write(to: modelsRoot.appendingPathComponent("\(folder)/.verified")) }
        let own = "imported:fennec-v1.fennecmodel", inUse = ["scribe", "universal", "mai", own], tried = ["voxtral", "gpt", "nova", "parakeet", "turbo"]
        defaults[0].set(inUse, forKey: DefaultsKey.enabledModels); defaults[1].set(["scribe", "universal", "mai"], forKey: DefaultsKey.enabledModels)
        let dictation = try Dictation(store: Store(root: roots[0]), models: Models(root: roots[0], entries: entries, defaults: defaults[0], prepareAtLaunch: false), defaults: defaults[0])
        let fresh = try Dictation(store: Store(root: roots[1]), models: Models(root: roots[1], entries: entries, defaults: defaults[1], prepareAtLaunch: false), defaults: defaults[1])
        let phrases = try testPhrases()
        /// Each model's share of words misheard, in percent, and its seconds to answer.
        let models: [String: (Int, Double)] = ["scribe": (6, 1.1), "universal": (7, 1.4), "mai": (9, 1.9), own: (8, 0.9), "voxtral": (11, 2.3), "gpt": (13, 1.6), "nova": (14, 0.8), "parakeet": (17, 0.4), "turbo": (20, 1.2)]
        func heard(_ text: String, _ model: String, _ i: Int) -> String {
            misheard(text, seed: model.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) }, take: i, percent: models[model]!.0)
        }
        for i in 0..<61 {
            let text = phrases[i % phrases.count].text, recording = try dictation.store.beginRecording(microphone: microphone, targetName: "Notes", targetBundleID: "gallery")
            let processed = try finish(dictation.store, recording, seconds: 6)
            let ids = try (inUse + (i < 24 ? tried : [])).map { model in
                try dictation.store.addTranscript(recordingID: recording.id, processedID: processed, model: model, text: heard(text, model, i), error: nil, startedAt: "gallery", latency: models[model]!.1)
            }
            let guess = i % 9 == 0 ? heard(text, "scribe", i + 1) : text
            let consolidation = try dictation.store.addConsolidation(recordingID: recording.id, inputs: Array(ids.prefix(4)), method: "openai", version: "consolidation-v2",
                                                                     result: Inference(text: guess, latency: 0.6, cost: 0.0004), error: nil)
            try dictation.store.markPasted(finalID: dictation.store.approve(recordingID: recording.id, consolidationID: consolidation, text: text))
            // A sixth of them held out from the speaker's model's training: its details say they're included.
            if i % 6 == 0 { try dictation.store.addHeldout(model: own, recordings: [recording.id]) }
        }
        let set = try fresh.store.createRecordedSet(name: "Your test set", phrases: phrases)
        for (i, phrase) in phrases.prefix(23).enumerated() {
            let recording = try fresh.store.beginTestTake(set: set, phrase: phrase, microphone: microphone), processed = try finish(fresh.store, recording, seconds: 4)
            for model in ["scribe", "universal", "mai", "voxtral", "gpt", "nova"] {
                _ = try fresh.store.addTranscript(recordingID: recording.id, processedID: processed, model: model, text: heard(phrase.text, model, i + 7), error: nil, startedAt: "gallery", latency: models[model]!.1)
            }
            try fresh.store.keepTestTake(recording.id)
        }
        for app in [dictation, fresh] {
            app.refreshHistory()
            for model in entries where model.isCloud { app.models.states[model.id] = "Ready" }
            app.models.states[own] = "Ready"
            app.models.progress["canary"] = 0.39
        }
        func screen(_ app: Dictation, chart: Bool = false, selected: String? = nil, cloud: Bool = false, local: Bool = false, key: OpenRouterKey.Status? = nil) -> () -> AnyView {
            {
                app.key = key
                return AnyView(LibraryView(dictation: app, section: .models, detail: AnyView(ModelsView(dictation: app, models: app.models, chart: chart,
                                                                                                        selected: selected, cloudOpen: cloud, localOpen: local))).frame(width: 1_000, height: 680))
            }
        }
        func home(_ app: Dictation, key: OpenRouterKey.Status? = .works(left: 18.4), needs: [Need] = []) -> () -> AnyView {
            { app.key = key; return AnyView(LibraryView(dictation: app, section: .home, detail: AnyView(HomeView(dictation: app, open: { _ in }, shown: needs))).frame(width: 1_000, height: 680)) }
        }
        func settings(_ key: OpenRouterKey.Status) -> () -> AnyView {
            {
                dictation.key = key
                return AnyView(LibraryView(dictation: dictation, section: .settings, detail: AnyView(SettingsView(dictation: dictation, group: .constant(nil), updates: true))).frame(width: 1_000, height: 680))
            }
        }
        // Settings sees an OpenRouter key saved, never the Keychain.
        dictation.readKey = { $0 == "openrouter" ? "gallery" : nil }
        return [
            ("window-home", home(dictation)), ("window-home-new", home(fresh)), ("window-home-problem", home(dictation, key: .rejected, needs: [.key])),
            ("window-home-permission", home(dictation, needs: [.microphone])),
            ("window-settings", settings(.works(left: 18.4))), ("window-settings-problem", settings(.rejected)),
            ("window-models", screen(dictation)), ("window-models-own", screen(dictation, selected: own)),
            ("window-models-all", screen(dictation, selected: "parakeet", local: true)), ("window-models-chart", screen(dictation, chart: true)),
            ("window-models-nokey", screen(dictation, key: .rejected)), ("window-models-new", screen(fresh))
        ]
    }
    /// Fennec Service and Training with the session's card in each state, on a session of 3,214 dictations and its two
    /// models, and two past sessions, in an empty data folder with a server saved but never called: every state is set
    /// directly.
    @MainActor private static func trainScreens() throws -> [(String, () -> AnyView)] {
        let (root, defaults) = scratch()
        let whisper = try JSONDecoder().decode(Model.self, from: Data(#"{"id": "whisper-large-v3-turbo", "name": "Whisper large-v3-turbo", "kind": "local", "runtime": "whisper.cpp"}"#.utf8))
        // An earlier session's model, imported: its package is in Models.
        let package = root.appendingPathComponent("models/gallery.fennecmodel")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["format": 1, "name": "physio-turbo", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": 1, "sha256": String(repeating: "0", count: 64)]],
                                                    "trained_on": ["ses_old"], "created_at": "2026-11-13T18:00:00Z"]).write(to: package.appendingPathComponent("manifest.json"))
        let dictation = try Dictation(store: Store(root: root), models: Models(root: root, entries: [whisper], defaults: defaults, prepareAtLaunch: false), defaults: defaults)
        let store = dictation.store
        dictation.readKey = { $0 == Train.keyAccount ? "fk_gallery" : nil }
        defaults.set("http://127.0.0.1:3211", forKey: DefaultsKey.serverURL)
        // Two past sessions, and the active one.
        try store.startSession("ses_older", server: "http://127.0.0.1:3211", started: "2026-11-04T09:00:00Z")
        try store.sawSession("ses_older", arrived: 1_906, total: 2_210, uncollected: true)
        try store.endSession("ses_older", ending: "expired", ended: "2026-11-07T09:00:00Z")
        try store.startSession("ses_old", server: "http://127.0.0.1:3211", started: "2026-11-12T10:00:00Z")
        try store.sawSession("ses_old", arrived: 2_900, total: 2_900, uncollected: false)
        try store.recordModel("mod_old", session: "ses_old", name: "physio-turbo", imported: true, catalogID: "imported:gallery.fennecmodel")
        try store.endSession("ses_old", ending: "finished", ended: "2026-11-13T19:00:00Z")
        try store.startSession("ses_gallery", server: "http://127.0.0.1:3211", started: ISO8601DateFormatter().string(from: Date().addingTimeInterval(-2 * 3_600)))
        try store.sawSession("ses_gallery", arrived: 3_214, total: 3_214, uncollected: true)
        // One dictation for training, so Start can be pressed.
        let take = try store.beginRecording(microphone: microphone, targetName: "Mail", targetBundleID: "gallery")
        let processed = try finish(store, take, seconds: 4)
        let heard = try store.addTranscript(recordingID: take.id, processedID: processed, model: "whisper-large-v3-turbo", text: "Please book the physio for Tuesday at ten.", error: nil, startedAt: "gallery", latency: 1)
        let guess = try store.addConsolidation(recordingID: take.id, inputs: [heard], method: "openai", version: "consolidation-v2", result: Inference(text: "Please book the physio for Tuesday at ten.", latency: 0.5), error: nil)
        try store.markPasted(finalID: store.approve(recordingID: take.id, consolidationID: guess, text: "Please book the physio for Tuesday at ten."))
        dictation.refreshHistory()
        let train = Train(dictation: dictation, defaults: defaults, writeKey: { _, _ in })
        // Typing in the fields would check them with the server; the gallery never waits that long.
        train.debounce = .seconds(3_600)
        let now = Date(), takes = ServerSession.Takes(sent: 3_214, arrived: 3_214, toReview: 82, approved: 3_091, leftOut: 41, leftToLookAt: 117)
        func session(expires: TimeInterval = 3 * 86_400, state: String = "open", changes: Int = 37, models: Int = 1) -> ServerSession {
            ServerSession(id: "ses_gallery", state: state, createdAt: "2026-11-27T10:00:00Z", expiresAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(expires)), takes: takes,
                          changesUnconfirmed: changes, runs: [.init(id: "run_2", base: "voxtral-mini-3b", name: "physio-voxtral", state: "running", step: 120, steps: 400, loss: 0.42),
                                                              .init(id: "run_1", base: "whisper-large-v3-turbo", name: "physio-turbo-2", state: "succeeded")], modelsUnconfirmed: models)
        }
        func model(_ id: String, _ base: String, _ name: String, _ bytes: Int64, _ before: Double, _ after: Double, _ date: String) throws -> ServerModel {
            let manifest: [String: Any] = ["format": 1, "name": name, "base": base, "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": bytes, "sha256": String(repeating: "0", count: 64)]],
                                           "trained_on": ["ses_gallery"], "heldout_wer": after, "created_at": date]
            return try ServerModel(id: id, name: name, base: base, createdAt: date, baseWER: before, adapterWER: after, confirmed: false, manifestJSON: JSONSerialization.data(withJSONObject: manifest))
        }
        let turbo = try model("mod_1", "whisper-large-v3-turbo", "physio-turbo-2", 1_600_000_000, 0.112, 0.061, "2026-11-27T11:00:00Z")
        let connected = train.client
        func reset() {
            train.checkState = nil; train.trouble = nil; train.preparing = false; train.paused = false; train.elsewhere = nil
            train.client = connected; train.address = "http://127.0.0.1:3211"; train.key = "fk_gallery"
            defaults.set("ses_gallery", forKey: DefaultsKey.serverSession); defaults.removeObject(forKey: DefaultsKey.serverClient)
            train.session = session(); train.total = 3_214; train.arrived = 3_214
            train.models = []; train.wanted = [:]; train.progress = [:]; train.modelErrors = [:]; train.collected = [:]; train.fixes = (412, 2)
            dictation.serverExpiring = nil; train.loadCards()
        }
        /// Fennec Service or Training in the Fennec window; `connected` false leaves the saved server out.
        func page(_ name: String, _ section: LibraryView.Section, connected: Bool = true, height: CGFloat = 680, _ prepare: @escaping () -> Void) -> (String, () -> AnyView) {
            ("window-\(name)", {
                reset(); if !connected { train.client = nil }; prepare()
                let detail = section == .service ? AnyView(ServiceView(train: train, recheck: false)) : nil
                return AnyView(LibraryView(dictation: dictation, train: train, section: section, detail: detail).frame(width: 1_000, height: height))
            })
        }
        /// Training with the session's card in one state.
        func card(_ name: String, _ prepare: @escaping () -> Void) -> (String, () -> AnyView) { page("training-\(name)", .training, height: 1_000, prepare) }
        /// No active session: its card is left out of the page, the store keeps it for the next frame.
        func none() { defaults.removeObject(forKey: DefaultsKey.serverSession); train.session = nil; train.total = 0; train.arrived = 0; train.cards.removeAll { $0.ending == nil } }
        func sending() { train.arrived = 1_906; train.session = session(changes: 0, models: 0); train.fixes = (0, 0) }
        return [
            page("service-connect", .service, connected: false) { train.address = "http://127.0.0.1:3211"; train.key = "" },
            page("service-accepted", .service, connected: false) { train.address = "http://127.0.0.1:3211"; train.key = "fk_example"; train.checkState = .accepted(modal: true) },
            page("service-refused", .service, connected: false) { train.address = "http://192.168.1.20:3211"; train.key = "fk_example"; train.checkState = .failed("Use an https:// address, or a server on this Mac.") },
            page("service-connected", .service) { train.checkState = .accepted(modal: true) },
            page("service-no-modal", .service) { train.checkState = .accepted(modal: false) },
            page("service-offline", .service) { train.checkState = .failed("Your server can’t be reached. Check the address and that it’s running.") },
            page("training", .training, connected: false) { none() },
            page("training-ready", .training) { none() },
            page("training-elsewhere", .training) { none(); train.elsewhere = session() },
            card("preparing") {
                defaults.removeObject(forKey: DefaultsKey.serverSession); defaults.set("ses_gallery", forKey: DefaultsKey.serverClient)
                train.session = nil; train.preparing = true; train.fixes = (0, 0)
            },
            card("sending") { sending() },
            card("paused") { sending(); train.paused = true },
            card("offline") { sending(); train.trouble = "Your server can’t be reached." },
            card("on-the-web") { train.models = [turbo] },
            card("downloading") { train.models = [turbo]; train.wanted = ["mod_1": false]; train.progress = ["mod_1": 0.39] },
            card("failed") { train.models = [turbo]; train.wanted = ["mod_1": false]; train.modelErrors = ["mod_1": "Not enough disk space: 1.6 GB needed, 1.2 GB free."] },
            card("expiring") { train.models = [turbo]; train.session = session(expires: 5 * 3_600) },
            card("finished") { train.models = [turbo]; train.session = session(state: "finished", changes: 0) },
            card("disconnected") { train.client = nil; train.models = [turbo]; dictation.serverExpiring = now.addingTimeInterval(5 * 3_600); train.session = session(expires: 5 * 3_600) }
        ]
    }
    /// Still frames of both artworks in each state, at the panel's 104 pt and Home's 72 pt.
    @MainActor private static var ruby: some View {
        let states: [(String, RubyMotion.State, Double)] = [("Listening", .listening, -60), ("Listening, voice", .listening, -14), ("Speaking", .speaking, -60), ("Waiting", .waiting, -60)]
        return VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Ruby").font(.windowTitle)
            ForEach([104.0, 72], id: \.self) { size in
                ForEach([true, false], id: \.self) { seated in
                    HStack(alignment: .bottom, spacing: Spacing.xl) {
                        ForEach(states, id: \.0) { name, state, level in
                            VStack(spacing: Spacing.xs) {
                                RubyPortrait(seated: seated, state: state, level: level, animate: false).frame(width: size, height: size)
                                Text("\(seated ? "Seated" : "Bust") · \(name) · \(Int(size)) pt").font(.meta).foregroundStyle(Palette.secondaryLabel)
                            }.frame(width: 180)
                        }
                    }
                }
            }
        }.padding(Spacing.xxl)
    }
    private struct Sheet: View {
        let models: [Model]
        var body: some View {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                section("Colour") {
                    HStack(spacing: Spacing.m) {
                        ForEach([Palette.accent, .accentSoft, .onAccent, .success, .danger, .warning, .secondaryLabel], id: \.self) { token in
                            VStack(spacing: Spacing.xs) { RoundedRectangle(cornerRadius: Radius.chip).fill(token).frame(width: 96, height: 40).overlay(RoundedRectangle(cornerRadius: Radius.chip).strokeBorder(Color(nsColor: .separatorColor))); Text(String(describing: token)).font(.meta).foregroundStyle(Palette.secondaryLabel) }
                        }
                    }
                }
                section("Type") {
                    Text("Listening 0:12").font(.status)
                    Text("Models").font(.windowTitle)
                    Text("Worth doing next").font(.cardTitle)
                    Text("4.9%").font(.bigFigure)
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.l) { ForEach(["S", "M", "L", "XL"], id: \.self) { Text("Friday \($0)").font(.system(size: TextSize.suggestion($0))) } }
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.l) { ForEach(["S", "M", "L", "XL"], id: \.self) { Text("Friday \($0)").font(.system(size: TextSize.choice($0))) } }
                    Text("Sources, tags and meta lines").font(.meta).foregroundStyle(Palette.secondaryLabel)
                }
                section("Buttons and key caps") {
                    ForEach([ControlSize.regular, .large], id: \.self) { size in
                        HStack(spacing: Spacing.s) {
                            Button {} label: { KeyLabel(title: "Paste", key: "↩") }.buttonStyle(FennecButtonStyle(.primary))
                            Button {} label: { KeyLabel(title: "Cancel", key: "Esc") }.buttonStyle(FennecButtonStyle())
                            Button("Delete…") {}.buttonStyle(FennecButtonStyle(.destructive))
                            Button("How Fennec works") {}.buttonStyle(FennecButtonStyle(.plain))
                            Button("Use these models") {}.buttonStyle(FennecButtonStyle(.primary)).disabled(true)
                            KeyCap(key: "⌃R")
                        }.controlSize(size)
                    }
                }
                section("Status") {
                    HStack(spacing: Spacing.l) { ForEach(Glyph.Kind.allCases, id: \.self) { kind in HStack(spacing: Spacing.xs) { Glyph(kind: kind); Text(kind.word).font(.meta) } } }
                    StatusLine(kind: .done, text: "The key works · $9.82 credit")
                    StatusLine(kind: .warning, text: "Pasting isn’t allowed. Approval copies your text instead.")
                    StatusLine(kind: .failed, text: "OpenRouter didn’t accept this key.")
                    HStack(spacing: Spacing.l) { Text("Top 4"); InfoButton("The models that heard the most words right, one from each lab."); Text("Key"); InfoButton("Where to get a key.", help: true) }
                }
                section("Measures") {
                    ProgressBar(label: "New speech since Fennec v1", count: "18 of 32 min", value: 18.0 / 32).frame(width: 360)
                    Meter(label: "Recorded enough", text: "Not yet", value: 0.3, goal: 0.5).frame(width: 360)
                    HStack(spacing: Spacing.xl) {
                        ScorePlot(value: 91, low: 87, high: 94, accent: true)
                        ScorePlot(value: 84, low: 78, high: 89)
                        ScorePlot(value: 72)
                    }
                    ScoringQueue(queue: [1, 0.85, 0.3, 0, 0, 0, 0].enumerated().map { .init(id: "\($0.offset)", fill: $0.element) })
                    WordsWrongBar(value: 0.049, count: 61, combined: true)
                    WordsWrongBar(value: 0.121, count: 24)
                    WordsWrongBar(value: 0.42, count: 3)
                }
                section("Cards") {
                    NextCard(kicker: "Worth doing next", line: "Find out which models hear your real dictations best", info: "You’ve pasted 24 dictations since you last tuned.", action: "Tune…", notNow: {})
                    NextCard(kicker: "Next", line: "Dictate as you normally would", progress: ProgressBar(label: "Dictations pasted", count: "0 of 20", value: 0))
                    NextCard(kicker: nil, line: "OpenRouter didn’t accept your key", action: "Replace the key…")
                    HStack(alignment: .top, spacing: Spacing.l) {
                        OptionCard(title: "Just start dictating", description: "Corrected dictations become training data.", recommended: true, selected: true) {}
                        OptionCard(title: "Record training speech now", description: "160 sentences, about 30 minutes.", selected: false) {}
                    }
                    PhraseCard(category: "Contacts", phrase: "Text Anouk that I’ll be ten minutes late.", hint: "Say “Anouk” as ah-NOOK.")
                }
                section("Readings") {
                    VStack(spacing: 0) {
                        ReadingRow(key: "⇥", text: "Keep “fry up”", sources: "Scribe v2 · Fennec v1")
                        ReadingRow(key: "⌘1", text: "Friday", sources: "GPT-6 Luna", highlighted: true)
                        ReadingRow(key: "⌘2", text: "fried egg", sources: "Parakeet v3")
                    }.background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: Radius.chip))
                }
                section("Panel") {
                    LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: Spacing.s) {
                        ForEach(Array(zip([("Waiting", ""), ("Running", ""), ("Done", "1.8 s"), ("Failed", "Offline")], models.prefix(4))), id: \.0.0) { status, model in ModelChip(chip: .init(model: model, status: status.0, value: status.1)) }
                    }
                    Waveform(levels: (0..<120).map { -60 + 55 * abs(sin(Double($0) / 7)) }).frame(height: 56)
                }
            }.padding(Spacing.xxl)
        }
        private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
            VStack(alignment: .leading, spacing: Spacing.m) { Text(title).font(.windowTitle); content() }
        }
    }
}
#endif

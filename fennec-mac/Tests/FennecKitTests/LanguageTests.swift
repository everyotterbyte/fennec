import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

/// Spec › Languages. Three cloud models in use: "english" hears only English and can be sent no language, "both" hears
/// Bulgarian too and can be sent
/// no language, "asked" hears Bulgarian and German but must be asked one. `asked` holds what each was asked in, and
/// `input` the last combining request's input.
@MainActor private final class LanguageFixture {
    let f: AppFixture
    var asked: [String: String?] = [:]
    var input = ""
    init() throws {
        f = try AppFixture(cloud: ["english", "both", "asked"])
        f.app.models.enabled = ["english", "both", "asked"]
        f.defaults.set("anthropic", forKey: DefaultsKey.combining)
        for (id, languages, none) in [("english", ["en"], true), ("both", ["en", "bg"], true), ("asked", ["en", "bg", "de"], false)] {
            let i = try #require(f.app.models.catalog.firstIndex { $0.id == id })
            f.app.models.catalog[i].languages = languages; f.app.models.catalog[i].withoutLanguage = none
        }
        f.app.inferenceOverride = { [weak self] model, _, language in
            self?.asked[model.id] = language
            return Inference(text: "Zdravei, kak si", latency: 0.01)
        }
        f.app.combiningOverride = { [weak self] _, _, input in self?.input = input; return Inference(text: "Здравей, как си", latency: 0.01) }
    }
    var payload: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:] }
    /// A dictation through the fake microphone, heard as the dictation language.
    func dictate() async throws -> String {
        asked = [:]
        f.app.start(); try await wait { f.app.phase == .listening }
        let id = try #require(f.app.recordingID)
        f.app.stop(); try await wait { f.app.phase == .review }
        return id
    }
    func language(_ id: String) -> String? { sql(f.root, "SELECT language FROM recordings WHERE id = '\(id)'").first ?? nil }
}

@Test @MainActor func withEnglishAloneEveryModelIsAskedInEnglishAndCombiningIsUnchanged() async throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    // A dictation language left from a language since removed, or Mixed, counts as English.
    for stored in ["bg", "mixed"] {
        t.f.defaults.set(stored, forKey: DefaultsKey.dictationLanguage)
        #expect(t.f.app.language == "en" && t.f.app.languageChoices == ["en"])
        let id = try await t.dictate()
        #expect(t.asked == ["english": "en", "both": "en", "asked": "en"])
        #expect(t.f.app.chips.map(\.id) == ["english", "both", "asked"])
        #expect(t.language(id) == "en" && t.f.app.recording?.language == "en")
        #expect(Array(t.payload.keys) == ["transcripts"])
        t.f.app.cancel()
    }
}

@Test @MainActor func aLanguageNoModelInUseHearsLeavesOneChoiceSoNoControl() throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
    t.f.app.models.enabled = ["english"]
    #expect(t.f.app.languages == ["en", "bg"] && t.f.app.languageChoices == ["en"])
    #expect(Language.code("bg") == "BG" && Language.code("mixed") == "Mixed")
}

@Test @MainActor func aDictationInOneLanguageOrMixedGoesOnlyToTheModelsThatHearIt() async throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
    #expect(t.f.app.languages == ["en", "bg"] && t.f.app.languageChoices == ["en", "bg", "mixed"])
    // With Bulgarian added and English chosen, English dictations are what they were.
    _ = try await t.dictate()
    #expect(t.asked == ["english": "en", "both": "en", "asked": "en"] && Array(t.payload.keys) == ["transcripts"])
    t.f.app.cancel()

    t.f.app.language = "bg"
    let bulgarian = try await t.dictate()
    #expect(t.asked == ["both": "bg", "asked": "bg"])
    #expect(t.f.app.chips.map(\.id) == ["both", "asked"])
    #expect(t.language(bulgarian) == "bg")
    #expect(t.payload["language"] as? String == "Bulgarian" && t.payload["note"] as? String == "Keep every word in the language and script it was said in. Never translate.")
    t.f.app.cancel()

    // Mixed goes to the models that hear every one of the speaker's languages and can be sent none: not "english".
    t.f.app.language = "mixed"
    let mixed = try await t.dictate()
    #expect(t.asked == ["both": String?.none] as [String: String?])
    #expect(t.language(mixed) == "mixed")
    #expect(t.payload["languages"] as? [String] == ["English", "Bulgarian"] && t.payload["language"] == nil)
    t.f.app.cancel()

    // A language chosen while listening is the recording's; it is kept for the next dictation.
    t.f.app.start(); try await wait { t.f.app.phase == .listening }
    let id = try #require(t.f.app.recordingID)
    t.f.app.language = "bg"
    // Written at once, so a crash before Done recovers it as Bulgarian.
    #expect(t.language(id) == "bg")
    t.f.app.stop(); try await wait { t.f.app.phase == .review }
    #expect(t.language(id) == "bg" && t.f.defaults.string(forKey: DefaultsKey.dictationLanguage) == "bg")
    t.f.app.cancel()

    // Removed again, Bulgarian is no choice, so the next dictation is English.
    t.f.app.removeLanguage("bg")
    #expect(t.f.app.language == "en" && t.f.app.languageChoices == ["en"])
    #expect(t.f.app.addableLanguages == ["bg", "de"].sorted { Language.name($0) < Language.name($1) })

    // A recording in a language no model in use hears says so.
    t.f.app.models.enabled = ["english"]
    let (take, _) = try t.f.take()
    try t.f.store.setLanguage(take.id, "bg")
    t.f.app.reviewFromHistory(try t.f.recording(take.id))
    #expect(t.f.app.phase == .error && t.f.app.message == "No model in use hears \(Language.name("bg")). Turn one on in Models.")
}

@Test @MainActor func hearingItAgainReplacesTheReviewOrLeavesItAsItWas() async throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
    t.f.app.combiningOverride = { [weak t] _, _, input in t?.input = input; return Inference(text: input.contains("Bulgarian") ? "Здравей, как си" : "Zdravei, kak si", latency: 0.01) }
    let id = try await t.dictate()
    #expect(t.f.app.text == "Zdravei, kak si")
    t.f.app.text = "Zdravei, kak si?"

    // Heard again as Bulgarian: the same processed audio to the models that hear it, and a new review.
    let processed = sql(t.f.root, "SELECT COUNT(*) FROM processed_audio WHERE recording_id = '\(id)'")
    t.asked = [:]
    t.f.app.hearAgain(as: "bg")
    #expect(t.f.app.language == "bg")
    try await wait { t.f.app.phase == .review && t.f.app.text == "Здравей, как си" }
    #expect(t.asked == ["both": "bg", "asked": "bg"])
    #expect(sql(t.f.root, "SELECT COUNT(*) FROM processed_audio WHERE recording_id = '\(id)'") == processed)
    #expect(t.language(id) == "bg" && t.f.app.recording?.language == "bg")
    // Its detail and a session read only the answers asked in Bulgarian; the English ones stay stored.
    #expect(try t.f.store.latestTranscripts(id).map(\.model).sorted() == ["asked", "both"])
    #expect(sql(t.f.root, "SELECT COUNT(*) FROM transcriptions WHERE recording_id = '\(id)'") == ["5"])

    // No model answering leaves the review and the recording's language; the dictation language has changed.
    t.f.app.inferenceOverride = { _, _, _ in throw FennecError("Unavailable") }
    t.f.app.text = "Здравей, как си?"
    t.f.app.hearAgain(as: "en")
    try await wait { t.f.app.notHeardAgain != nil }
    #expect(t.f.app.phase == .review && t.f.app.text == "Здравей, как си?" && t.f.app.notHeardAgain == "no model answered")
    #expect(t.language(id) == "bg" && t.f.app.language == "en")
    #expect(sql(t.f.root, "SELECT to_check FROM recordings WHERE id = '\(id)'") == [nil])

    // Esc while it runs does the same, without a reason.
    t.f.app.inferenceOverride = { _, _, _ in try await Task.sleep(for: .seconds(60)); throw CancellationError() }
    t.f.app.hearAgain(as: "mixed")
    try await wait { t.f.app.phase == .transcribing }
    t.f.app.cancel()
    #expect(t.f.app.phase == .review && t.f.app.text == "Здравей, как си?" && t.f.app.notHeardAgain == nil && t.f.app.results.map(\.model).sorted() == ["asked", "both"])
    #expect(t.language(id) == "bg")
    // Choosing the language it was heard as runs nothing.
    t.f.app.hearAgain(as: "bg")
    #expect(t.f.app.phase == .review)
    t.f.app.cancel()
}

@Test @MainActor func tryAgainWithContextFollowsTheReviewHeardAgain() async throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
    let combine: (String, String, String) async throws -> Inference = { _, _, input in Inference(text: input.contains("Bulgarian") ? "Здравей" : "Zdravei", latency: 0.01) }
    t.f.app.combiningOverride = combine
    _ = try await t.dictate()
    t.f.app.context = ScreenContext(app: "Mail")
    #expect(t.f.app.canTryWithContext && t.f.app.asked?.language == "en")
    t.f.app.combiningOverride = { _, _, _ in throw FennecError("Offline test") }
    t.f.app.tryWithContext()
    try await wait { t.f.app.contextRetry == .failed("Offline test") }

    // Heard again, the earlier failure's reason goes, and the retry stays used for this dictation.
    t.f.app.combiningOverride = combine
    t.f.app.hearAgain(as: "bg")
    try await wait { t.f.app.phase == .review && t.f.app.text == "Здравей" }
    #expect(t.f.app.contextRetry == .used && t.f.app.asked?.language == "bg")

    // Heard again with Consensus chosen, no LLM made the guess, so nothing is left for the retry to send.
    t.f.defaults.set("consensus", forKey: DefaultsKey.combining)
    t.f.app.hearAgain(as: "en")
    try await wait { t.f.app.phase == .review && t.f.app.recording?.language == "en" }
    #expect(t.f.app.asked == nil)
    t.f.app.cancel()
}

@Test @MainActor func answersOfAStoppedHearingAgainStayOutOfScoresAndSessions() async throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
    var held: CheckedContinuation<Void, Never>?
    t.f.app.inferenceOverride = { model, _, language in
        // Heard again in Bulgarian, "both" answers only once it is let go, after Esc.
        if language == "bg", model.id == "both" { await withCheckedContinuation { held = $0 } }
        return Inference(text: language == "bg" ? "Zdravei kak si" : "Hello how are you", latency: 0.01)
    }
    t.f.app.combiningOverride = { _, _, _ in Inference(text: "Hello, how are you?", latency: 0.01) }
    let id = try await t.dictate()
    t.f.app.hearAgain(as: "bg")
    try await wait { held != nil && sql(t.f.root, "SELECT COUNT(*) FROM transcriptions WHERE recording_id = '\(id)' AND language = 'bg'") == ["1"] }
    t.f.app.cancel()
    #expect(t.f.app.phase == .review && t.f.app.text == "Hello, how are you?")
    held?.resume()
    try await wait { sql(t.f.root, "SELECT COUNT(*) FROM transcriptions WHERE recording_id = '\(id)' AND language = 'bg'") == ["2"] }
    // Paste: the review's guess becomes the final.
    let guess = try #require(sql(t.f.root, "SELECT id FROM consolidations WHERE recording_id = '\(id)' AND status = 'ok' ORDER BY id LIMIT 1").first ?? nil)
    _ = try t.f.store.approve(recordingID: id, consolidationID: try #require(Int64(guess)), text: "Hello, how are you?")
    #expect(t.language(id) == "en")
    let scores = try t.f.store.scores(models: ["english", "both", "asked"], fair: false)
    #expect(["english", "both", "asked"].allSatisfy { scores[$0]?.wer == 0 })
    let take = try #require(try t.f.store.sessionTakes().first { $0.id == id })
    #expect(take.transcriptions.count == 3 && take.transcriptions.allSatisfy { $0.text == "Hello how are you" })
    t.f.app.cancel()
}

@Test func aDictationNotHeardAsEnglishWaitsForTrainingAndIsLeftOutEverywhere() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let english = try f.dictation([("A", "send the report"), ("B", "send the report")], final: "send the report")
    let bulgarian = try f.dictation([("A", "zdravei"), ("B", "zdravei")], final: "Здравей")
    try f.store.setLanguage(bulgarian.id, "bg")
    let take = try f.recording(bulgarian.id)
    #expect(take.use.name(heardAs: take.language) == "For training later")
    #expect(Use.training.name(heardAs: "en") == "For training")
    #expect(!take.trains && !take.scores && !take.sends)
    #expect(try f.store.testRecordings(sets: [TestSet.dictationsID]).map(\.id) == [english.id])
    #expect(try f.store.testSets().first?.count == 1)
    #expect(try f.store.sessionTakes().map(\.id) == [english.id])
    #expect(Suggestions(recordings: try f.store.recordings()).minutes == english.duration / 60)
    let output = f.root.appendingPathComponent("export")
    try f.store.export(to: output)
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("manifest.json"))) as! [String: Any]
    #expect((manifest["dictations"] as! [[String: Any]]).map { $0["id"] as? String } == [english.id])
    // Left out, it reads Left out.
    try f.store.setUse([bulgarian.id], .leftOut)
    #expect(Use.leftOut.name(heardAs: "bg") == "Left out")
}

@Test @MainActor func theCatalogListsLanguagesOnlyBeyondEnglishAndTheSpeakersModelsHearEnglish() throws {
    let entries = try Models.bundled()
    for model in entries {
        guard let languages = model.languages else { #expect(model.withoutLanguage == nil); continue }
        #expect(languages.first == "en" && languages.count > 1 && Set(languages).count == languages.count)
        #expect(languages.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isLowercase) })
    }
    for id in ["apple:speech-transcriber", "canary-180m-flash", "sensevoice-small", "sensevoice-small-2025", "parakeet-tdt-0.6b-v2", "whisper-small.en"] {
        #expect(entries.first { $0.id == id }?.languages == nil)
    }
    let whisper = try #require(entries.first { $0.id == "whisper-large-v3" })
    #expect(whisper.hears("bg") && whisper.hears("mixed", speaker: ["en", "bg"]) && whisper.hears("en"))
    let universal = try #require(entries.first { $0.id == "openrouter:assemblyai/universal-3-5-pro" })
    #expect(universal.hears("mixed", speaker: ["en", "de"]) && !universal.hears("mixed", speaker: ["en", "bg"]))
    let cohere = try #require(entries.first { $0.id == "cohere-transcribe-2b" })
    #expect(cohere.hears("de") && !cohere.hears("bg") && !cohere.hears("mixed", speaker: ["en", "de"]))

    // A model of the speaker's voice hears English only, whatever its base hears.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-own-\(UUID().uuidString)")
    let suite = "fennec-own-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
    let package = root.appendingPathComponent("models/imported-1.fennecmodel")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try Data("""
        {"format":1,"name":"Fennec v1","base":"whisper-large-v3","runtime":"whisper.cpp","files":[],"trained_on":[],"heldout_wer":null,"created_at":"2026-10-14T18:02:00Z"}
        """.utf8).write(to: package.appendingPathComponent("manifest.json"))
    let own = try #require(try Models(root: root, entries: [whisper], defaults: defaults, prepareAtLaunch: false).catalog.first(where: \.isOwn))
    #expect(own.languages == nil && own.withoutLanguage == nil && !own.hears("bg"))
}

// MARK: Each language's models and its voice test (spec › Languages, Voice test in another language)

@Test @MainActor func anotherLanguagesModelsAreItsVoiceTestsChoiceOrEnglishs() async throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
    t.f.app.models.enabled = ["english", "both"]
    let models = t.f.app.models
    // Until its voice test chooses, Bulgarian's are English's.
    #expect(models.active("bg", speaker: t.f.app.languages).map(\.id) == ["english", "both"])
    t.f.app.language = "bg"
    _ = try await t.dictate()
    #expect(t.asked == ["both": "bg"])
    t.f.app.cancel()

    // Chosen: exactly those, kept across launches; English's never change.
    models.useCloud(["asked"], for: "bg")
    #expect(models.active("bg", speaker: t.f.app.languages).map(\.id) == ["asked"] && models.active.map(\.id) == ["english", "both"])
    #expect(try Models(root: t.f.root, entries: models.catalog, defaults: t.f.defaults, prepareAtLaunch: false).chosen == ["bg": ["asked"]])
    _ = try await t.dictate()
    #expect(t.asked == ["asked": "bg"])
    t.f.app.cancel()
    // Mixed uses every language's: those that hear both and can be sent none.
    #expect(models.active("mixed", speaker: t.f.app.languages).map(\.id) == ["english", "both", "asked"])
    t.f.app.language = "en"
    _ = try await t.dictate()
    #expect(t.asked == ["english": "en", "both": "en"])
    t.f.app.cancel()

    // Removed and added again, Bulgarian keeps them.
    t.f.app.removeLanguage("bg"); t.f.app.addLanguage("bg")
    #expect(models.active("bg", speaker: t.f.app.languages).map(\.id) == ["asked"])
    // Local models are shared by every language.
    models.catalog.append(Model(id: "here", name: "Here", kind: "local", languages: ["en", "bg"]))
    models.enabled.insert("here")
    #expect(models.active("bg", speaker: t.f.app.languages).map(\.id) == ["asked", "here"])
    // None of them left in the catalog: English's again.
    models.catalog.removeAll { $0.id == "asked" }
    #expect(models.active("bg", speaker: t.f.app.languages).map(\.id) == ["english", "both", "here"])
}

@Test @MainActor func theChoicesAreTheLanguagesTheirModelsHearAndMixedWithTwoOrMore() throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    let models = t.f.app.models
    t.f.defaults.set(["bg", "cy"], forKey: DefaultsKey.languages)
    // Welsh, which nothing hears, doesn't stop Mixed: "both" hears every choice and can be sent none.
    models.enabled = ["english", "both"]
    #expect(t.f.app.languageChoices == ["en", "bg", "mixed"])
    // Bulgarian's own models: "asked" hears it but must be asked one, so no Mixed from it.
    models.enabled = ["english"]
    #expect(t.f.app.languageChoices == ["en"])
    models.useCloud(["asked"], for: "bg")
    #expect(t.f.app.languageChoices == ["en", "bg"])
    models.useCloud(["both"], for: "bg")
    #expect(t.f.app.languageChoices == ["en", "bg", "mixed"])
    // One choice only: no Mixed.
    models.enabled = ["both"]; models.useCloud([], for: "bg")
    t.f.defaults.set(["cy"], forKey: DefaultsKey.languages)
    #expect(t.f.app.languageChoices == ["en"])
    // Add a language… offers every language a cloud model in the catalog hears, in use or not, but those written without
    // spaces between words.
    let asked = try #require(models.catalog.firstIndex { $0.id == "asked" })
    models.catalog[asked].languages = ["en", "bg", "de", "ja", "th"]
    #expect(t.f.app.addableLanguages == ["bg", "de"].sorted { Language.name($0) < Language.name($1) })
}

/// The voice test in Bulgarian on LanguageFixture's models, the key able to use them all; the combining LLM answers
/// `written`, or fails while it is nil. `asks` holds what it was asked.
@MainActor private final class BulgarianFixture {
    let t: LanguageFixture
    var written: String? = BulgarianFixture.answer(25)
    var asks: [(instructions: String, input: String)] = []
    var heard: [(model: String, language: String?)] = []
    init() throws {
        t = try LanguageFixture()
        t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
        t.f.app.combiningOverride = { [weak self] _, instructions, input in
            self?.asks.append((instructions, input))
            guard let written = self?.written else { throw FennecError("Provider unavailable") }
            return Inference(text: written, latency: 0.01)
        }
        t.f.app.inferenceOverride = { [weak self] model, _, language in self?.heard.append((model.id, language)); return Inference(text: "Здравей", latency: 0.01) }
    }
    /// `count` phrases as the LLM writes them, fenced, with an empty one and a repeat that don't count.
    static func answer(_ count: Int) -> String {
        let phrases = (1...count).map { ["category": $0 == 1 ? "numbers" : "prose", "text": "Фраза номер \($0).", "spoken_hint": $0 == 1 ? "фраза номер едно" : ""] }
            + [["category": "prose", "text": " "], ["category": "prose", "text": "Фраза номер 2."]]
        return "```json\n" + String(decoding: try! JSONSerialization.data(withJSONObject: phrases), as: UTF8.self) + "\n```"
    }
    func voiceTest() throws -> VoiceTest { try VoiceTest(dictation: t.f.app, defaults: t.f.defaults, recorder: FakeCapture(), language: "bg") }
}

@Test @MainActor func theCombiningLLMWritesAnotherLanguagesPhrasesOnce() async throws {
    let b = try BulgarianFixture(); defer { b.t.f.cleanup() }
    let test = try b.voiceTest()
    #expect(test.phrases.isEmpty && test.setID == nil)
    test.startVoiceTest()
    #expect(!test.session)
    test.writePhrases()
    try await wait { !test.writing }
    // One request to the combining LLM Models has chosen (Haiku here): the bundled prompt, the language's name and English's set; nothing of the speaker's.
    let ask = try #require(b.asks.first)
    let prompt = try Prompts.load(VoiceTest.phrasesPrompt, root: b.t.f.root)
    #expect(b.asks.count == 1 && ask.instructions == prompt)
    let input = try #require(JSONSerialization.jsonObject(with: Data(ask.input.utf8)) as? [String: Any])
    #expect(input["language"] as? String == "Bulgarian" && Set(input.keys) == ["language", "example"])
    let example = try VoiceTest.bundled("test-set")
    #expect((input["example"] as? [[String: Any]])?.count == example.count)
    // Kept: the distinct, non-empty ones, numbered as English's are, in Bulgarian's own set with what wrote them.
    #expect(!test.notWritten && test.phrases.count == 25)
    #expect(test.phrases[0] == TestPhrase(id: "n01", category: "numbers", text: "Фраза номер 1.", spokenHint: "фраза номер едно"))
    #expect(test.phrases[1] == TestPhrase(id: "p01", category: "prose", text: "Фраза номер 2.", spokenHint: nil))
    let set = try #require(test.setID)
    #expect(try b.t.f.store.recordedSetPhrases(set) == test.phrases && b.t.f.defaults.string(forKey: DefaultsKey.onboardingTestSet) == nil)
    let stored = try #require(sql(b.t.f.root, "SELECT manifest FROM accuracy_sets WHERE id = '\(set)'").first ?? nil)
    let manifest = try #require(JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: Any])
    #expect(manifest["language"] as? String == "bg" && manifest["written_by"] as? [String: String] == ["llm": "anthropic/claude-haiku-5.5", "prompt": "voice-test-phrases"])

    // Opening it again reuses them, and never writes again.
    let again = try b.voiceTest()
    again.writePhrases()
    #expect(again.setID == set && again.phrases == test.phrases && !again.writing && b.asks.count == 1)
    // The first 50 are kept.
    #expect(TestPhrase.written(BulgarianFixture.answer(60), example: example)?.count == 50)
}

@Test @MainActor func tooFewPhrasesOrAFailureOffersTryAgain() async throws {
    let b = try BulgarianFixture(); defer { b.t.f.cleanup() }
    let test = try b.voiceTest()
    // 19 usable phrases are too few.
    b.written = BulgarianFixture.answer(19)
    test.writePhrases(); try await wait { !test.writing }
    #expect(test.notWritten && test.phrases.isEmpty && test.setID == nil)
    // A failure, then Try again.
    b.written = nil
    test.writePhrases(); try await wait { !test.writing }
    #expect(test.notWritten && test.phrases.isEmpty)
    b.written = "Sorry, I can’t help with that."
    test.writePhrases(); try await wait { !test.writing }
    #expect(test.notWritten)
    b.written = BulgarianFixture.answer(20)
    test.writePhrases(); try await wait { !test.writing }
    #expect(!test.notWritten && test.phrases.count == 20 && test.setID != nil && b.asks.count == 4)
    #expect(try b.t.f.store.testSets().filter { $0.language == "bg" }.count == 1)
}

@Test @MainActor func theVoiceTestInBulgarianRanksAndChoosesOnlyBulgariansModels() async throws {
    let b = try BulgarianFixture(); defer { b.t.f.cleanup() }
    let f = b.t.f
    f.app.models.enabled = ["english", "both"]
    // English's voice test, recorded in Setup, keeps its pointer and its takes apart.
    let english = try f.store.createRecordedSet(name: "Voice test", phrases: phrases)
    f.defaults.set(english, forKey: DefaultsKey.onboardingTestSet)
    let test = try b.voiceTest()
    test.writePhrases(); try await wait { !test.writing }
    #expect(test.rankingModels.map(\.id) == ["asked", "both"])
    test.startVoiceTest()
    test.record(); try await wait { test.take == .recording }
    test.stop(); test.keep()
    try await wait { b.heard.count == 2 && !test.evaluating }
    // Its take is in Bulgarian, asked in Bulgarian, and goes only to the models that hear it.
    #expect(Set(b.heard.map(\.model)) == ["asked", "both"] && b.heard.allSatisfy { $0.language == "bg" })
    let take = try #require(test.kept.values.first)
    #expect(sql(f.root, "SELECT language FROM recordings WHERE id = '\(take)'") == ["bg"])
    #expect(sql(f.root, "SELECT DISTINCT language FROM transcriptions WHERE recording_id = '\(take)'") == ["bg"])
    try await wait { test.standing.phrases == 1 }
    #expect(f.defaults.string(forKey: DefaultsKey.onboardingTestSet) == english)
    #expect(try f.store.testRecordings(sets: [english]).isEmpty && test.setID != english)
    let sets = try f.store.testSets()
    #expect(sets.first { $0.id == english }?.language == "en" && sets.first { $0.id == test.setID }?.language == "bg")

    // Use these models for Bulgarian: exactly the ticked ones are Bulgarian's; English's stay.
    test.setSelected("asked", true)
    #expect(test.applySelection())
    #expect(f.app.models.chosen == ["bg": ["asked"]] && f.app.models.enabled == ["english", "both"])
}

@Test @MainActor func aMixsVoiceTestRanksTheModelsThatHearTheMixAndChoosesItsOwn() async throws {
    let b = try BulgarianFixture(); defer { b.t.f.cleanup() }
    let f = b.t.f
    f.app.models.enabled = ["english", "both"]
    let test = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), language: Language.mixed)
    #expect(test.languages == ["en", "bg"] && test.inLanguage == " in English + Bulgarian")
    // Its phrases are written once, by the mix's prompt, with every language of the mix named.
    test.writePhrases(); try await wait { !test.writing }
    let ask = try #require(b.asks.first)
    let prompt = try Prompts.load(VoiceTest.mixedPhrasesPrompt, root: f.root)
    let input = try #require(JSONSerialization.jsonObject(with: Data(ask.input.utf8)) as? [String: Any])
    #expect(ask.instructions == prompt && input["languages"] as? [String] == ["English", "Bulgarian"] && input["language"] == nil)
    let set = try #require(test.setID)
    #expect(try f.store.newestRecordedSet(language: Language.mixed, languages: ["en", "bg"]) == set)
    #expect(try f.store.newestRecordedSet(language: Language.mixed, languages: ["en", "de"]) == nil)
    // Only the models that hear every language of the mix and can be sent none rank, asked with none.
    #expect(test.rankingModels.map(\.id) == ["both"])
    test.startVoiceTest()
    test.record(); try await wait { test.take == .recording }
    test.stop(); test.keep()
    try await wait { b.heard.count == 1 && !test.evaluating }
    #expect(b.heard.allSatisfy { $0.model == "both" && $0.language == nil })
    let tune = try #require(f.app.tunes.first)
    #expect(tune.language == Language.mixed && tune.languages == ["en", "bg"] && tuneTitle(tune) == "English + Bulgarian · Voice test")
    // Use these models when mixing: the mix's own, while the speaker's languages are still that mix.
    test.setSelected("both", true)
    #expect(test.applySelection())
    #expect(f.app.models.chosen[Models.mix(["en", "bg"])] == ["both"] && f.app.cloudInUse(Language.mixed) == ["both"] && f.app.models.enabled == ["english", "both"])
    // Use these models from the mix's card stores them as the mix's too.
    #expect(f.app.useCloud([], for: Language.mixed, mix: ["en", "bg"]).isEmpty && f.app.cloudInUse(Language.mixed) == ["both", "english"])
    #expect(f.app.useCloud(["both"], for: Language.mixed, mix: ["en", "bg"]).isEmpty && f.app.cloudInUse(Language.mixed) == ["both"])
    f.defaults.set(["bg", "de"], forKey: DefaultsKey.languages)
    #expect(f.app.cloudInUse(Language.mixed) == ["both", "english"])
}

@Test func homeAndModelsScoreANewInstallOnEnglishsVoiceTestOnly() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let mic = Microphone(uid: "mic", name: "Mic")
    func kept(_ set: String, _ phrase: TestPhrase) throws {
        let take = try f.store.beginTestTake(set: set, phrase: phrase, microphone: mic)
        try f.store.finishRecording(take.id, info: WAVInfo(sampleRate: 16_000, frames: 16_000, peakDB: -6, rmsDB: -20, clipped: false))
        try f.store.keepTestTake(take.id)
    }
    // Bulgarian's set sorts before English's and has takes.
    let bulgarian = try f.store.createRecordedSet(name: "Voice test in Bulgarian · Dec 8, 2026", phrases: phrases, language: "bg")
    try kept(bulgarian, phrases[0])
    #expect(TestSet.newInstall(try f.store.testSets()) == nil)
    let english = try f.store.createRecordedSet(name: "Voice test · Dec 8, 2026", phrases: phrases)
    #expect(TestSet.newInstall(try f.store.testSets()) == nil)
    try kept(english, phrases[0])
    #expect(TestSet.newInstall(try f.store.testSets())?.id == english)
    #expect(try f.store.testSets().map(\.id) == [TestSet.dictationsID, bulgarian, english])
    #expect(try f.store.newestRecordedSet(language: "bg") == bulgarian)
    #expect(try f.store.newestRecordedSet(language: "de") == nil)
}

@Test @MainActor func aDictationInBulgarianNeedsOnlyBulgariansModelsReady() async throws {
    let t = try LanguageFixture(); defer { t.f.cleanup() }
    t.f.defaults.set(["bg"], forKey: DefaultsKey.languages)
    t.f.app.models.useCloud(["both"], for: "bg")
    // No English model is on, so English isn't a choice and Bulgarian is the dictation language.
    t.f.app.models.enabled = []
    t.f.app.language = "bg"
    #expect(t.f.app.languageChoices == ["bg"] && t.f.app.language == "bg")
    _ = try await t.dictate()
    #expect(t.asked == ["both": "bg"])
    t.f.app.cancel()
    // None of them ready: it says so before the microphone opens.
    t.f.app.models.states["both"] = "Needs key"
    t.f.app.start()
    try await wait { t.f.app.phase == .error }
    #expect(t.f.app.message == Dictation.noneReady && t.f.app.recordingID == nil)
}

@Test @MainActor func theKeysModelListIsKeptWithItsStatusAndQueuedRequestsFollowIt() async throws {
    let b = try BulgarianFixture(); defer { b.t.f.cleanup() }
    let f = b.t.f
    // Settings' check keeps the models the key can use, as Setup's does.
    f.app.readKey = { _ in "key" }
    f.app.checkKeyOverride = { _ in .init(status: .works(left: nil), models: ["asked", "both", "anthropic/claude-haiku-5.5"]) }
    f.app.checkKey()
    try await wait { f.app.key != nil }
    #expect(f.defaults.stringArray(forKey: DefaultsKey.openRouterKeyModels) == ["anthropic/claude-haiku-5.5", "asked", "both"])
    let test = try b.voiceTest()
    test.speechModels = { Setup.speechModels(f.app.models.catalog, defaults: f.defaults) }
    test.writePhrases(); try await wait { !test.writing }
    #expect(test.rankingModels.map(\.id) == ["asked", "both"])
    test.startVoiceTest()
    test.record(); try await wait { test.take == .recording }
    test.stop(); test.keep()
    // A new key that can't use "asked", before its queued request goes out: it isn't sent.
    f.defaults.set(["both", "anthropic/claude-haiku-5.5"], forKey: DefaultsKey.openRouterKeyModels)
    try await wait { !b.heard.isEmpty && !test.evaluating }
    #expect(b.heard.map(\.model) == ["both"] && test.rankingModels.map(\.id) == ["both"])
    // A rejected key keeps the last list.
    f.app.checkKeyOverride = { _ in .init(status: .rejected) }
    f.app.checkKey(); try await wait { f.app.key != nil }
    #expect(f.defaults.stringArray(forKey: DefaultsKey.openRouterKeyModels) == ["both", "anthropic/claude-haiku-5.5"])
    // No key saved.
    f.app.readKey = { _ in nil }
    f.app.checkKey()
    #expect(f.app.noKey && f.app.key == nil)
}

@Test @MainActor func thePhrasesAreWrittenByAnLLMTheKeyCanUse() async throws {
    let b = try BulgarianFixture(); defer { b.t.f.cleanup() }
    let f = b.t.f, test = try b.voiceTest()
    // Consensus chosen, and a key that allows Haiku only: Haiku writes them.
    f.defaults.set("consensus", forKey: DefaultsKey.combining)
    f.defaults.set(["both", "anthropic/claude-haiku-5.5"], forKey: DefaultsKey.openRouterKeyModels)
    #expect(f.app.phraseWriter?.slug == "anthropic/claude-haiku-5.5")
    f.defaults.set(["both", "openai/gpt-6-luna", "anthropic/claude-haiku-5.5"], forKey: DefaultsKey.openRouterKeyModels)
    #expect(f.app.phraseWriter?.slug == "openai/gpt-6-luna")
    f.defaults.set("anthropic", forKey: DefaultsKey.combining)
    #expect(f.app.phraseWriter?.slug == "anthropic/claude-haiku-5.5")
    // Neither: nothing is asked, and the phrases aren't written.
    f.defaults.set(["both"], forKey: DefaultsKey.openRouterKeyModels)
    #expect(f.app.phraseWriter == nil)
    test.writePhrases(); try await wait { !test.writing }
    #expect(test.notWritten && b.asks.isEmpty)
}

@Test @MainActor func onlyOneTakeHoldsTheMicrophoneAcrossWindows() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    // One microphone, as the file-fed one of a test run is, under two voice test windows.
    let capture = FakeCapture()
    let first = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: capture, phrases: phrases)
    let second = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: capture, phrases: phrases)
    first.startVoiceTest(); second.startVoiceTest()
    first.record()
    #expect(f.app.captureOwner === first)
    // The second can't start a take, and stops nothing, even while the first is still asking for the microphone.
    second.record()
    #expect(second.take == .idle && second.message == "Finish the recording in the other window first.")
    try await wait { first.take == .recording }
    second.record(); second.cancelTake(); second.stop()
    #expect(first.take == .recording && second.take == .idle)
    // Nor can a dictation.
    f.app.models.enabled = ["best"]
    f.app.start()
    try await wait { f.app.phase == .error }
    #expect(f.app.message == "Finish the voice test’s recording first.")
    f.app.cancel()
    // The first take ends with its audio, and gives up the microphone.
    first.stop()
    guard case .review = first.take else { Issue.record("The first take has nothing to review"); return }
    #expect(first.info != nil && f.app.captureOwner == nil)
    second.record(); try await wait { second.take == .recording }
    #expect(f.app.captureOwner === second)
    second.cancelTake()
    #expect(f.app.captureOwner == nil)
    try await wait { !first.evaluating && !second.evaluating }
}

@Test @MainActor func eachWrittenPhraseIsCheckedOnItsOwn() throws {
    let example = try VoiceTest.bundled("test-set")
    func answer(_ rows: [Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: rows), as: UTF8.self) }
    let good = (1...20).map { ["category": "prose", "text": "Изречение номер \($0)."] as [String: Any] }
    // Rows of punctuation have no words to score.
    #expect(TestPhrase.written(answer((1...25).map { ["category": "prose", "text": String(repeating: "!", count: $0)] }), example: example) == nil)
    // A row with a hint that isn't text is skipped, and the rest are kept.
    #expect(TestPhrase.written(answer(good + [["category": "numbers", "text": "Струва 5 евро.", "spoken_hint": 5]]), example: example)?.count == 20)
    // So are a Harvard or unknown category, control characters, a phrase too long, and one the same as another as scored.
    let bad: [Any] = [["category": "harvard", "text": "Брезовото кану."], ["category": "poetry", "text": "Стих."], ["text": "Без категория."],
                      ["category": "prose", "text": "Ред\nдруг ред."], ["category": "prose", "text": String(repeating: "дума ", count: 50)],
                      ["category": "prose", "text": "изречение номер 1"], ["category": "prose", "text": "Добре.", "spoken_hint": "до\u{7}бре"], "not a row"]
    let kept = try #require(TestPhrase.written(answer(good + bad), example: example))
    #expect(kept.count == 20 && kept.allSatisfy { $0.category == "prose" && $0.text.hasPrefix("Изречение") })
    #expect(TestPhrase.written(answer(Array(good.dropLast()) + bad), example: example) == nil)
}

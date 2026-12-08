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
        f.app.inferenceOverride = { [unowned self] model, _, language in
            asked[model.id] = language
            return Inference(text: "Zdravei, kak si", latency: 0.01)
        }
        f.app.combiningOverride = { [unowned self] _, _, input in self.input = input; return Inference(text: "Здравей, как си", latency: 0.01) }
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
    t.f.app.combiningOverride = { [unowned t] _, _, input in t.input = input; return Inference(text: input.contains("Bulgarian") ? "Здравей, как си" : "Zdravei, kak si", latency: 0.01) }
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

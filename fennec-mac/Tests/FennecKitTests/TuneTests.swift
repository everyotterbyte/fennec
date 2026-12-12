import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

@Test @MainActor func tuneComparesPastDictationsNewestFirstAndUsesTheTickedModels() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.app.models.setEnabled(f.model("twin"), true)
    // Twelve corrected dictations of the three phrases, each with processed audio.
    for i in 0..<12 {
        let take = try f.store.beginRecording(microphone: Microphone(uid: "tune", name: "Microphone"), targetName: "Notes", targetBundleID: "notes")
        try f.store.finishRecording(take.id, info: WAVInfo(sampleRate: 16_000, frames: 160_000, peakDB: -6, rmsDB: -20, clipped: false))
        let processed = try f.store.addProcessed(recordingID: take.id, path: take.path, result: ProcessedAudio(duration: 30, pausesShortened: 0, noSpeech: false))
        // Twin, in use, heard it when it was dictated.
        let input = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "twin", text: SetupFixture.heard["twin"]![phrases[i % 3].id]!, error: nil, startedAt: "now", latency: 0.2)
        let guess = try f.store.addConsolidation(recordingID: take.id, inputs: [input], method: "openai", version: "test", result: Inference(text: "guess", latency: 1), error: nil)
        _ = try f.store.approve(recordingID: take.id, consolidationID: guess, text: phrases[i % 3].text)
    }
    f.app.refreshHistory(); f.app.keyChecked(.works(left: nil))
    let tune = Tune(dictation: f.app, defaults: f.defaults)
    #expect(tune.usable.count == 12 && tune.models.first?.id == "twin")
    // Every model the key can use is ticked; the ones in use can't be unticked. Nothing is sent before Start.
    tune.unticked = ["bad", "twin"]
    #expect(Set(tune.chosen) == ["twin", "best", "diverse", "flaky"])
    #expect((tune.estimate?.durationCost ?? 0) > 0 && f.attempts.isEmpty)

    tune.start()
    try await wait { tune.screen == .results }
    let compared = tune.compared.count
    #expect(compared >= VoiceRanking.minimum && tune.stopped != nil)
    #expect(f.attempts["best"] == compared && f.attempts["flaky"] == compared && f.attempts["bad"] == nil && f.attempts["twin"] == nil)
    #expect(tune.gaveUp?.models == ["flaky"])
    // Results finish the tune: what it compared, the models in use then and its recommendation, for its card.
    let record = try #require(f.app.tunes.first)
    #expect(f.app.tunes.count == 1 && record.finished && record.source == .dictations && record.language == Language.english)
    #expect(record.compared == compared && record.inUse == ["twin"] && record.standing?.top == tune.standing.top && record.usedAt == nil)
    #expect(Set(record.models) == ["twin", "best", "diverse", "flaky"])
    // Use these models turns on exactly the ticked cloud models and records the tune as used.
    tune.selected = ["best", "diverse"]
    #expect(tune.use().isEmpty)
    #expect(f.app.models.enabled == ["best", "diverse"])
    #expect(f.app.tunes.first?.usedAt != nil)
    #expect(tune.screen == .start && tune.compared.isEmpty)
    // Changing the models afterwards leaves the card as it was.
    #expect(f.app.tunes.first?.inUse == ["twin"] && f.app.tunes.first?.added == record.added)

    // A model is never paid for twice on a dictation it has heard; Pause keeps every answer.
    tune.start()
    try await wait { f.app.tunes.first.map { !$0.finished && $0.compared > 1 } == true }
    tune.pause()
    #expect(tune.screen == .start && tune.resumed)
    let twice = try f.store.query("SELECT 1 FROM transcriptions GROUP BY recording_id, model_id HAVING COUNT(*) > 1") { _ in true }
    #expect(twice.isEmpty)
    // A second tune; unfinished, it carries on after Fennec quits, with its models and what it compared.
    let paused = try #require(f.app.tunes.first)
    #expect(f.app.tunes.count == 2 && !paused.finished && paused.compared > 0)
    let again = Tune(dictation: f.app, defaults: f.defaults)
    let items = try f.store.tuneItems(paused.id)
    #expect(again.tuneID == paused.id && again.compared.map(\.id) == items && again.chosen == paused.models)
}

@Test func aTuneKeepsItsCardWhenItsDictationsAreDeleted() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let takes = try (0..<3).map { _ in try f.store.beginRecording(microphone: Microphone(uid: "m", name: "M"), targetName: "Notes", targetBundleID: "notes") }
    let finished = try f.store.createTune(language: Language.english, source: .dictations, models: ["a", "b"])
    let open = try f.store.createTune(language: Language.english, source: .dictations, models: ["a"])
    for take in takes { try f.store.addTuneItem(finished, recording: take.id); try f.store.addTuneItem(open, recording: take.id) }
    var standing = VoiceRanking.Standing(models: ["a", "b"]); standing.top = ["b"]; standing.phrases = 3
    try f.store.finishTune(finished, standing: standing, inUse: ["a"], prices: ["a": 0.006])
    try f.store.deleteConfirmed([takes[0].id])
    let tunes = try f.store.tunes()
    // The unfinished one first; it loses the deleted dictation, the finished one keeps its figures.
    #expect(tunes.map(\.id) == [open, finished])
    #expect(tunes[0].compared == 2 && tunes[1].compared == 3 && tunes[1].standing == standing)
    #expect(tunes[1].added == ["b"] && tunes[1].removed == ["a"] && tunes[1].prices == ["a": 0.006])
    // Compare more unfinishes the same tune, remembering where it started; End before 10 removes one.
    try f.store.unfinishTune(finished, from: 3)
    #expect(try f.store.tune(finished)?.finished == false && (try f.store.tune(finished)?.from) == 3)
    try f.store.removeTune(open)
    #expect(try f.store.tunes().map(\.id) == [finished] && (try f.store.tuneItems(open)).isEmpty)
}

@Test @MainActor func endFinishesATuneFromTenComparedAndRemovesOneBefore() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.app.models.setEnabled(f.model("twin"), true)
    for i in 0..<12 {
        let take = try f.store.beginRecording(microphone: Microphone(uid: "tune", name: "Microphone"), targetName: "Notes", targetBundleID: "notes")
        try f.store.finishRecording(take.id, info: WAVInfo(sampleRate: 16_000, frames: 160_000, peakDB: -6, rmsDB: -20, clipped: false))
        let processed = try f.store.addProcessed(recordingID: take.id, path: take.path, result: ProcessedAudio(duration: 30, pausesShortened: 0, noSpeech: false))
        let input = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "twin", text: SetupFixture.heard["twin"]![phrases[i % 3].id]!, error: nil, startedAt: "now", latency: 0.2)
        let guess = try f.store.addConsolidation(recordingID: take.id, inputs: [input], method: "openai", version: "test", result: Inference(text: "guess", latency: 1), error: nil)
        _ = try f.store.approve(recordingID: take.id, consolidationID: guess, text: phrases[i % 3].text)
    }
    f.app.refreshHistory(); f.app.keyChecked(.works(left: nil))
    let tune = Tune(dictation: f.app, defaults: f.defaults)
    // A tune paused at 2 compared, then a fresh one that runs to Results: the first stays paused on its card.
    // Bad doesn't answer the first phrase meanwhile, so four of the twelve stay out: however fast the runner, fewer
    // than ten are compared at the pause.
    f.slow = ["bad p1"]
    tune.start()
    try await wait { (f.app.tunes.first?.compared ?? 0) >= 2 }
    tune.pause(); f.slow = []
    let short = try #require(f.app.tunes.first?.id)
    tune.startNew()
    #expect(tune.tuneID == nil && !tune.resumed)
    tune.start()
    try await wait { tune.screen == .results }
    let long = try #require(tune.tuneID)
    // Continue opens a given tune where it was; End on it, under 10, removes it and keeps the answers.
    try f.store.unfinishTune(long); f.app.refreshTunes()
    tune.resume(short)
    let items = try f.store.tuneItems(short)
    #expect(tune.tuneID == short && tune.compared.count == items.count)
    let answers = f.attempts
    await tune.end(short)
    #expect(f.app.tunes.map(\.id) == [long] && f.attempts == answers)
    // From 10 compared, End finishes it with the ranking so far, not used.
    await tune.end(long)
    let ended = try #require(f.app.tunes.first)
    #expect(ended.finished && ended.usedAt == nil && ended.compared >= VoiceRanking.minimum && tune.tuneID == nil)
}

/// Twelve corrected dictations of the three phrases, each with processed audio, that Twin, in use, heard when dictated.
@MainActor private func dictateTwelve(_ f: SetupFixture) throws {
    f.app.models.setEnabled(f.model("twin"), true)
    for i in 0..<12 {
        let take = try f.store.beginRecording(microphone: Microphone(uid: "tune", name: "Microphone"), targetName: "Notes", targetBundleID: "notes")
        try f.store.finishRecording(take.id, info: WAVInfo(sampleRate: 16_000, frames: 160_000, peakDB: -6, rmsDB: -20, clipped: false))
        let processed = try f.store.addProcessed(recordingID: take.id, path: take.path, result: ProcessedAudio(duration: 30, pausesShortened: 0, noSpeech: false))
        let input = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "twin", text: SetupFixture.heard["twin"]![phrases[i % 3].id]!, error: nil, startedAt: "now", latency: 0.2)
        let guess = try f.store.addConsolidation(recordingID: take.id, inputs: [input], method: "openai", version: "test", result: Inference(text: "guess", latency: 1), error: nil)
        _ = try f.store.approve(recordingID: take.id, consolidationID: guess, text: phrases[i % 3].text)
    }
    f.app.refreshHistory(); f.app.keyChecked(.works(left: nil))
}

@Test @MainActor func runAgainAsksEveryModelAgainOnTheSameDictations() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    try dictateTwelve(f)
    let tune = Tune(dictation: f.app, defaults: f.defaults)
    tune.unticked = ["bad"]
    tune.start()
    try await wait { tune.screen == .results }
    let first = try #require(f.app.tunes.first), items = try f.store.tuneItems(first.id)
    #expect(first.finished && items.count >= VoiceRanking.minimum)
    tune.cancel()

    // Run again: a new tune of the same source on its dictations, in order, and its models, nothing sent before Start.
    let before = f.attempts
    let again = try #require(f.app.rerunTune(first))
    tune.resume(again.id)
    #expect(tune.tuneID == again.id && !again.finished && again.answersAfter != nil && again.models == first.models)
    #expect(tune.remaining.map(\.id) == items && (tune.estimate?.durationCost ?? 0) > 0 && f.attempts == before)
    tune.start()
    try await wait { tune.screen == .results }
    // Every model is asked again on each, Twin too, and it goes through all of them rather than stopping once settled.
    #expect(tune.compared.map(\.id) == items && tune.stopped == .out)
    for model in ["best", "diverse", "flaky"] { #expect(f.attempts[model] == (before[model] ?? 0) + items.count) }
    #expect(f.attempts["twin"] == items.count && f.attempts["bad"] == nil)
    #expect(try f.store.tune(again.id)?.compared == items.count && (try f.store.tune(first.id)?.compared) == items.count)
}

@Test @MainActor func aModelWhoseRequestTimesOutDoesNotStopTune() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    try dictateTwelve(f)
    // Diverse hangs until its request times out while the others answer: that is the model's, not OpenRouter's.
    let ask = try #require(f.app.inferenceOverride)
    f.app.inferenceOverride = { model, audio, language in
        if model.id == "diverse" { throw URLError(.timedOut) }
        return try await ask(model, audio, language)
    }
    let tune = Tune(dictation: f.app, defaults: f.defaults)
    tune.start()
    try await wait { tune.screen == .results }
    #expect(tune.trouble == nil && tune.compared.count >= VoiceRanking.minimum)
    let results = try f.store.testResults(tune.compared)
    #expect(results.allSatisfy { $0.results["diverse"]?.timedOut == true && $0.results["diverse"]?.unreachable == false })
}

@Test @MainActor func tuneKeepsFiveDictationsOutAPillEach() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    try dictateTwelve(f)
    let tune = Tune(dictation: f.app, defaults: f.defaults)
    // While no model answers, five dictations are out, each a pill, and no sixth goes.
    f.held = true
    tune.start()
    try await wait { tune.ranking.queue.count == 5 }
    try await Task.sleep(for: .milliseconds(200))
    #expect(tune.compared.count == 5 && tune.ranking.queue.count == 5)
    // Once they are answered, the pills leave as each is scored, and the next ones go out.
    f.held = false
    try await wait { tune.screen == .results }
    #expect(tune.ranking.queue.isEmpty && tune.standing.phrases == tune.compared.count)
}

@Test func anAnswerAfterRunAgainCountsEvenWhenTheNewestDictationWasDeleted() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let old = try f.dictation([("seed", "hello world")], final: "hello world"), new = try f.dictation([("seed", "hello world")], final: "hello world")
    let tune = try f.store.createTune(language: Language.english, source: .dictations, models: ["a"])
    try f.store.addTuneItem(tune, recording: new.id)
    var standing = VoiceRanking.Standing(models: ["a"]); standing.phrases = 1
    try f.store.finishTune(tune, standing: standing, inUse: [], prices: [:])
    let record = try #require(try f.store.tune(tune)), again = try f.store.rerunTune(record, models: ["a"])
    // The newest answers go with their dictation; a new answer still comes after the rerun's cutoff.
    try f.store.deleteConfirmed([new.id])
    let processed = try #require(try f.store.latestProcessed(old.id)).id
    _ = try f.store.addTranscript(recordingID: old.id, processedID: processed, model: "a", text: "heard", error: nil, startedAt: "now", latency: 1)
    let after = try f.store.tune(again)?.answersAfter
    #expect(try f.store.resulted([old.id], succeeded: true, after: after)[old.id] == ["a"])
}

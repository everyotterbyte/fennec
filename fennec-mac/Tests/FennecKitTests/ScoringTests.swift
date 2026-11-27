import Foundation
import Testing
@testable import FennecKit

@Test func alignmentAndScoringCoverInsertionsDeletionNumbersAndUnicode() {
    var score = Score()
    score.add(reference: "Hello, world 42.", hypothesis: "hello world forty two", latency: 2)
    #expect(score.errors == 2)
    #expect(score.words == 3)
    #expect(abs(score.wer! - 2.0/3) < 0.000001)
    #expect(Score().wer == nil)
    #expect(Words.consensus(["send the report", "send a report", "send the report tomorrow"]) == "send the report")
    let pairs = Words.align(["a", "b", "c"], ["a", "extra", "b", "c"])
    #expect(pairs.filter { $0.reference == nil }.count == 1)
    #expect(pairs.compactMap(\.reference) == [0, 1, 2])
    #expect(pairs.compactMap(\.hypothesis) == [0, 1, 2, 3])
}

// The Design 2.0 prototype's example dictation: Fennec v1 is the speaker's own model.
private let heard: [(model: String, text: String)] = [
    ("imported:fennec-v1", "Can we move the physio appointment to fry up at half past ten"),
    ("scribe", "Can we move the physio appointment to fry up at half past ten?"),
    ("universal", "Can we move the fizzy oh appointment to fry day at half past ten?"),
    ("mai", "Can we move the fizzy oh appointment to fry up at half passed ten?")
]

@Test func marksAreUnsureOnAnEvenSplitLLMWhereNoModelHeardAndNothingWithAMajority() throws {
    let guess = "Can we move the physio appointment to Friday at half past ten?"
    let marks = Mark.marks(guess: guess, transcripts: heard, llm: "GPT-6 Luna")
    #expect(marks.map(\.word) == ["physio", "Friday"])
    // 2–2: unsure, with the other reading and its models.
    #expect(marks[0].kind == .unsure)
    #expect(marks[0].sources == ["imported:fennec-v1", "scribe"])
    #expect(marks[0].readings == [Mark.Reading(text: "fizzy oh", sources: ["universal", "mai"])])
    #expect((guess as NSString).substring(with: marks[0].range) == "physio")
    // No model heard it: the LLM's word, with every reading the models have, most models first.
    #expect(marks[1].kind == .llm)
    #expect(marks[1].sources == ["GPT-6 Luna"])
    #expect(marks[1].readings == [Mark.Reading(text: "fry up", sources: ["imported:fennec-v1", "scribe", "mai"]), Mark.Reading(text: "fry day", sources: ["universal"])])
    #expect(marks.allSatisfy { $0.outcome == .notLookedAt && $0.picked == nil })
    // 3–1 ("past", "passed") and a missing question mark are not marked; one transcript marks nothing.
    #expect(!marks.contains { $0.word == "past" || $0.word == "ten" })
    #expect(Mark.marks(guess: guess, transcripts: [heard[0]], llm: "GPT-6 Luna").isEmpty)
}

@Test func consensusVotesWordByWordAndMarksEveryWordTheModelsDidNotAllHave() throws {
    // An even split ("physio" or "fizzy oh") takes the first model in the ranking: the speaker's own.
    let guess = Words.consensus(heard.map(\.text), ranking: [0, 1, 2, 3])
    #expect(guess == "Can we move the physio appointment to fry up at half past ten?")
    #expect(Words.consensus(heard.map(\.text), ranking: [2, 0, 1, 3]) == "Can we move the fizzy oh appointment to fry up at half past ten?")
    let marks = Mark.marks(guess: guess, transcripts: heard, llm: nil)
    #expect(marks.map(\.word) == ["physio", "up", "past"])
    #expect(marks.allSatisfy { $0.kind == .unsure })
    #expect(marks[1].readings == [Mark.Reading(text: "day", sources: ["universal"])])
    #expect(marks[1].sources == ["imported:fennec-v1", "scribe", "mai"])
    #expect(marks[2].readings == [Mark.Reading(text: "passed", sources: ["mai"])])
    // Words the models all agree on keep their punctuation, even standing alone.
    #expect(Words.consensus(["Please send it — today.", "Please send it — today."]) == "Please send it — today.")
    #expect(Words.consensus(["Hello , world !", "Hello , world !", "Hello world"]) == "Hello , world !")
    // A word most models add is kept; one only one adds is not.
    #expect(Words.consensus(["send it now", "send it right now", "send it right now"]) == "send it right now")
    #expect(Words.consensus(["send it now", "send it now", "send it right now"]) == "send it now")
}

@Test func marksCoverWholePhrasesSoEveryReadingPicksIntoCorrectText() throws {
    func picked(_ guess: String, _ mark: Mark, _ reading: Int = 0) -> String { (guess as NSString).replacingCharacters(in: mark.range, with: mark.readings[reading].text) }
    // Neighbouring disputed words are one mark: "fizzy oh" against "physio", not "fizzy" and "oh" apart.
    let fizzy = Words.consensus(heard.map(\.text), ranking: [2, 0, 1, 3])
    let marks = Mark.marks(guess: fizzy, transcripts: heard, llm: nil)
    #expect(marks.map(\.word) == ["fizzy oh", "up", "past"])
    #expect(marks[0].readings == [Mark.Reading(text: "physio", sources: ["imported:fennec-v1", "scribe"])])
    #expect(picked(fizzy, marks[0]) == "Can we move the physio appointment to fry up at half past ten?")
    // A word the guess leaves out is marked with the words around it.
    let models = [("a", "I do not consent."), ("b", "I do not consent.")]
    let missing = Mark.marks(guess: "I do consent.", transcripts: models, llm: "GPT-6 Luna")
    #expect(missing.map(\.word) == ["do consent"] && missing.first?.kind == .llm)
    #expect(missing.first?.readings == [Mark.Reading(text: "do not consent", sources: ["a", "b"])])
    #expect(picked("I do consent.", missing[0]) == "I do not consent.")
    // A word the models left out is offered with the word before it, so picking removes it cleanly.
    let added = Mark.marks(guess: "I do not consent.", transcripts: [("a", "I do consent."), ("b", "I do consent.")], llm: "GPT-6 Luna")
    #expect(added.map(\.word) == ["do not"] && added.first?.readings.map(\.text) == ["do"])
    #expect(picked("I do not consent.", added[0]) == "I do consent.")
    // One model of two: unsure, with the other reading.
    let split = Mark.marks(guess: "I do consent.", transcripts: [("a", "I do consent."), ("b", "I do not consent.")], llm: "GPT-6 Luna")
    #expect(split.first?.kind == .unsure && split.first?.sources == ["a"] && split.first?.readings.map(\.text) == ["do not consent"])
}

@Test func finalsStoreMarksWithOutcomesAndOlderFinalsStillLoad() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let (take, p) = try f.take()
    let ids = try heard.map { try f.transcript(take, p, model: $0.model, text: $0.text) }
    let guessText = "Can we move the physio appointment to Friday at half past ten?"
    let guess = try f.store.addConsolidation(recordingID: take.id, inputs: ids, method: "openai", version: "consolidation-v2", result: Inference(text: guessText, latency: 1), error: nil)
    var marks = Mark.marks(guess: guessText, transcripts: heard, llm: "GPT-6 Luna")
    marks[0].outcome = .kept
    marks[1].outcome = .picked; marks[1].picked = marks[1].readings[0]
    var wrong = marks; wrong[0].location += 1
    #expect(throws: (any Error).self) { _ = try f.store.approve(recordingID: take.id, consolidationID: guess, text: "x", marks: wrong) }
    _ = try f.store.approve(recordingID: take.id, consolidationID: guess, text: "Can we move the physio appointment to fry up at half past ten?", marks: marks)
    #expect(try f.store.marks(take.id) == marks)
    try f.store.editFinal(recordingID: take.id, text: "Can we move the physio appointment to Friday at half past ten?")
    #expect(try f.store.marks(take.id) == marks)

    // A final from before Design 2.0 holds its guess-again and say-it-again requests in `edits`; it still loads.
    let (old, op) = try f.take()
    let input = try f.transcript(old, op, model: "A", text: "wrong words")
    let event = Correction(kind: "say-again", text: "wrong words", selection: "wrong", location: 0, length: 5, promptVersion: "respeak-v1", alternatives: ["right"], picked: "right", latency: 0, cost: 0)
    try f.addCorrection(old.id, event)
    try f.approve(old, input, text: "right words")
    let edits = String(data: try JSONEncoder().encode([event]), encoding: .utf8)!.replacingOccurrences(of: "'", with: "''")
    sql(f.root, "UPDATE finals SET edits = '\(edits)' WHERE recording_id = '\(old.id)'")
    #expect(try f.store.marks(old.id).isEmpty)
    #expect(try f.store.corrections(old.id).first?.kind == "say-again")
    #expect(try f.store.recordings().first { $0.id == old.id }?.finalText == "right words")
}

@Test func fairScoresUseNewestSuccessfulAttemptsAndFinalAndExcludeClipsAndCancelled() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let (first, p1) = try f.take()
    let a = try f.transcript(first, p1, model: "A", text: "hello world forty two")
    _ = try f.transcript(first, p1, model: "B", text: "Hello world 42.")
    try f.approve(first, a, text: "old final")
    try f.approve(first, a, text: "Hello world 42.")
    let (second, p2) = try f.take()
    let a2 = try f.transcript(second, p2, model: "A", text: "send the report")
    _ = try f.transcript(second, p2, model: "B", text: "send report")
    _ = try f.transcript(second, p2, model: "B", text: nil, error: "offline")
    try f.approve(second, a2, text: "send report")
    let (cancelled, pc) = try f.take()
    _ = try f.transcript(cancelled, pc, model: "A", text: "ignored"); try f.store.markCancelled(cancelled.id)
    let (clip, pp) = try f.take(parent: first.id)
    let c = try f.transcript(clip, pp, model: "A", text: "clip words"); try f.approve(clip, c, text: "clip words")
    #expect(try f.store.recordings().count == 3)
    #expect(try f.store.recordings(includeClips: true).count == 4)
    let fair = try f.store.scores(models: ["A", "B"])
    #expect(fair["A"]?.count == 2)
    #expect(fair["B"]?.wer == 0)
    #expect(fair["A"]?.errors == 3)
    let own = try f.store.scores(models: ["A", "B"], fair: false)
    #expect(own["A"]?.count == 2)
    #expect(own["A"]?.errors == 3)
    #expect(own["A"]?.words == 5)
    #expect(try f.store.scores(models: ["missing"])["missing"]?.wer == nil)
    #expect(try f.store.transcripts(first.id).first?.cost == 0.1)
}

@Test func modelsInUseAreComparedOnTheSameDictationsYoursOnlyAfterItWasMade() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    // Before the speaker's model: A and B heard it. After: all three.
    let old = try f.dictation([("A", "send the report"), ("B", "send a report")], final: "send the report", guess: "send the report")
    let new = try f.dictation([("A", "call me back"), ("B", "call me back"), ("imported:v1", "call me")], final: "call me back", guess: "call me")
    let onlyA = try f.dictation([("A", "hello there")], final: "hello there")
    sql(f.root, """
        UPDATE recordings SET created_at = '2026-10-01T00:00:00Z' WHERE id = '\(old.id)';
        UPDATE recordings SET created_at = '2026-11-01T00:00:00Z' WHERE id = '\(new.id)';
        UPDATE recordings SET created_at = '2026-11-02T00:00:00Z' WHERE id = '\(onlyA.id)';
        """)
    let since = ["imported:v1": "2026-10-15T00:00:00Z"]
    let fair = try f.store.scores(models: ["A", "B", "imported:v1", Store.guess], since: since)
    // Only the dictation every model in use heard after the speaker's model was made.
    #expect(fair["A"]?.count == 1 && fair["B"]?.count == 1 && fair["imported:v1"]?.count == 1)
    #expect(fair["imported:v1"]?.wer == 1.0 / 3)
    // The combined guess is scored on that same set, and reaches the speaker after the slowest model and the LLM.
    #expect(fair[Store.guess]?.count == 1 && fair[Store.guess]?.wer == 1.0 / 3)
    #expect(fair[Store.guess]?.medianTotal == 2.5 && fair[Store.guess]?.median == 0.5)
    // Without the speaker's model, the set starts earlier; every other model is scored on what it heard.
    #expect(try f.store.scores(models: ["A", "B"])["A"]?.count == 2)
    let others = try f.store.scores(models: ["A", "imported:v1"], fair: false, since: since)
    #expect(others["A"]?.count == 3 && others["imported:v1"]?.count == 1)
    #expect(others["A"]?.early == true && Score.trusted == 30)
    // Nothing billed yet; nothing before an LLM combined one.
    #expect(try f.store.combiningCost(method: "openai") == 0 && f.store.combiningCost(method: "anthropic") == nil)
    // The guess reached the speaker after its own inputs, not after whichever models are compared now.
    let (late, p) = try f.take()
    let quick = try f.store.addTranscript(recordingID: late.id, processedID: p, model: "A", text: "see you soon", error: nil, startedAt: "now", latency: 1)
    _ = try f.store.addTranscript(recordingID: late.id, processedID: p, model: "B", text: "see you soon", error: nil, startedAt: "now", latency: 5)
    let shown = try f.store.addConsolidation(recordingID: late.id, inputs: [quick], method: "openai", version: "consolidation-v2", result: Inference(text: "see you soon", latency: 0.5, cost: 0.002), error: nil)
    _ = try f.store.approve(recordingID: late.id, consolidationID: shown, text: "see you soon")
    sql(f.root, "UPDATE recordings SET created_at = '2026-11-03T00:00:00Z' WHERE id = '\(late.id)';")
    #expect(try f.store.scores(models: ["A", "B", Store.guess], since: ["A": "2026-11-03T00:00:00Z"])[Store.guess]?.totals == [1.5])
    // What combining costs a minute of dictation: $0.002 over four recordings of 0.2 s each.
    #expect(abs(try #require(try f.store.combiningCost(method: "openai")) - 0.15) < 1e-9)
    // With none in common, scores are unavailable, not zero.
    #expect(try f.store.scores(models: ["A", "imported:v1"], since: ["imported:v1": "2027-01-01T00:00:00Z"])["A"]?.wer == nil)
}

@Test func heldOutDictationsCountForYourModelThoughRecordedBeforeItWasMade() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    // Both before the speaker's model was made; only the first was held out from its training, and it heard that one.
    let held = try f.dictation([("A", "send the report"), ("B", "send a report"), ("imported:v1", "send the report")], final: "send the report")
    let trained = try f.dictation([("A", "call me back"), ("B", "call me back"), ("imported:v1", "call me back")], final: "call me back")
    sql(f.root, "UPDATE recordings SET created_at = '2026-10-01T00:00:00Z' WHERE id IN ('\(held.id)', '\(trained.id)');")
    let since = ["imported:v1": "2026-10-15T00:00:00Z"]
    #expect(try f.store.scores(models: ["A", "imported:v1"], since: since)["A"]?.wer == nil)
    // Noted once, and only dictations still in Fennec.
    #expect(try f.store.addHeldout(model: "imported:v1", recordings: [held.id, "gone"]) == 1)
    #expect(try f.store.addHeldout(model: "imported:v1", recordings: [held.id]) == 0)
    #expect(try f.store.heldoutTakes() == ["imported:v1": [held.id]])
    // The models in use and the speaker's model on the held-out dictation, never on the one it trained on.
    let fair = try f.store.scores(models: ["A", "B", "imported:v1", Store.guess], since: since)
    #expect(fair["A"]?.count == 1 && fair["B"]?.count == 1 && fair["imported:v1"]?.count == 1 && fair[Store.guess]?.count == 1)
    #expect(fair["imported:v1"]?.wer == 0 && fair["B"]?.wer == 1.0 / 3)
    // Scoring says a held-out dictation counted, and for which model.
    #expect(fair["imported:v1"]?.heldout == 1 && fair["A"]?.heldout == 0)
    #expect(try f.store.scores(models: ["imported:v1"], fair: false, since: since)["imported:v1"]?.count == 1)
    // Another model of the voice doesn't share them.
    #expect(try f.store.scores(models: ["imported:v2"], fair: false, since: ["imported:v2": "2026-10-15T00:00:00Z"])["imported:v2"]?.count == 0)
    // Removing the model forgets its notes; deleting the dictation deletes them, and they never come back.
    try f.store.addHeldout(model: "imported:v2", recordings: [held.id])
    try f.store.forgetHeldout(model: "imported:v2")
    #expect(try f.store.heldoutTakes() == ["imported:v1": [held.id]])
    try f.store.deleteConfirmed([held.id])
    #expect(try f.store.heldoutTakes().isEmpty)
    #expect(try f.store.addHeldout(model: "imported:v1", recordings: [held.id]) == 0)
}

/// Slices what the rule still needs, as the comparer does off the main actor, and answers how many texts that was.
@discardableResult func slice(_ store: Store, _ since: [String: String]) throws -> Int {
    let texts = try store.unslicedTexts(since: since)
    store.addSlices(Dictionary(uniqueKeysWithValues: texts.map { ($0, TrainerSlice.of(String(decoding: $0, as: UTF8.self))) }))
    return texts.count
}

@Test func withoutAServerListFennecWorksOutTheHeldOutDictationsByTheTrainersRuleConservatively() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    func take(_ final: String) throws -> Recording { try f.dictation([("A", "a"), ("imported:v1", "a")], final: final) }
    let held = try take("Note number 1: send the report to Ana.")
    let edited = try take("Note number 12: send the report to Ana.")
    let trained = try take("Please book the physio for Thursday at 10 am.")
    let nfd = try take("seed 1 newE\u{301}tat"), nfc = try take("seed 1 new\u{C9}tat")
    let wasTrained = try take("Please book the physio for Thursday at 10 am.")
    let fixed = try take("Note number 1: send the report to Ana.")
    let odd = try take("seed 0 \u{1FAE9}")
    // wasTrained once had a training-slice text, then was changed to a held-out one, all before the model.
    sql(f.root, """
        UPDATE recordings SET created_at = '2026-10-01T00:00:00Z';
        UPDATE finals SET created_at = '2026-10-02T00:00:00Z';
        UPDATE finals SET created_at = '2026-11-01T00:00:00Z' WHERE recording_id = '\(edited.id)';
        INSERT INTO finals (recording_id, text, consolidation_id, outcome, created_at)
            SELECT recording_id, 'Note number 12: send the report to Ana.', consolidation_id, outcome, '2026-10-03T00:00:00Z' FROM finals WHERE recording_id = '\(wasTrained.id)';
        INSERT INTO server_changes (id, session_id, recording_id, kind, base_text_version, text, at, state)
            VALUES ('c1', 's', '\(fixed.id)', 'text', 'v', NULL, '2026-10-02T00:00:00Z', 'kept');
        """)
    let since = ["imported:v1": "2026-10-15T00:00:00+00:00"]
    // Nothing counts before its texts are sliced; then only those every text of which the rule holds out, never edited
    // after the model, never fixed on the web, and on texts the rule can be trusted on. NFC and NFD are two texts.
    #expect(try f.store.heldoutTakes(since: since).isEmpty)
    #expect(try slice(f.store, since) == 6 && slice(f.store, since) == 0)
    #expect(try f.store.heldoutTakes(since: since) == ["imported:v1": [held.id, nfd.id]])
    _ = (trained, nfc, odd)
    let fair = try f.store.scores(models: ["A", "imported:v1"], since: since)
    #expect(fair["imported:v1"]?.count == 2 && fair["imported:v1"]?.heldout == 2 && fair["A"]?.count == 2)
    // A model from a server waits for its list, and keeps it once it came, even an empty one.
    try f.store.recordModel("mod_1", session: "s", name: "v1", imported: true, catalogID: "imported:v1")
    #expect(try f.store.heldoutTakes(since: since).isEmpty)
    try f.store.markModelConfirmed("mod_1")
    #expect(try f.store.heldoutTakes(since: since).isEmpty)
    try f.store.noteHeldoutList("mod_1", catalogID: "imported:v1", recordings: [])
    #expect(try f.store.heldoutTakes(since: since).isEmpty)
    try f.store.noteHeldoutList("mod_1", catalogID: "imported:v1", recordings: [edited.id])
    #expect(try f.store.heldoutTakes(since: since) == ["imported:v1": [edited.id]])
    // Its dictations deleted, the list still stands: the rule never takes over.
    try f.store.deleteConfirmed([edited.id])
    #expect(try f.store.heldoutTakes(since: since).isEmpty)
    // A session that ended: finished with every fix collected, the rule applies; otherwise never.
    try f.store.recordModel("mod_2", session: "s", name: "v2", imported: true, catalogID: "imported:v2")
    try f.store.recordModel("mod_3", session: "s", name: "v3", imported: true, catalogID: "imported:v3")
    let both = ["imported:v2": since["imported:v1"]!, "imported:v3": since["imported:v1"]!]
    #expect(try f.store.heldoutTakes(since: both).isEmpty)
    try f.store.forgetSession(collected: true)
    #expect(try f.store.heldoutTakes(since: both) == ["imported:v2": [held.id, nfd.id], "imported:v3": [held.id, nfd.id]])
    try f.store.recordModel("mod_3", session: "s", name: "v3", imported: true, catalogID: "imported:v3")
    try f.store.forgetSession(collected: false)
    #expect(try f.store.heldoutTakes(since: both) == ["imported:v2": [held.id, nfd.id]])
}

@Test func slicesAreKeptByTheTextsBytesWhicheverComesFirst() throws {
    for order in [["seed 1 new\u{C9}tat", "seed 1 newE\u{301}tat"], ["seed 1 newE\u{301}tat", "seed 1 new\u{C9}tat"]] {
        let f = try DataFixture(); defer { f.cleanup() }
        let since = ["imported:v1": "2026-10-15T00:00:00+00:00"]
        // By position: a Swift dictionary would take the two texts for one key.
        var ids: [String] = []
        for text in order {
            ids.append(try f.dictation([("A", "a")], final: text).id)
            sql(f.root, "UPDATE recordings SET created_at = '2026-10-01T00:00:00Z'; UPDATE finals SET created_at = '2026-10-02T00:00:00Z';")
            try slice(f.store, since)
        }
        // Only the NFD one is held out, though Swift calls the two texts equal.
        #expect(try f.store.heldoutTakes(since: since) == ["imported:v1": [ids[order[0].unicodeScalars.count > order[1].unicodeScalars.count ? 0 : 1]]])
    }
}

@Test func wordsYouHadToFixAreTheGuessAgainstTheTextNextToTheBestSingleModel() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    _ = try f.dictation([("A", "send the report today"), ("B", "send report today")], final: "send the report today", guess: "send the report today")
    _ = try f.dictation([("A", "call me back now"), ("B", "call me back now")], final: "call me back now", guess: "call me back")
    let fixedOut = try f.dictation([("A", "x y z w")], final: "one two three four", guess: "x y z w")
    try f.store.setUse([fixedOut.id], .leftOut)
    let old = try f.dictation([("C", "hello")], final: "hello")
    sql(f.root, "UPDATE recordings SET created_at = '2026-01-01T00:00:00Z' WHERE id = '\(old.id)';")
    let result = try f.store.wordsFixed()
    // 1 word of 8 fixed, over 2 dictations; A heard both with none wrong, B one wrong.
    #expect(result.fixed.count == 2 && result.fixed.wer == 1.0 / 8)
    #expect(result.best?.model == "A" && result.best?.score.wer == 0)
}

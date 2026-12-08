import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

@Test func aRewriteIsFlaggedOnlyWhenTheModelsAgreeOnSomethingElse() {
    let said = "Sorry, I can’t make it tonight. Let’s do next week instead."
    let heard = ["I’ll be there around eight if the bus is on time.", "I’ll be there round eight if the bus is on time.", "I’ll be there around eight if the boss is on time"]
    #expect(CheckReason.rewrote(final: said, heard: heard))
    // Heavy corrections are normal: the models share words with the text, or disagree with each other.
    #expect(!CheckReason.rewrote(final: "Can we move the physio appointment to Friday at half past ten?",
                                 heard: ["Can we move the fizzy oh appointment to fry up at half passed ten", "Can we move the physio appointment to fry day at half past ten?"]))
    #expect(!CheckReason.rewrote(final: said, heard: ["I’ll be there around eight if the bus is on time.", "The ferry leaves the harbour a little after seven."]))
    // One model can't agree with itself, and a few words are too few to tell.
    #expect(!CheckReason.rewrote(final: said, heard: [heard[0]]))
    #expect(!CheckReason.rewrote(final: "OK", heard: ["okay", "okay"]))
    // Long transcripts don't lift a short text over the minimum: "Okay" is a correction, not a rewrite.
    #expect(!CheckReason.rewrote(final: "Okay", heard: ["please send the report tomorrow", "please send the report tomorrow"]))
    // Words wrong count against the pasted text, as Scoring does: 8 of its 4 words wrong is a rewrite.
    let eight = "please send the whole report to everyone tomorrow"
    #expect(CheckReason.rewrote(final: "one two three four", heard: [eight, eight]))
}

@Test func approvalFlagsARewriteAndAnswersRecoveredAndFailedOnes() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let models = [("A", "I’ll be there around eight if the bus is on time."), ("B", "I’ll be there round eight if the bus is on time.")]
    let rewrote = try f.dictation(models, final: "Sorry, I can’t make it tonight. Let’s do next week instead.")
    #expect(rewrote.toCheck == .rewrote && rewrote.use == .training && !rewrote.trains && !rewrote.scores)
    let fixed = try f.dictation(models, final: "I’ll be there around eight if the bus is late.")
    #expect(fixed.toCheck == nil && fixed.trains && fixed.scores)

    // Held out of training exports and scoring until answered.
    let output = f.root.appendingPathComponent("export")
    try f.store.export(to: output)
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("manifest.json"))) as! [String: Any]
    #expect((manifest["dictations"] as! [[String: Any]]).map { $0["id"] as? String } == [fixed.id])
    #expect(try f.store.scores(models: ["A"], fair: false)["A"]?.count == 1)
    #expect(try f.store.testSets().first?.count == 1)

    // Yes, it's right: only the flag changes, never the text.
    try f.store.answerCheck(rewrote.id)
    #expect(try f.recording(rewrote.id).toCheck == nil && f.recording(rewrote.id).finalText == "Sorry, I can’t make it tonight. Let’s do next week instead.")
    #expect(try f.store.scores(models: ["A"], fair: false)["A"]?.count == 2)
    // Leave it out sets the use; Edit the text saves the speaker's text, which answers the question too.
    let left = try f.dictation(models, final: "Sorry, I can’t make it tonight. Let’s do next week instead.")
    try f.store.answerCheck(left.id, use: .leftOut)
    #expect(try f.recording(left.id).use == .leftOut && f.recording(left.id).toCheck == nil && !f.recording(left.id).scores)
    let edited = try f.dictation(models, final: "Sorry, I can’t make it tonight. Let’s do next week instead.")
    try f.store.editFinal(recordingID: edited.id, text: "Sorry, I can’t make it tonight.")
    #expect(try f.recording(edited.id).toCheck == nil && f.recording(edited.id).finalText == "Sorry, I can’t make it tonight.")

    // No model answered: to check, with why, until the speaker reviews it.
    let (failed, p) = try f.take()
    _ = try f.transcript(failed, p, model: "A", text: nil, error: "Timed out")
    try f.store.markFailed(failed.id, error: "A: Timed out", noModelAnswered: true)
    #expect(try f.recording(failed.id).toCheck == .failed && f.recording(failed.id).error == "A: Timed out")
    // Later answers nothing; cancelling the review keeps it to check.
    try f.store.markCancelled(failed.id)
    #expect(try f.recording(failed.id).toCheck == .failed)
    try f.approve(failed, try f.transcript(failed, p, model: "B", text: "send it"), text: "send it")
    #expect(try f.recording(failed.id).toCheck == nil)
    // A capture failure is not to check: no model was asked.
    let (quiet, _) = try f.take()
    try f.store.markFailed(quiet.id, error: "The microphone stopped.")
    #expect(try f.recording(quiet.id).toCheck == nil)
}

@Test func aRecoveredDictationIsToCheckButATestTakeIsNot() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let take = try f.store.beginRecording(microphone: Microphone(uid: "m", name: "Mic"), targetName: "Notes", targetBundleID: "notes")
    let set = try f.store.createRecordedSet(name: "Voice test", phrases: [TestPhrase(id: "p1", category: "Everyday", text: "Hello there", spokenHint: nil)])
    let test = try f.store.beginTestTake(set: set, phrase: TestPhrase(id: "p1", category: "Everyday", text: "Hello there", spokenHint: nil), microphone: Microphone(uid: "m", name: "Mic"))
    // Cut off by a crash: the audio written so far, never finished.
    for recording in [take, test] { try WAVWriter(destination: f.store.url(for: recording.path), sampleRate: 16_000).append([Float](repeating: 0.1, count: 1_600)) }
    #expect(try f.store.recover() == 2)
    #expect(try f.recording(take.id).toCheck == .recovered && f.recording(take.id).status == .recovered)
    #expect(try f.store.recordings(includeTestSets: true).first { $0.id == test.id }?.toCheck == nil)
    #expect(try f.store.recordings(includeTestSets: true).first { $0.id == test.id }?.use == .leftOut)
}

@Test func usesSetSeveralDictationsAndChangeExportsAndScores() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let a = try f.dictation([("A", "send the report")], final: "send the report")
    let b = try f.dictation([("A", "call me")], final: "call me back")
    let c = try f.dictation([("A", "hello")], final: "hello")
    #expect([a, b, c].allSatisfy { $0.use == .training })
    try f.store.setUse([a.id, b.id], .leftOut)
    #expect(try f.recording(a.id).use == .leftOut && f.recording(b.id).use == .leftOut && f.recording(c.id).use == .training)
    // Left out neither scores nor trains.
    #expect(try f.store.scores(models: ["A"], fair: false)["A"]?.count == 1)
    try f.store.setUse([a.id, b.id], .training)
    #expect(try f.store.scores(models: ["A"], fair: false)["A"]?.count == 3)
    // A stored Not for training, retired, reads as Left out.
    sql(f.root, "UPDATE recordings SET use = 'scoring' WHERE id = '\(a.id)'")
    try f.store.setUse([b.id], .leftOut)
    #expect(try f.recording(a.id).use == .leftOut)
    #expect(try f.store.scores(models: ["A"], fair: false)["A"]?.count == 1)
    let output = f.root.appendingPathComponent("export")
    try f.store.export(to: output)
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("manifest.json"))) as! [String: Any]
    #expect((manifest["dictations"] as! [[String: Any]]).map { $0["id"] as? String } == [c.id])
}

@Test func historyEditsAddAFinalAndUncheckedDictationsStayOutOfExports() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let (take, p) = try f.take(), (kept, kp) = try f.take(), (unreviewed, _) = try f.take()
    let input = try f.transcript(take, p, model: "A", text: "send the report")
    try f.approve(take, input, text: "send report")
    try f.approve(kept, try f.transcript(kept, kp, model: "A", text: "kept words"), text: "kept words")
    try f.store.editFinal(recordingID: take.id, text: "send the report")
    #expect(try f.store.recordings().first { $0.id == take.id }?.finalText == "send the report")
    #expect(try f.store.scores(models: ["A"], fair: false)["A"]?.errors == 0)
    #expect(throws: (any Error).self) { try f.store.editFinal(recordingID: take.id, text: "  ") }
    #expect(throws: (any Error).self) { try f.store.editFinal(recordingID: unreviewed.id, text: "words") }
    #expect(try f.store.recordings().allSatisfy { $0.use == .training })
    try f.store.setUse([take.id], .leftOut)
    #expect(try f.store.recordings().first { $0.id == take.id }?.use == .leftOut)
    let output = f.root.appendingPathComponent("export")
    try f.store.export(to: output, selected: [take.id, kept.id])
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("manifest.json"))) as! [String: Any]
    #expect((manifest["dictations"] as! [[String: Any]]).map { $0["id"] as? String } == [kept.id])
    #expect(try f.store.scores(models: ["A"], fair: false)["A"]?.count == 1)
}

@Test func transcriptRerunsAndNewFinalsKeepHistory() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let take = try fixture.begin()
    let result = ProcessedAudio(duration: 1, pausesShortened: 0, noSpeech: false)
    let processed = try fixture.store.addProcessed(recordingID: take.id, path: "first.wav", result: result)
    let first = try fixture.store.addTranscript(recordingID: take.id, processedID: processed, model: "apple:speech-transcriber", text: "First reading", error: nil, startedAt: "now", latency: 1)
    let guess = try fixture.store.addConsensus(recordingID: take.id, transcriptID: first, text: "First reading")
    let firstFinal = try fixture.store.approve(recordingID: take.id, consolidationID: guess, text: "First correction")
    try fixture.store.markPasted(finalID: firstFinal)
    _ = try fixture.store.addTranscript(recordingID: take.id, processedID: processed, model: "apple:speech-transcriber", text: nil, error: "offline", startedAt: "later", latency: 2)
    _ = try fixture.store.approve(recordingID: take.id, consolidationID: guess, text: "Second correction")
    let rows = try fixture.store.transcripts(take.id)
    #expect(rows.count == 2)
    #expect(rows.last?.text == "First reading")
    #expect(try fixture.store.recordings().first?.finalText == "Second correction")
    #expect(try fixture.store.recordings().first?.guess == "First reading")
    // Cancelling another review must not unapprove an already approved take.
    try fixture.store.markCancelled(take.id)
    #expect(try fixture.store.recordings().first?.status == .approved)
}

@Test func correctionLedgerRetainsEventsAndShowsOneCompleteRequest() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let (take, processed) = try f.take()
    let transcript = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "retired-model", text: "words", error: nil, startedAt: "2026-10-16T00:00:00Z", latency: 1, params: "{\"name\":\"Removed model name\"}")
    #expect(try f.store.knownModels()["retired-model"] == "Removed model name")
    // Each request was logged as it went: asked, answered, then picked.
    var event = Correction(kind: "guess-again", text: "wrong words", selection: "wrong", location: 0, length: 5, promptVersion: "correction-v1", alternatives: [], latency: 0, cost: 0)
    try f.addCorrection(take.id, event)
    event.alternatives = ["right"]; event.cost = 0.01
    try f.addCorrection(take.id, event)
    event.picked = "right"; try f.addCorrection(take.id, event)
    #expect(try f.store.corrections(take.id).count == 1)
    #expect(try f.store.corrections(take.id).first?.picked == "right")
    #expect(sql(f.root, "SELECT event FROM corrections").count == 3)
    try f.approve(take, transcript, text: "words")
}

@Test func exportRetainsRawAndCorrectionClipsAndConfirmedDeleteKeepsExports() throws {
    let f = try DataFixture(); defer { f.cleanup() }
    let (take, p) = try f.take(), (other, _) = try f.take()
    let input = try f.transcript(take, p, model: "A", text: "wrong words")
    try f.approve(take, input, text: "right words")
    let (clip, cp) = try f.take(parent: take.id)
    _ = try f.transcript(clip, cp, model: "A", text: "right")
    try f.addCorrection(take.id, Correction(kind: "say-again", text: "wrong words", selection: "wrong", location: 0, length: 5, clipID: clip.id, promptVersion: "respeak-v1", alternatives: ["right"], picked: "right", latency: 0, cost: 0))
    let raw = try f.store.url(for: take.path), original = try Data(contentsOf: raw)
    let output = f.root.appendingPathComponent("export")
    try f.store.export(to: output)
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("manifest.json"))) as! [String: Any]
    #expect(manifest["format"] as? Int == 1)
    let dictations = manifest["dictations"] as! [[String: Any]]
    #expect(dictations.count == 1)
    #expect(dictations[0]["final_text"] as? String == "right words")
    let clips = dictations[0]["respeaks"] as! [[String: Any]]
    #expect(clips.count == 1)
    #expect(clips[0]["selection"] as? String == "wrong")
    #expect(clips[0]["inserted"] as? String == "right")
    #expect(try Data(contentsOf: raw) == original)
    #expect(throws: (any Error).self) { try f.store.export(to: output) }
    try f.store.deleteConfirmed([take.id])
    #expect(!FileManager.default.fileExists(atPath: raw.path))
    #expect(try f.store.recordings(includeClips: true).map(\.id) == [other.id])
    #expect(try f.store.transcripts(clip.id).isEmpty)
    #expect(try f.store.corrections(take.id).isEmpty)
    #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent(clips[0]["audio"] as! String).path))
}

@Test func anEarlierDatabaseKeepsEveryDictationAndMapsItsTrainingFlag() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-migration-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let ids: [String], count: Int
    do {
        let f = try DataFixture(root: root)
        let training = try f.dictation([("A", "send the report")], final: "send the report")
        let scoring = try f.dictation([("A", "call me")], final: "call me")
        let (recovered, _) = try f.take()
        let (failed, p) = try f.take()
        _ = try f.transcript(failed, p, model: "A", text: nil, error: "Timed out")
        let (cancelled, _) = try f.take()
        let set = try f.store.createRecordedSet(name: "Voice test", phrases: [TestPhrase(id: "p1", category: "Everyday", text: "Hello there", spokenHint: nil)])
        let test = try f.store.beginTestTake(set: set, phrase: TestPhrase(id: "p1", category: "Everyday", text: "Hello there", spokenHint: nil), microphone: Microphone(uid: "m", name: "Mic"))
        count = try f.store.recordings(includeClips: true, includeTestSets: true).count
        // The schema before Design 2.0: a for-training flag, no use and no To check.
        sql(f.root, """
            ALTER TABLE recordings DROP COLUMN use; ALTER TABLE recordings DROP COLUMN to_check; ALTER TABLE recordings DROP COLUMN language; ALTER TABLE transcriptions DROP COLUMN language;
            ALTER TABLE recordings ADD COLUMN for_training INTEGER NOT NULL DEFAULT 1;
            UPDATE recordings SET for_training = 0 WHERE id IN ('\(scoring.id)', '\(test.id)');
            UPDATE recordings SET status = 'recovered' WHERE id = '\(recovered.id)';
            UPDATE recordings SET error = 'Every model failed.' WHERE id = '\(failed.id)';
            UPDATE recordings SET status = 'cancelled' WHERE id = '\(cancelled.id)';
            """)
        ids = [training.id, scoring.id, test.id, recovered.id, failed.id, cancelled.id]
    }
    // Opened again, as after updating the app.
    let all = try Store(root: root).recordings(includeClips: true, includeTestSets: true)
    #expect(all.count == count)
    func use(_ id: String) -> Use? { all.first { $0.id == id }?.use }
    func flag(_ id: String) -> CheckReason? { all.first { $0.id == id }?.toCheck }
    // No for training was stored as Not for training, which reads as Left out.
    #expect(use(ids[0]) == .training && use(ids[1]) == .leftOut && use(ids[2]) == .leftOut)
    #expect(sql(root, "SELECT use FROM recordings WHERE id = '\(ids[1])'") == ["scoring"])
    #expect(flag(ids[3]) == .recovered && flag(ids[4]) == .failed && flag(ids[5]) == nil && flag(ids[0]) == nil)
    #expect(all.first { $0.id == ids[0] }?.finalText == "send the report")
    // Every earlier recording and answer was English, so a dictation still reads its answers.
    #expect(all.allSatisfy { $0.language == "en" })
    #expect(try Store(root: root).transcripts(ids[0]).map(\.text) == ["send the report"])
}

@Test func suggestionsDictateThenTurnOnTrainAndTuneAndNotNowPostponesThem() {
    func takes(_ count: Int, minutes: Double = 0.5, from start: Int = 0, use: Use = .training, speech: Bool = false) -> [Recording] {
        (start..<start + count).map { i in
            Recording(id: "\(i)", path: "", createdAt: String(format: "2026-10-%02dT%02d:%02d:00Z", 1 + i / 1440, i / 60 % 24, i % 60), microphone: "Mic", targetName: "Notes",
                      status: .approved, duration: minutes * 60, finalText: "Text", error: nil, outcome: "pasted", parentID: nil, use: use, isTrainingSpeech: speech)
        }
    }
    let empty = Suggestions(recordings: [])
    #expect(empty.next == .dictate && empty.dictations == 0 && empty.target == 30)
    // Training speech counts in the minutes, not the dictations.
    let speech = Suggestions(recordings: takes(19) + takes(80, from: 19, speech: true))
    #expect(speech.next == .dictate && speech.dictations == 19 && speech.minutes == 49.5)

    // 20 dictations since Setup: Tune. Not now waits for 20 more.
    let twenty = takes(20)
    #expect(Suggestions(recordings: twenty).next == .tune)
    let tuned = Suggestions.Postponed(tune: twenty.last!.createdAt)
    #expect(Suggestions(recordings: twenty, postponed: tuned).next == nil)
    #expect(Suggestions(recordings: twenty + takes(19, from: 20), postponed: tuned).next == nil)
    #expect(Suggestions(recordings: twenty + takes(20, from: 20), postponed: tuned).next == .tune)

    // 30 minutes For training: Train. Left out and flagged dictations don't count. Not now waits 30 more minutes.
    let sixty = takes(60) + takes(20, from: 60, use: .leftOut)
    #expect(Suggestions(recordings: sixty, postponed: .init(tune: "2027")).next == .train)
    var flagged = takes(60); flagged[0].toCheck = .rewrote
    #expect(Suggestions(recordings: flagged, postponed: .init(tune: "2027")).minutes == 29.5)
    let later = Suggestions.Postponed(tune: "2027", train: sixty[59].createdAt)
    #expect(Suggestions(recordings: sixty + takes(59, from: 80), postponed: later).next == nil)
    #expect(Suggestions(recordings: sixty + takes(60, from: 80), postponed: later).next == .train)

    // After a model of your voice: Turn on until it is on, then Train when the new minutes match what it learned from.
    let cut = "2026-10-01T01:04:00Z" // after 64 takes: 32 minutes
    let off = Suggestions.Own(id: "imported:v1", name: "Fennec v1", createdAt: cut, on: false)
    let before = takes(64)
    let model = Suggestions(recordings: before + takes(10, from: 64), own: [off], postponed: .init(tune: "2027"))
    #expect(model.next == .turnOn("Fennec v1") && model.learnedFrom == 32 && model.minutes == 5 && model.target == 32)
    #expect(Suggestions(recordings: before, own: [off], postponed: .init(tune: "2027", turnOn: "imported:v1")).next == nil)
    let on = Suggestions.Own(id: "imported:v1", name: "Fennec v1", createdAt: cut, on: true)
    #expect(Suggestions(recordings: before + takes(63, from: 64), own: [on], postponed: .init(tune: "2027")).next == nil)
    #expect(Suggestions(recordings: before + takes(64, from: 64), own: [on], postponed: .init(tune: "2027")).next == .train)
    // A model that learned from 20 minutes asks again at 20 new minutes, not 30.
    let twentyCut = "2026-10-01T00:40:00Z", small = Suggestions.Own(id: "imported:v0", name: "Fennec v0", createdAt: twentyCut, on: true)
    let learned = Suggestions(recordings: takes(40) + takes(40, from: 40), own: [small], postponed: .init(tune: "2027"))
    #expect(learned.learnedFrom == 20 && learned.target == 20 && learned.next == .train)
    #expect(Suggestions(recordings: takes(40) + takes(39, from: 40), own: [small], postponed: .init(tune: "2027")).next == nil)
    // Turn on comes before Train and Tune.
    #expect(Suggestions(recordings: before + takes(64, from: 64), own: [off]).next == .turnOn("Fennec v1"))
}

@Test @MainActor func dictationRowsSayWhenWhatWasKeptAndTheWordsFixed() {
    let now = ISO8601DateFormatter().date(from: "2026-11-13T15:00:00Z")!
    #expect(Fennec.when("2026-11-13T09:20:00Z", now: now).hasPrefix("Today "))
    #expect(Fennec.when("2026-11-12T09:20:00Z", now: now).hasPrefix("Yesterday "))
    #expect(!Fennec.when("2026-10-01T09:20:00Z", now: now).contains("Today"))
    var take = Recording(id: "1", path: "", createdAt: "", microphone: "", targetName: "Mail", status: .approved, duration: 7, finalText: "Can we move it to Friday",
                         error: nil, outcome: "pasted", parentID: nil, guess: "Can we move it to fry up")
    #expect(take.wordsFixed == 2 && take.displayStatus == "Pasted")
    take.isTrainingSpeech = true
    #expect(take.wordsFixed == nil)
    let failed = Recording(id: "2", path: "", createdAt: "", microphone: "", targetName: "Mail", status: .unreviewed, duration: 7, finalText: nil,
                           error: "Timed out", outcome: nil, parentID: nil, toCheck: .failed)
    #expect(failed.displayStatus == "Failed" && failed.keptLine == "No model answered. The recording is kept.")
}

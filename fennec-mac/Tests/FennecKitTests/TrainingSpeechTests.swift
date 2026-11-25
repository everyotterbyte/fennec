import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

@Test @MainActor func trainingSpeechTakesBecomeApprovedForTrainingRecordingsOutsideAccuracy() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let training = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), training: true, phrases: phrases)
    training.startVoiceTest()
    #expect(training.session && training.setID == nil && training.index == 0)
    // Record again rejects the take under review; its audio is kept.
    training.record(); try await wait { training.take == .recording }
    training.stop()
    guard case .review(let rejected) = training.take else { Issue.record("No take to review"); return }
    training.record(); try await wait { training.take == .recording }
    training.stop(); training.keep()
    #expect(training.keptCount == 1 && training.index == 1 && training.take == .idle)

    let kept = try #require(f.app.history.first { $0.status == .approved })
    #expect(kept.isTrainingSpeech && kept.use == .training && kept.finalText == phrases[0].text && kept.targetName == "Training speech" && kept.displayStatus == "Kept")
    #expect(f.app.history.first { $0.id == rejected }?.status == .cancelled)
    // No models run, nothing joins an accuracy set, and the minutes count toward Learn but not toward Tune.
    #expect(try f.store.transcripts(kept.id).isEmpty && f.attempts.isEmpty && !training.evaluating)
    #expect(try f.store.testRecordings(sets: [TestSet.dictationsID]).isEmpty)
    #expect(try f.store.testSets().first?.count == 0)
    #expect(f.app.suggestions.dictations == 0 && f.app.suggestions.minutes > 0)
    // The export carries it like any approved For-training dictation.
    let export = f.root.appendingPathComponent("export")
    try f.store.export(to: export)
    let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: export.appendingPathComponent("manifest.json"))) as? [String: Any])
    let items = try #require(manifest["dictations"] as? [[String: Any]])
    #expect(items.count == 1 && items.first?["final_text"] as? String == phrases[0].text && (items.first?["transcriptions"] as? [Any])?.isEmpty == true)
    #expect(throws: (any Error).self) { try f.store.keepTrainingTake(kept.id, text: "Again") }

    // Reopening resumes at the first sentence without a kept take; after the last sentence the round is finished, and
    // stays finished until Record another round.
    let resumed = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), training: true, phrases: phrases)
    resumed.startTraining()
    #expect(resumed.keptCount == 1 && resumed.index == 1 && !resumed.finished)
    for _ in 0..<2 {
        resumed.record(); try await wait { resumed.take == .recording }
        resumed.stop(); resumed.keep()
    }
    #expect(resumed.keptCount == 3 && resumed.finished && resumed.undoable?.kept == true)
    // Undo on Finished brings the last take back to review, and keeping it again finishes again.
    resumed.undo()
    #expect(!resumed.finished && resumed.keptCount == 2 && resumed.index == 2 && resumed.replacing == nil)
    guard case .review = resumed.take else { Issue.record("Undo did not bring the take back"); return }
    resumed.keep()
    #expect(resumed.finished && resumed.keptCount == 3)

    // Previous opens the last sentence's kept take; a new take over it replaces it only on Replace, and Undo keeps the
    // old one again.
    resumed.previous()
    let first = try #require(resumed.keptTake(2))
    #expect(!resumed.finished && resumed.index == 2 && resumed.revisiting && resumed.take == .review(first.id))
    resumed.record(); try await wait { resumed.take == .recording }
    resumed.cancelTake()
    #expect(resumed.revisiting)
    resumed.record(); try await wait { resumed.take == .recording }
    resumed.stop()
    #expect(resumed.replacing?.id == first.id && !resumed.revisiting)
    // Discard over a kept take goes back to it.
    resumed.discard()
    #expect(resumed.revisiting && resumed.note != nil && resumed.keptCount == 3)
    resumed.record(); try await wait { resumed.take == .recording }
    resumed.stop()
    guard case .review(let second) = resumed.take else { Issue.record("No new take"); return }
    resumed.keep()
    #expect(resumed.finished && resumed.keptTake(2)?.id == second && f.app.history.first { $0.id == first.id }?.status == .cancelled)
    #expect(f.app.history.first { $0.id == first.id }?.finalText == nil)
    resumed.undo()
    #expect(resumed.keptTake(2)?.id == first.id && resumed.replacing?.id == first.id)
    resumed.keep()

    // Remove acts at once, and Undo keeps the take again; Next walks on.
    resumed.previous(); resumed.previous()
    #expect(resumed.index == 1 && resumed.revisiting)
    resumed.remove()
    #expect(resumed.take == .idle && resumed.keptCount == 2 && resumed.undoable?.kind == .removed)
    resumed.undo()
    #expect(resumed.revisiting && resumed.keptCount == 3)
    resumed.next()
    #expect(resumed.index == 2 && resumed.revisiting)
    resumed.next()
    #expect(resumed.finished)

    // Record another round starts at the first sentence with nothing kept; a skipped sentence can be recorded from Finished.
    resumed.anotherRound()
    #expect(resumed.keptCount == 0 && !resumed.finished && !resumed.session && resumed.index == 0)
    resumed.startTraining()
    resumed.skip()
    for _ in 0..<2 {
        resumed.record(); try await wait { resumed.take == .recording }
        resumed.stop(); resumed.keep()
    }
    #expect(resumed.finished && resumed.keptCount == 2)
    resumed.recordSkipped()
    #expect(resumed.index == 0 && !resumed.finished)
    resumed.record(); try await wait { resumed.take == .recording }
    resumed.stop(); resumed.keep()
    #expect(resumed.finished && resumed.keptCount == 3)
    #expect(f.app.history.filter { $0.isTrainingSpeech && $0.status == .approved }.count == 6)

    // With both windows open, a recording take keeps the shortcut while the other window takes focus.
    resumed.active = true
    resumed.record(); try await wait { resumed.take == .recording }
    resumed.active = false; f.voiceTest.active = true
    #expect(f.app.shortcutOwner === resumed)
    f.app.toggle()
    guard case .review = resumed.take else { Issue.record("The shortcut did not stop the training take"); return }
    #expect(f.app.phase == .idle)
    f.voiceTest.startVoiceTest()
    #expect(f.app.shortcutOwner === f.voiceTest)
    resumed.close(); f.voiceTest.close()
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling }
}

@Test @MainActor func aTrainingTakeCutOffByACrashIsRecoveredAsCancelled() throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    // A take cut off by a crash keeps its audio but is recovered as cancelled, so To check does not open for it.
    let unfinished = try f.store.beginRecording(microphone: Microphone(uid: "test-capture", name: "Synthetic microphone"), targetName: "Training speech", targetBundleID: Store.trainingSpeech)
    let writer = try WAVWriter(destination: f.store.url(for: unfinished.path), sampleRate: 16000)
    try writer.append([Float](repeating: 0.2, count: 3200)); _ = try writer.finish()
    #expect(try f.store.recover() == 1)
    let relaunched = try Dictation(store: f.store, models: f.app.models, defaults: f.defaults, recorder: FakeCapture())
    #expect(relaunched.recoveredCount == 0 && relaunched.history.first { $0.id == unfinished.id }?.status == .cancelled)
}

@Test func bundledTrainingSentencesAreDistinctFromTheTestSet() throws {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let bundled = try Data(contentsOf: package.appendingPathComponent("Sources/Fennec/Resources/training-set.json"))
    let sentences = try TestPhrase.read(bundled), tests = try TestPhrase.read(Data(contentsOf: package.appendingPathComponent("Sources/Fennec/Resources/test-set.json")))
    #expect(sentences.count == 160 && Set(sentences.map(\.text)).count == 160 && Set(sentences.map(\.text)).isDisjoint(with: tests.map(\.text)))
}

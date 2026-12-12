import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

@Test @MainActor func voiceTestKeepsOneTakePerPhraseOutsideDictations() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    let set = try #require(f.voiceTest.setID)
    #expect(f.voiceTest.session && f.voiceTest.index == 0)
    #expect(f.defaults.string(forKey: DefaultsKey.onboardingTestSet) == set)

    f.voiceTest.record(); try await wait { f.voiceTest.take == .recording }
    f.voiceTest.stop()
    guard case .review(let rejected) = f.voiceTest.take else { Issue.record("No take to review"); return }
    f.voiceTest.record(); try await wait { f.voiceTest.take == .recording }
    f.voiceTest.stop(); f.voiceTest.keep()
    #expect(f.voiceTest.keptCount == 1 && f.voiceTest.index == 1)
    let first = try #require(f.voiceTest.kept["p1"])
    #expect(first != rejected)

    // Back to the first phrase: a new kept take replaces it; nothing is deleted.
    f.voiceTest.back(); #expect(f.voiceTest.index == 0)
    try await f.recordAndKeep()
    let replacement = try #require(f.voiceTest.kept["p1"])
    #expect(replacement != first && f.voiceTest.keptCount == 1)
    let takes = try f.store.recordings(includeTestSets: true)
    #expect(takes.count == 3)
    #expect(Dictionary(uniqueKeysWithValues: takes.map { ($0.id, $0.status) }) == [rejected: .cancelled, first: .cancelled, replacement: .approved])
    #expect(takes.allSatisfy { FileManager.default.fileExists(atPath: (try? f.store.url(for: $0.path).path) ?? "") })
    #expect(try f.store.recordings().isEmpty)
    #expect(takes.allSatisfy { $0.use == .leftOut })
    #expect(try f.store.recordedSetPhrases(set) == phrases)
    #expect(try f.store.testSets().first { $0.id == set }?.count == 1)
    #expect(try f.store.testRecordings(sets: [TestSet.dictationsID]).isEmpty)
    let export = f.root.appendingPathComponent("export")
    try f.store.export(to: export)
    let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: export.appendingPathComponent("manifest.json"))) as? [String: Any])
    #expect((manifest["dictations"] as? [Any])?.isEmpty == true)

    // Opening the window again picks the first phrase without a kept take.
    let resumed = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), phrases: phrases)
    #expect(resumed.setID == set && resumed.keptCount == 1)
    resumed.startVoiceTest()
    #expect(resumed.index == 1)
    // The same phrases in a new order resume the set.
    #expect(try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), phrases: phrases.reversed()).setID == set)
    // Different bundled phrases never resume the old set; it is kept.
    let changed = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), phrases: Array(phrases.prefix(2)))
    #expect(changed.setID == nil)
    try await wait { !f.voiceTest.evaluating && !resumed.evaluating && !f.app.backfilling }
}

@Test @MainActor func startOverBeginsANewSetAndKeepsTheOldOne() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    let old = try #require(f.voiceTest.setID)
    try await f.recordAndKeep()
    let kept = try #require(f.voiceTest.kept["p1"])
    f.voiceTest.record(); try await wait { f.voiceTest.take == .recording }
    f.voiceTest.stop()
    #expect(f.voiceTest.take != .idle)
    f.voiceTest.pause()

    f.voiceTest.startOver()
    let new = try #require(f.voiceTest.setID)
    #expect(new != old && f.defaults.string(forKey: DefaultsKey.onboardingTestSet) == new)
    #expect(f.voiceTest.keptCount == 0 && f.voiceTest.take == .idle && f.voiceTest.index == 0)
    #expect(try f.store.recordedSetPhrases(new) == phrases)
    // Its unfinished tune goes; the old set stays, with its kept take and its audio.
    #expect(f.app.tunes.isEmpty)
    #expect(try f.store.keptTestTakes(set: old) == ["p1": kept])
    let audio = try f.store.recordings(includeTestSets: true).filter { $0.id == kept }.map { try f.store.url(for: $0.path).path }
    #expect(audio.count == 1 && audio.allSatisfy(FileManager.default.fileExists))
    // Opening the window again resumes the new set.
    #expect(try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), phrases: phrases).setID == new)
}

@Test @MainActor func recoveredVoiceTestTakeDoesNotOpenHistory() throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    let take = try f.store.beginTestTake(set: f.voiceTest.setID!, phrase: phrases[0], microphone: Microphone(uid: "u", name: "Mic"))
    let writer = try WAVWriter(destination: f.store.url(for: take.path), sampleRate: 16000)
    try writer.append([Float](repeating: 0.2, count: 3200))
    // The take was never finished, as after a crash: launching again recovers it quietly.
    let relaunched = try Dictation(store: f.store, models: f.app.models, defaults: f.defaults, recorder: FakeCapture())
    #expect(relaunched.recoveredCount == 0)
    #expect(try f.store.recordings(includeTestSets: true).first { $0.id == take.id }?.status == .recovered)
    _ = writer
}

@Test @MainActor func cancelledTakeIsKeptButNeverScored() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    f.voiceTest.record(); try await wait { f.voiceTest.take == .recording }
    f.voiceTest.cancelTake()
    #expect(f.voiceTest.take == .idle && f.voiceTest.keptCount == 0)
    let takes = try f.store.recordings(includeTestSets: true)
    #expect(takes.map(\.status) == [.cancelled])
    #expect(try f.store.testRecordings(sets: [f.voiceTest.setID!]).isEmpty)
}

@Test @MainActor func keptTakesAreEvaluatedAndFailuresRetriedOnlyOnRequest() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    for _ in phrases { try await f.recordAndKeep() }
    #expect(f.voiceTest.done)
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling && f.voiceTest.standing.phrases == 3 }
    #expect(f.attempts["flaky"] == 3 && f.attempts[benchmark] == nil)

    // Failures are not retried automatically, only on request.
    f.voiceTest.evaluate()
    try await wait { !f.voiceTest.evaluating }
    #expect(f.attempts["flaky"] == 3)
    f.voiceTest.evaluate(retry: true)
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling }
    #expect(f.attempts["flaky"] == 6 && f.attempts["best"] == 3)

    // The voice test is a tune from its first kept take; its items are the kept takes.
    let tune = try #require(f.app.tunes.first)
    #expect(f.app.tunes.count == 1 && tune.source == .voiceTest && tune.set == f.voiceTest.setID && !tune.finished && tune.compared == 3)
    f.voiceTest.setSelected("best", true); f.voiceTest.setSelected("twin", true)
    f.voiceTest.applySelection()
    #expect(f.app.models.enabled == ["best", "twin"])
    // Use these models finishes it as used, against the models in use before.
    let used = try #require(f.app.tunes.first)
    #expect(used.finished && used.usedAt != nil && used.inUse.isEmpty && used.standing?.phrases == 3)
    // An empty cloud choice (local models only) is kept as well.
    f.voiceTest.setSelected("best", false); f.voiceTest.setSelected("twin", false)
    f.voiceTest.applySelection()
    #expect(f.app.models.enabled.isEmpty)
}

@Test @MainActor func tunesStopLeavesTheVoiceTestsRequestsAlone() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.held = true
    f.voiceTest.startVoiceTest()
    try await f.recordAndKeep(); try await f.recordAndKeep()
    try await wait { f.attempts.values.reduce(0, +) == 6 }
    // Stopping a backfill (Tune's Pause) is Tune's own: every queued voice-test request still goes out.
    f.app.cancelBackfill()
    f.held = false
    try await wait { !f.voiceTest.evaluating }
    #expect(f.attempts.values.reduce(0, +) == 10)
}

@Test @MainActor func aModelWithoutAWorkingKeyCannotComeOn() throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    // Without a working key the model cannot come on: Use says why and the window stays.
    f.voiceTest.showingResults = true; f.voiceTest.setSelected(benchmark, true)
    #expect(!f.voiceTest.applySelection() && f.app.models.enabled.isEmpty && f.voiceTest.message.contains("Mai-Transcribe-2"))
    f.app.models.states[benchmark] = "Ready"
    #expect(f.voiceTest.applySelection() && f.app.models.enabled == [benchmark] && f.voiceTest.message.isEmpty)
}

@Test @MainActor func shortcutRecordsTheVoiceTestOnlyWhileItIsOpen() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.active = true
    #expect(f.app.shortcutOwner == nil)
    f.voiceTest.startVoiceTest()
    #expect(f.app.shortcutOwner === f.voiceTest)
    // On Results, and in another app, the shortcut dictates, unless a voice-test take is recording.
    f.voiceTest.showingResults = true
    #expect(f.app.shortcutOwner == nil)
    f.voiceTest.showingResults = false; f.voiceTest.active = false
    #expect(f.app.shortcutOwner == nil)
    f.voiceTest.active = true
    f.app.toggle(); try await wait { f.voiceTest.take == .recording }
    #expect(f.app.phase == .idle)
    f.app.toggle()
    guard case .review = f.voiceTest.take else { Issue.record("The shortcut did not stop the take"); return }
    f.voiceTest.close()
    #expect(f.app.shortcutOwner == nil && !f.voiceTest.active && !f.voiceTest.session && !f.voiceTest.showingResults)
    // Closing during a take saves it for review instead of losing it.
    f.voiceTest.active = true; f.voiceTest.keep()
    f.voiceTest.record(); try await wait { f.voiceTest.take == .recording }
    f.voiceTest.active = false
    #expect(f.app.shortcutOwner === f.voiceTest)
    f.voiceTest.close()
    guard case .review = f.voiceTest.take else { Issue.record("Closing did not save the take"); return }
    #expect(try f.store.recordings(includeTestSets: true).count == 2)
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling }
}

@Test func bundledVoiceTestCoversEveryCategoryEarly() throws {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let bundled = try Data(contentsOf: package.appendingPathComponent("Sources/Fennec/Resources/test-set.json"))
    let phrases = try TestPhrase.read(bundled)
    #expect(phrases.count == 50 && phrases.contains { $0.spokenHint != nil })
    // Mixed, so the first phrases recorded cover every category.
    #expect(Set(phrases.prefix(8).map(\.category)) == Set(phrases.map(\.category)))
    #expect(throws: (any Error).self) { try TestPhrase.read(Data("[{\"id\":\"a\",\"category\":\"x\",\"text\":\"one\"},{\"id\":\"a\",\"category\":\"x\",\"text\":\"two\"}]".utf8)) }
    #expect(throws: (any Error).self) { try TestPhrase.read(Data("[{\"id\":\"a\",\"category\":\"x\",\"text\":\" \"}]".utf8)) }
    #expect(throws: (any Error).self) { try TestPhrase.read(Data("[{\"id\":\"a/b\",\"category\":\"x\",\"text\":\"one\"}]".utf8)) }
}

@MainActor private func ranked(_ f: SetupFixture) -> VoiceTest {
    f.voiceTest.speechModels = { ["best", "twin", "diverse", "bad", "flaky"].map { f.model($0) } }
    return f.voiceTest
}

@Test @MainActor func voiceTestRanksOnlyPhrasesEveryModelAnswered() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = ranked(f)
    test.startVoiceTest()
    try await wait { !test.rankingPending }
    #expect(test.standing.order == ["bad", "best", "diverse", "flaky", "twin"] && test.standing.phrases == 0)
    // While models are still answering, the newest phrase isn't scored and its rows are running.
    f.held = true
    try await f.recordAndKeep()
    try await wait { f.attempts.count == 5 }
    test.refreshResults()
    #expect(test.standing.phrases == 0 && test.unscored == 1 && !test.running.isEmpty)
    f.held = false
    try await wait { !test.evaluating && !f.app.backfilling && !test.rankingPending && test.standing.phrases == 1 }
    // Flaky fails for good: it hears nothing on that phrase and shows failed, without holding the ranking.
    #expect(test.running.isEmpty && test.failed == ["flaky"] && test.unscored == 0 && !test.unreachable)
    #expect(test.standing.rows["flaky"]?.score == 0 && !test.standing.top.contains("flaky"))
    // Results opened early follow the newest top 4 while the ticks are untouched.
    test.showResults()
    let early = test.selected
    #expect(early == ["best", "diverse", "bad"])
    test.showingResults = false
    // Bad now fails for good too: two of three phrases, so it leaves the top 4.
    f.failing = ["flaky", "bad"]
    try await f.recordAndKeep(); try await f.recordAndKeep()
    test.showingResults = true
    try await wait { !test.evaluating && !f.app.backfilling && !test.rankingPending && test.standing.phrases == 3 }
    // Twin hears what best hears and is a version of it: never in the top 4 with it.
    #expect(test.standing.top == ["best", "diverse"])
    #expect(test.selected == Set(test.standing.top) && test.selected != early)
    // Results start from the top 4; Choose the top 4 brings them back; Use these models turns on exactly the ticked ones.
    test.showResults()
    #expect(test.selected == Set(test.standing.top))
    test.setSelected("best", false); test.setSelected("bad", true)
    test.chooseTop()
    #expect(test.selected == Set(test.standing.top))
    test.setSelected("twin", false); test.setSelected("diverse", false); test.setSelected("bad", false)
    #expect(test.applySelection() && f.app.models.enabled == test.selected)
}

@Test @MainActor func voiceTestTellsNetworkFailuresFromModelFailures() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = ranked(f)
    func settle() async throws { try await wait { !test.evaluating && !f.app.backfilling && !test.rankingPending } }
    // OpenRouter out of reach: the phrase waits for Try again, every model waiting, none failed.
    f.offline = ["best", "twin", "diverse", "bad", "flaky"]
    test.startVoiceTest()
    try await f.recordAndKeep()
    try await wait { test.unreachable }; try await settle()
    #expect(test.standing.phrases == 0 && test.unscored == 1 && test.failed.isEmpty && test.stalled.count == 5 && test.trouble == "Can’t reach OpenRouter.")
    // A key out of credit says so, not that OpenRouter can't be reached.
    f.offline = []; f.noCredit = ["best", "twin", "diverse", "bad", "flaky"]
    test.evaluate(retry: true)
    try await wait { f.app.key == .noCredit }; try await settle()
    #expect(test.unreachable && test.trouble == "Your OpenRouter credit has run out.")
    f.noCredit = []
    // One model still can't be reached while the others, already sent, answer: it stays pending, not scored as hearing nothing.
    f.offline = ["best"]
    test.evaluate(retry: true)
    try await wait { test.stalled == ["best"] }; try await settle()
    #expect(test.standing.phrases == 0 && test.unscored == 1 && test.failed == ["flaky"])
    // Once it answers, the phrase is scored; Flaky's failure for good counts as hearing nothing.
    f.offline = []
    test.evaluate(retry: true)
    try await wait { test.standing.phrases == 1 }; try await settle()
    #expect(!test.unreachable && test.unscored == 0 && test.standing.rows["flaky"]?.score == 0 && test.trouble == "1 model didn’t answer phrase 1." && f.app.key == .works(left: nil))
    // Every model failing for good (not the network) is scored too: nobody heard anything on that phrase.
    f.failing = ["best", "twin", "diverse", "bad", "flaky"]
    try await f.recordAndKeep()
    try await wait { test.standing.phrases == 2 }; try await settle()
    #expect(!test.unreachable && test.failed.count == 5)
}

@Test @MainActor func voiceTestTakesCanBeDiscardedKeptUndoneAndRecordedAgain() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test: VoiceTest = f.voiceTest
    test.startVoiceTest()
    // Recording again keeps the take under review until the new one is done; Cancel brings it back.
    test.record(); try await wait { test.take == .recording }; test.stop()
    guard case .review(let first) = test.take else { throw FennecError("No take to review.") }
    test.record(); try await wait { test.take == .recording }
    test.cancelTake()
    #expect(test.take == .review(first))
    test.record(); try await wait { test.take == .recording }; test.stop()
    guard case .review(let second) = test.take, second != first else { throw FennecError("No second take.") }
    #expect(try f.store.recordings(includeTestSets: true).first { $0.id == first }?.status == .cancelled)
    // Discard sets the take aside; Undo brings it back for review.
    test.discard()
    #expect(test.take == .idle && test.undoable?.kept == false)
    test.undo()
    #expect(test.take == .review(second) && test.undoable == nil)
    // Keep, then Undo: the phrase isn't kept any more and the take is under review again.
    test.keep()
    #expect(test.keptCount == 1 && test.undoable?.kept == true && test.index == 1)
    test.undo()
    #expect(test.keptCount == 0 && test.take == .review(second) && test.index == 0)
    test.keep()
    #expect(test.keptCount == 1 && test.kept["p1"] == second)
    // A very quiet take is flagged, so Return records it again.
    let quiet = FakeCapture(); quiet.amplitude = 0.001
    let hushed = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: quiet, phrases: phrases)
    hushed.startVoiceTest()
    hushed.record(); try await wait { hushed.take == .recording }; hushed.stop()
    #expect(hushed.quiet && !test.quiet)
    // The microphone refused while recording again: the earlier take is back under review, and the reason is shown.
    guard case .review(let quietTake) = hushed.take else { throw FennecError("No quiet take.") }
    quiet.allowed = false
    hushed.record()
    try await wait { hushed.take == .review(quietTake) && !hushed.message.isEmpty }
    hushed.keep()
    #expect(hushed.kept.values.contains(quietTake))
    try await wait { !test.evaluating && !hushed.evaluating && !f.app.backfilling }
}

/// The voice test with the four models that always answer.
@MainActor private func steady(_ f: SetupFixture) -> VoiceTest {
    f.voiceTest.speechModels = { ["best", "twin", "diverse", "bad"].map { f.model($0) } }
    return f.voiceTest
}

@Test @MainActor func aPhraseIsScoredAsSoonAsItsModelsAnswerEvenBeforeAnEarlierOne() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    f.slow = ["bad p1"]
    test.startVoiceTest()
    try await f.recordAndKeep()
    try await wait { f.attempts["best"] == 1 }
    // Phrase 2 goes out at once, though bad is still on phrase 1, and is ranked first.
    try await f.recordAndKeep()
    try await wait { !test.rankingPending && test.standing.phrases == 1 }
    let first = try f.store.recordings(includeTestSets: true).first { $0.finalText == phrases[0].text }?.id
    #expect(test.unscored == 1 && test.queue.map(\.id) == [first])
    #expect(test.queue.first.map { $0.fill == 0.75 } == true)
    f.slow = []
    try await wait { !test.evaluating && !test.rankingPending && test.standing.phrases == 2 }
    #expect(test.queue.isEmpty && f.attempts.values.reduce(0, +) == 8)
}

@Test @MainActor func tryAgainAsksAFailureShownWhileAnotherModelIsStillOut() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = ranked(f)
    f.slow = ["bad p1"]
    test.startVoiceTest()
    try await f.recordAndKeep()
    // Flaky failed on phrase 1 while bad is still out: Try again asks flaky again at once.
    try await wait { f.attempts["flaky"] == 1 && test.failed.contains("flaky") }
    test.evaluate(retry: true)
    try await wait { f.attempts["flaky"] == 2 }
    f.slow = []
    try await wait { !test.evaluating }
}

@Test @MainActor func aModelPastTheDeadlineHearsNothingWithoutTheTroubleLine() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    f.slow = ["bad p1"]; f.deadlineByHand()
    test.startVoiceTest()
    try await f.keepPastDeadline(answers: 3)
    try await wait { !test.evaluating && !test.rankingPending && test.standing.phrases == 1 }
    // Bad timed out: its row shows failed and it hears nothing, but nothing is wrong with OpenRouter or the models.
    #expect(test.ranking.timedOut == ["bad"] && test.failed.isEmpty && test.trouble == nil && !test.unreachable)
    // Only the answers were billed.
    #expect(test.standing.rows["bad"]?.score == 0 && abs(test.spent - 0.003) < 1e-9)
}

@Test @MainActor func aModelThatTimesOutThreeTimesIsDroppedForTheVoiceTest() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    f.slow = ["bad p1", "bad p2", "bad p3"]; f.deadlineByHand()
    test.startVoiceTest()
    for phrase in 0..<2 { try await f.keepPastDeadline(answers: phrase * 4 + 3) }
    try await wait { !test.evaluating && !test.rankingPending && test.standing.phrases == 2 }
    #expect(test.dropped.isEmpty && test.standing.order.contains("bad"))
    try await f.keepPastDeadline(answers: 11)
    try await wait { !test.evaluating && !test.rankingPending && test.standing.phrases == 3 }
    // The third timeout drops it: it leaves the ranking and the choice, and its answers stay.
    #expect(test.dropped == ["bad"] && !test.standing.order.contains("bad"))
    #expect(try f.store.testResults(set: test.setID!).allSatisfy { $0.results["bad"]?.timedOut == true })
    test.setSelected("bad", true)
    #expect(test.applySelection() && !f.app.models.enabled.contains("bad"))
    // Undo takes a timeout away from the kept takes, but the model stays dropped; kept again, the phrase isn't sent to it.
    test.undo()
    #expect(test.dropped == ["bad"])
    f.expired = false
    test.keep(); test.evaluate(retry: true)
    try await wait { !test.evaluating }
    #expect(f.attempts["bad"] == 3)
}

@Test @MainActor func everyModelTimingOutIsOpenRouterAndDropsNoOne() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    f.slow = Set(["best", "twin", "diverse", "bad"].flatMap { model in phrases.map { "\(model) \($0.id)" } }); test.deadline = 0.1
    test.startVoiceTest()
    for _ in phrases { try await f.recordAndKeep() }
    try await wait { !test.evaluating && !test.rankingPending && f.attempts.values.reduce(0, +) == 12 }
    #expect(test.dropped.isEmpty && test.standing.phrases == 0 && test.unreachable && test.trouble == "Can’t reach OpenRouter.")
    // The phrases wait for Try again, their pills full.
    #expect(test.queue.map(\.fill) == [1, 1, 1])
}

@Test @MainActor func aTakeUndoneIsNotSentButItsAnswersStay() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    f.held = true
    test.startVoiceTest()
    try await f.recordAndKeep(); try await f.recordAndKeep()
    // Six requests go out: phrase 1's four and two of phrase 2's; the other two wait.
    try await wait { f.attempts.values.reduce(0, +) == 6 }
    test.undo()
    f.held = false
    try await wait { !test.evaluating }
    #expect(f.sent.count == 6 && f.sent.filter { $0.hasSuffix("p2") }.count == 2)
    let second = try #require(try f.store.recordings(includeTestSets: true).first { $0.finalText == phrases[1].text })
    #expect(try f.store.testResults([second]).first?.results.count == 2)
}

@Test @MainActor func requestsGoOutInTheOrderTheyWereQueued() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    f.failing = ["bad"]
    test.startVoiceTest()
    try await f.recordAndKeep()
    try await wait { !test.evaluating }
    // Phrase 2 and part of phrase 3 are in flight; Try again's request for bad on phrase 1 waits behind phrase 3's.
    f.held = true; f.failing = []
    try await f.recordAndKeep(); try await f.recordAndKeep()
    try await wait { await f.app.openRouter.waitingCount == 2 && f.attempts.values.reduce(0, +) == 10 }
    test.evaluate(retry: true)
    // A plain pass, whose plan leaves out phrase 1 (its only request failed), keeps that order.
    test.evaluate()
    try await wait { await f.app.openRouter.waitingCount == 3 }
    // A place at a time: requests let go together reach the model in any order.
    for sent in 11...13 { f.passes += 1; try await wait { f.sent.count == sent } }
    f.held = false
    try await wait { !test.evaluating }
    #expect(f.sent.last == "bad p1" && f.sent.suffix(3).filter { $0.hasSuffix("p3") }.count == 2)
}

@Test @MainActor func tryAgainAsksOnlyWhatHadFailedWhenPressed() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    f.failing = ["bad"]
    test.startVoiceTest()
    try await f.recordAndKeep()
    try await wait { !test.evaluating }
    // Phrase 2 is in flight when Try again is pressed: phrase 1's failure is asked again, once; phrase 2's later failure waits for another press.
    f.held = true
    try await f.recordAndKeep()
    try await wait { f.attempts.values.reduce(0, +) == 8 }
    test.evaluate(retry: true)
    f.held = false
    try await wait { !test.evaluating }
    #expect(f.attempts["bad"] == 3 && f.sent.filter { $0 == "bad p1" }.count == 2)
    #expect(test.trouble == "1 model didn’t answer phrase 2.")
}

@Test @MainActor func aTakeUndoneWhileItsAudioIsPreparedIsNotSent() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let test = steady(f)
    test.startVoiceTest()
    try await f.recordAndKeep()
    // The workers take phrase 1's requests and start preparing its audio; Undo comes before they send.
    await Task.yield()
    test.undo()
    try await wait { !test.evaluating }
    let take = try #require(try f.store.recordings(includeTestSets: true).first { $0.finalText == phrases[0].text })
    #expect(try f.store.latestProcessed(take.id) != nil && f.sent.isEmpty)
}

@Test @MainActor func pillsFillAsModelsAnswerAndLeaveOnceRanked() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    let ranking = LiveRanking(), models = ["best", "twin", "diverse", "bad"].map { f.model($0) }
    func take(_ id: String, _ results: [String: TestResults.Result]) -> TestResults.Take { .init(id: id, reference: "Send the red report tomorrow.", results: results) }
    let answer = TestResults.Result(text: "Send the red report tomorrow.", latency: 0.1)
    // Answers, timeouts, failures for good and network failures all fill; only a whole take is ranked.
    ranking.refresh([take("a", ["best": answer, "twin": .init(text: nil, latency: 15, timedOut: true)]),
                     take("b", ["best": answer, "twin": answer, "diverse": .init(text: nil, latency: 1), "bad": answer]),
                     take("c", ["best": .init(text: nil, latency: 1, unreachable: true)])], models: models)
    #expect(ranking.queue == [.init(id: "a", fill: 0.5), .init(id: "b", fill: 1), .init(id: "c", fill: 0.25)])
    await ranking.task?.value
    #expect(ranking.queue == [.init(id: "a", fill: 0.5), .init(id: "c", fill: 0.25)] && ranking.standing.phrases == 1)
    ranking.refresh([], models: models)
    #expect(ranking.queue.isEmpty)
}

@Test @MainActor func aVoiceTestTuneUsesTheEarlierTakesOrRecordsNewOnes() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    for _ in phrases { try await f.recordAndKeep() }
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling && f.voiceTest.standing.phrases == 3 }
    // Results finish the tune, not used yet; Record more phrases goes on with the same tune.
    f.voiceTest.showResults()
    #expect(f.app.tunes.count == 1 && f.app.tunes.first?.finished == true && f.app.tunes.first?.usedAt == nil)
    f.voiceTest.recordMore()
    #expect(f.app.tunes.first?.finished == false)
    f.voiceTest.showResults(); f.voiceTest.setSelected("best", true)
    #expect(f.voiceTest.applySelection())
    let setup = try #require(f.app.tunes.first)
    #expect(setup.usedAt != nil && f.app.earlierTakes(Language.english) == 3)

    // A later tune on the earlier takes: opening it starts nothing; Start makes a new tune with every kept take.
    let again = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), phrases: phrases)
    #expect(again.tuneID == nil && f.app.tunes.count == 1)
    again.startVoiceTest()
    try await wait { f.app.tunes.first?.compared == 3 }
    let second = try #require(f.app.tunes.first)
    #expect(f.app.tunes.count == 2 && second.id != setup.id && second.set == setup.set && !second.newTakes)
    // Not now leaves it finished on its card, and the next session is a new tune.
    try await wait { !again.evaluating && again.standing.phrases == 3 }
    again.showResults(); again.leaveResults()
    #expect(again.tuneID == nil && f.app.tunes.first { $0.id == second.id }?.finished == true)

    // Record new takes: a new set with the same phrases, the earlier one kept; its tune starts at its first kept take.
    again.newTakes()
    let new = try #require(again.setID)
    #expect(new != setup.set && f.defaults.string(forKey: DefaultsKey.onboardingTestSet) == new && again.keptCount == 0)
    #expect(try f.store.keptTestTakes(set: setup.set ?? "").count == 3 && f.app.earlierTakes(Language.english) == 0)
    again.startVoiceTest()
    #expect(f.app.tunes.count == 2)
    again.record(); try await wait { again.take == .recording }
    again.stop(); again.keep()
    try await wait { f.app.tunes.first?.compared == 1 }
    #expect(f.app.tunes.count == 3 && f.app.tunes.first?.set == new && f.app.tunes.first?.newTakes == true)
}

@Test @MainActor func pickModelsMyselfEndsSetupsTune() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    try await f.recordAndKeep()
    #expect(f.app.tunes.count == 1)
    // Fewer than 10 phrases: the tune goes.
    f.voiceTest.endTune(used: false)
    #expect(f.app.tunes.isEmpty && f.voiceTest.tuneID == nil)
}

@Test @MainActor func aVoiceTestTuneKeepsItsIdentityAcrossSetsAndClosing() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    try await f.recordAndKeep()
    // Compared once every model has answered: the item joins with the ranking, not before.
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling && f.voiceTest.standing.phrases == 1 && f.app.tunes.first?.compared == 1 }
    let paused = try #require(f.app.tunes.first)
    f.voiceTest.pause()
    // Record new takes moves the current set on; the paused tune still opens on its own set, by its identity.
    f.voiceTest.newTakes()
    #expect(f.voiceTest.setID != paused.set && f.voiceTest.tuneID == nil)
    let again = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), tune: paused)
    #expect(again.setID == paused.set && again.tuneID == paused.id && again.keptCount == 1)
    // Results finish it with its prices; closing on Results leaves it on its card, and the next session is a new tune.
    again.startVoiceTest()
    try await wait { !again.evaluating && again.standing.phrases == 1 }
    again.showResults(); again.close()
    let finished = try #require(f.app.tunes.first { $0.id == paused.id })
    #expect(finished.finished && again.tuneID == nil && finished.prices["best"] == f.model("best").pricePerMinute)
    again.startVoiceTest()
    #expect(again.tuneID != nil && again.tuneID != paused.id && f.app.tunes.first { $0.id == paused.id }?.compared == 1)
}

@Test @MainActor func aVoiceTestTuneOpensResultsByItselfWhenNoPhraseIsLeft() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    for _ in phrases { try await f.recordAndKeep() }
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling && f.voiceTest.standing.phrases == 3 }
    // Setup's waits for That's enough.
    #expect(!f.voiceTest.showingResults)
    f.voiceTest.showResults(); f.voiceTest.setSelected("best", true)
    #expect(f.voiceTest.applySelection())
    // A tune on the earlier takes, every phrase kept: once they are ranked, Results open and the tune finishes.
    let again = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), phrases: phrases)
    again.opensResults = true
    again.startVoiceTest()
    try await wait { again.showingResults }
    #expect(f.app.tunes.first?.finished == true && f.app.tunes.first?.compared == 3 && f.app.tunes.count == 2)
}

@Test @MainActor func aVoiceTestRunAgainAsksEveryModelAgainOnItsKeptTakes() async throws {
    let f = try SetupFixture(); defer { f.cleanup() }
    f.voiceTest.startVoiceTest()
    for _ in phrases { try await f.recordAndKeep() }
    try await wait { !f.voiceTest.evaluating && !f.app.backfilling && f.voiceTest.standing.phrases == 3 }
    f.voiceTest.showResults(); f.voiceTest.leaveResults()
    let first = try #require(f.app.tunes.first), before = f.attempts, spent = f.voiceTest.spent
    // Run again: a new tune on the same set; its window opens on it and asks every model again on each kept take.
    let id = try f.store.rerunTune(first, models: first.models); f.app.refreshTunes()
    let record = try #require(f.app.tunes.first { $0.id == id })
    #expect(record.set == first.set && record.rerunOf == first.id && !record.finished)
    let again = try VoiceTest(dictation: f.app, defaults: f.defaults, recorder: FakeCapture(), tune: record)
    again.opensResults = true
    #expect(again.tuneID == id && again.keptCount == 3 && again.standing.phrases == 0 && again.spent == 0)
    again.startVoiceTest()
    try await wait { again.showingResults }
    for model in ["best", "twin", "diverse", "bad", "flaky"] { #expect(f.attempts[model] == (before[model] ?? 0) + 3) }
    #expect(again.standing.phrases == 3 && abs(again.spent - spent) < 0.000_1)
    #expect(f.app.tunes.first { $0.id == id }?.finished == true && f.app.tunes.first { $0.id == id }?.compared == 3)
}

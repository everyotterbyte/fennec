import Foundation
import AppKit
import SwiftUI
import Testing
@testable import Fennec
@testable import FennecKit

/// Fast and slow cloud models in use that hear "red" and "blue", combined by Claude Haiku, and one on this Mac, off.
/// A test that needs slow still answering after fast gives it seconds: a busy CI runner spends 300 ms between steps.
@MainActor private func fixture(slow: Duration = .milliseconds(300)) throws -> AppFixture {
    let f = try AppFixture(cloud: ["fast", "slow"], local: ["here"])
    f.app.models.enabled = ["fast", "slow"]
    f.defaults.set("anthropic", forKey: DefaultsKey.combining)
    f.app.inferenceOverride = { model, _, _ in
        try await Task.sleep(for: model.id == "fast" ? .milliseconds(10) : slow)
        return Inference(text: model.id == "fast" ? "Send the red report tomorrow." : "Send the blue report tomorrow.", latency: model.id == "fast" ? 0.01 : 0.3)
    }
    f.app.combiningOverride = { _, _, _ in Inference(text: "Send the red report tomorrow.", latency: 0.01) }
    return f
}

@Test @MainActor func customCombiningPromptReachesLLMAndKeepsItsVersion() async throws {
    let f = try fixture(); defer { f.cleanup() }
    let instructions = "Keep the speaker’s words exactly.\nUse British spelling.\n"
    let version = try Prompts.saveCombining(instructions, root: f.root, defaults: f.defaults)
    f.app.combiningOverride = { _, sentInstructions, input in
        #expect(sentInstructions == instructions)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any])
        #expect((payload["transcripts"] as? [[String: Any]])?.count == 2)
        // Editing settings during a request must not relabel its saved result.
        try Prompts.saveCombining("For the next request.", root: f.root, defaults: f.defaults)
        return Inference(text: "Combined with custom instructions.", latency: 0.01)
    }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(f.app.text == "Combined with custom instructions.")
    #expect(sql(f.root, "SELECT prompt_version FROM consolidations ORDER BY id DESC LIMIT 1") == [version])
    #expect(try Prompts.load(version, root: f.root) == instructions)

    f.app.cancel(); Prompts.restoreCombining(defaults: f.defaults)
    let bundled = try Prompts.load(Prompts.defaultCombiningVersion, root: f.root)
    f.app.combiningOverride = { _, sentInstructions, _ in
        #expect(sentInstructions == bundled)
        return Inference(text: "Using the default again.", latency: 0.01)
    }
    f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(f.app.text == "Using the default again.")
    #expect(try f.store.transcripts(take.id).count == 4)
    #expect(try Prompts.load(version, root: f.root) == instructions)
}

@Test func combiningPromptSavesPreserveRevisionsAndRejectInvalidOrFailedSaves() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-prompts-\(UUID().uuidString)")
    let suite = "fennec-prompts-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
    #expect(Prompts.combiningVersion(defaults: defaults) == "consolidation-v2")
    let first = try Prompts.saveCombining("First instructions.\n", root: root, defaults: defaults)
    let second = try Prompts.saveCombining("Second instructions.", root: root, defaults: defaults)
    #expect(first != second)
    #expect(Prompts.combiningVersion(defaults: defaults) == second)
    #expect(try Prompts.load(first, root: root) == "First instructions.\n")
    #expect(try Prompts.load(second, root: root) == "Second instructions.")
    #expect(throws: (any Error).self) { try Prompts.saveCombining(" \n\t", root: root, defaults: defaults) }
    let blockedRoot = root.appendingPathComponent("file")
    try Data().write(to: blockedRoot)
    #expect(throws: (any Error).self) { try Prompts.saveCombining("Cannot save.", root: blockedRoot, defaults: defaults) }
    #expect(Prompts.combiningVersion(defaults: defaults) == second)
    #expect(throws: (any Error).self) { try Prompts.load("consolidation-custom-../../outside", root: root) }
    Prompts.restoreCombining(defaults: defaults)
    #expect(Prompts.combiningVersion(defaults: defaults) == "consolidation-v2")
    #expect(try Prompts.load(first, root: root) == "First instructions.\n")
}

@Test @MainActor func dontWaitFreezesGuessAndLateResultsAreRetained() async throws {
    let f = try fixture(slow: .seconds(3)); defer { f.cleanup() }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.canCombine }
    f.app.combineNow()
    try await wait { f.app.phase == .review }
    #expect(try f.store.transcripts(take.id).count == 1)
    f.app.text = "My correction stays."
    try await wait { !f.app.busy }
    #expect(try f.store.transcripts(take.id).count == 2)
    #expect(f.app.text == "My correction stays.")
    #expect(sql(f.root, "SELECT text FROM consolidations") == ["Send the red report tomorrow."])
    #expect(try f.store.recordings().first?.finalText == nil)
}

@Test @MainActor func cancellationStopsTheCloudRequestsAndKeepsWhatAnswered() async throws {
    let f = try fixture(slow: .seconds(3)); defer { f.cleanup() }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.canCombine }
    f.app.cancel()
    #expect(f.app.phase == .idle)
    try await wait { !f.app.busy }
    // Fast's answer is kept; slow's request is stopped, so nothing comes back after the panel closed.
    try await Task.sleep(for: .milliseconds(100))
    #expect(try f.store.transcripts(take.id).map(\.model) == ["fast"])
    #expect(try f.store.recordings().first?.status == .cancelled)
    #expect(try f.store.recordings().first?.finalText == nil)
    #expect(sql(f.root, "SELECT id FROM consolidations").isEmpty)
}

@Test @MainActor func failedCombinerUsesConsensusAndItsMarksCanBePicked() async throws {
    let f = try fixture(); defer { f.cleanup() }
    f.app.combiningOverride = { _, _, _ in throw FennecError("Offline test") }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(f.app.text == "Send the red report tomorrow.")
    #expect(f.app.fallback && f.app.message.contains("Consensus fallback"))
    #expect(f.app.marks.map(\.word) == ["red"])
    // Tab selects the mark; picking the other reading replaces only the word.
    f.app.nextMark()
    #expect(f.app.selectedMark == 0 && f.app.selection == NSRange(location: 9, length: 3))
    f.app.pick(0)
    #expect(f.app.text == "Send the blue report tomorrow.")
    #expect(f.app.replacedRange == NSRange(location: 9, length: 4))
    #expect(f.app.outcomes.first?.outcome == .picked && f.app.outcomes.first?.picked?.text == "blue")
    #expect(f.app.openMarks.isEmpty)
    // No guess-again or say-it-again requests are made.
    #expect(try f.store.corrections(take.id).isEmpty)
}

@Test @MainActor func tabWalksTheMarksArrowsPreviewAndTheShortcutDoesNothingDuringReview() async throws {
    let f = try fixture(); defer { f.cleanup() }
    f.app.inferenceOverride = { model, _, _ in
        // Fast answers first, so the readings come in its order.
        if model.id == "slow" { try await Task.sleep(for: .milliseconds(50)) }
        return Inference(text: model.id == "fast" ? "Move the physio to fry up at ten." : "Move the fizzy oh to fry day at ten.", latency: 0.01)
    }
    f.app.combiningOverride = { _, _, _ in Inference(text: "Move the physio to Friday at ten.", latency: 0.01) }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(f.app.marks.map(\.word) == ["physio", "Friday"])
    #expect(f.app.marks.map(\.kind) == [.unsure, .llm])
    #expect(f.app.marks[1].sources == ["Claude Haiku 5.5"])
    #expect(f.app.marks[1].readings.map(\.text) == ["fry up", "fry day"])
    let editor = ReviewTextView(); editor.controller = f.app
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ characters: String = "") throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                                  characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        editor.keyDown(with: event)
    }
    try key(48)
    #expect(f.app.selectedMark == 0)
    try key(48)
    #expect(f.app.selectedMark == 1 && f.app.marks[0].outcome == .kept)
    // The arrows highlight a reading, previewed; the text doesn't change until it is picked.
    try key(125)
    #expect(f.app.highlighted == 0 && f.app.text == "Move the physio to Friday at ten.")
    try key(125); try key(125)
    #expect(f.app.highlighted == 1)
    try key(126); try key(126)
    #expect(f.app.highlighted == nil)
    try key(48, .shift)
    #expect(f.app.selectedMark == 0)
    try key(18, .command, "1")
    #expect(f.app.text == "Move the fizzy oh to Friday at ten.")
    // A pick goes on to the next mark still open; the marks after it moved with the text.
    #expect(f.app.selectedMark == 1 && f.app.ranges[1] == NSRange(location: 21, length: 6))
    #expect(f.app.outcomes.map(\.outcome) == [.picked, .kept])
    f.app.toggle()
    #expect(f.app.phase == .review && f.app.text == "Move the fizzy oh to Friday at ten.")
    #expect(try f.store.recordings(includeClips: true).count == 1)
}

@Test @MainActor func aFailedModelDoesNotBlockSuccessfulReview() async throws {
    let f = try fixture(); defer { f.cleanup() }
    f.app.inferenceOverride = { model, _, _ in if model.id == "fast" { throw FennecError("Provider unavailable") }; return Inference(text: "Send report.", latency: 0.01) }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(try f.store.transcripts(take.id).count == 2)
    #expect(try f.store.transcripts(take.id).filter { $0.error != nil }.count == 1)
    #expect(f.app.chips.allSatisfy { $0.status != "Waiting" && $0.status != "Running" })
}

@Test @MainActor func unreadyEnabledModelIsNotSilentlyOmitted() async throws {
    let f = try fixture(); defer { f.cleanup() }
    f.app.models.states["fast"] = "Needs key"
    f.app.inferenceOverride = { model, _, _ in
        if model.id == "fast" { throw FennecError("Needs key") }
        return Inference(text: "Send report.", latency: 0.01)
    }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(f.app.chips.count == 2)
    #expect(try f.store.transcripts(take.id).count == 2)
    #expect(try f.store.transcripts(take.id).first(where: { $0.model == "fast" })?.error == "Needs key")
}

@Test @MainActor func enabledModelChangesApplyToTheNextDictation() async throws {
    let f = try fixture(); defer { f.cleanup() }
    let fast = try #require(f.app.models.catalog.first { $0.id == "fast" })
    f.app.models.setEnabled(fast, false)
    f.app.start(); try await wait { f.app.phase == .listening }
    let first = try #require(f.app.recordingID)
    f.app.stop(); try await wait { f.app.phase == .review }
    #expect(try f.store.transcripts(first).map(\.model) == ["slow"])
    #expect(f.app.chips.map(\.id) == ["slow"])
    f.app.cancel()

    f.app.models.setEnabled(fast, true)
    f.app.start(); try await wait { f.app.phase == .listening }
    let second = try #require(f.app.recordingID)
    #expect(second != first)
    f.app.stop(); try await wait { f.app.phase == .review }
    #expect(try Set(f.store.transcripts(second).map(\.model)) == ["fast", "slow"])
    #expect(try f.store.transcripts(first).map(\.model) == ["slow"])
    f.app.cancel()
}

@Test @MainActor func offlineOrARejectedKeyOffersTheTextOfAModelOnThisMacUncombined() async throws {
    let f = try fixture(); defer { f.cleanup() }
    f.app.models.states["here"] = "Ready"; f.app.models.enabled.insert("here")
    f.app.inferenceOverride = { model, _, _ in
        if model.id == "here" { return Inference(text: "Send the red report tomorrow.", latency: 0.01) }
        throw URLError(.notConnectedToInternet)
    }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .error }
    #expect(f.app.problem == .offline)
    #expect(f.app.heardHere?.model == "here")
    #expect(f.app.chips.first { $0.id == "fast" }?.value == "Offline")
    #expect(f.app.chips.first { $0.id == "here" }?.status == "Done")
    f.app.reviewHeard()
    #expect(f.app.phase == .review && f.app.uncombined && f.app.marks.isEmpty)
    #expect(f.app.text == "Send the red report tomorrow.")
    f.app.cancel()

    f.app.models.enabled.remove("here")
    f.app.inferenceOverride = { _, _, _ in throw ProviderStatus(code: 401) }
    f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .error }
    #expect(f.app.problem == .keyRejected && f.app.heardHere == nil)
    #expect(f.app.chips.allSatisfy { $0.status == "Failed" && $0.value == "Key rejected" })
    f.app.cancel()
    #expect(f.app.phase == .idle && f.app.problem == nil)
}

@Test @MainActor func nativeEditorUndoRestoresAPickAndItsMark() async throws {
    let f = try fixture(); defer { f.cleanup() }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: SuggestionEditor(dictation: f.app, fontSize: 22))
    window.contentView = host; host.layoutSubtreeIfNeeded()
    func editor(in view: NSView) -> ReviewTextView? {
        if let view = view as? ReviewTextView { return view }
        return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }
    let view = try #require(editor(in: host)), undo = try #require(view.undoManager)
    undo.groupsByEvent = false
    let original = f.app.text
    #expect(view.string == original)
    f.app.nextMark()
    undo.beginUndoGrouping(); f.app.pick(0); undo.endUndoGrouping()
    #expect(view.string == "Send the blue report tomorrow." && f.app.text == view.string)
    #expect(f.app.marks[0].outcome == .picked && f.app.ranges[0] == NSRange(location: 9, length: 4))
    undo.undo()
    #expect(view.string == original && f.app.text == original)
    #expect(f.app.marks[0].outcome == .notLookedAt && f.app.ranges[0] == NSRange(location: 9, length: 3))
    undo.redo()
    #expect(view.string == "Send the blue report tomorrow." && f.app.text == view.string)
    #expect(f.app.marks[0].outcome == .picked && f.app.ranges[0] == NSRange(location: 9, length: 4))
    undo.undo()
    // Typing before a mark moves it; typing inside it unmarks it.
    undo.beginUndoGrouping(); view.insertText("Ok. ", replacementRange: NSRange(location: 0, length: 0)); undo.endUndoGrouping()
    #expect(f.app.ranges[0] == NSRange(location: 13, length: 3) && f.app.text == "Ok. " + original)
    undo.beginUndoGrouping(); view.insertText("x", replacementRange: NSRange(location: 14, length: 0)); undo.endUndoGrouping()
    #expect(f.app.ranges[0] == nil && f.app.openMarks.isEmpty)
    // Undoing ordinary typing brings the mark back with the word.
    undo.undo()
    #expect(f.app.text == "Ok. " + original && f.app.ranges[0] == NSRange(location: 13, length: 3) && f.app.openMarks == [0])

    // While a reading is previewed, a keystroke ends the preview and then types as usual; so does ⌘Z.
    f.app.selection = NSRange(location: 13, length: 3); f.app.highlighted = 0
    try await wait { host.layoutSubtreeIfNeeded(); return view.previewing }
    #expect(view.string == "Ok. Send the red blue report tomorrow." && f.app.text == "Ok. " + original)
    let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
    window.makeFirstResponder(view)
    undo.beginUndoGrouping(); view.keyDown(with: key); undo.endUndoGrouping()
    #expect(!view.previewing && f.app.highlighted == nil && f.app.text == "Ok. Send the x report tomorrow." && view.string == f.app.text)
    f.app.selection = NSRange(location: 4, length: 4); f.app.highlighted = nil
    view.undo(nil)
    #expect(f.app.text == "Ok. " + original && f.app.ranges[0] == NSRange(location: 13, length: 3))
}

@Test @MainActor func onlyAMissingConnectionIsOffline() {
    #expect(Dictation.cause(URLError(.notConnectedToInternet)) == .offline)
    #expect(Dictation.cause(URLError(.cannotFindHost)) == .offline)
    #expect(Dictation.cause(URLError(.serverCertificateUntrusted)) == nil)
    #expect(Dictation.cause(URLError(.badServerResponse)) == nil)
    #expect(Dictation.cause(URLError(.timedOut)) == nil)
    #expect(Dictation.cause(ProviderStatus(code: 402)) == .noCredit)
    // A dropped connection is sent again, and a 403 is the model's own, such as moderation.
    #expect(Dictation.cause(URLError(.networkConnectionLost)) == nil && Dictation.cause(ProviderStatus(code: 403)) == nil)
}

@Test @MainActor func aDictationKeepsTheLLMItAskedWhenSettingsChangeMeanwhile() async throws {
    let f = try fixture(); defer { f.cleanup() }
    f.app.inferenceOverride = { model, _, _ in Inference(text: model.id == "fast" ? "Move it to fry up." : "Move it to fry day.", latency: 0.01) }
    f.app.combiningOverride = { [defaults = f.defaults] _, _, _ in
        defaults.set("consensus", forKey: DefaultsKey.combining)
        return Inference(text: "Move it to Friday.", latency: 0.01)
    }
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(f.app.message == "Combined · Claude Haiku 5.5" && f.app.combiner == "Claude Haiku 5.5" && !f.app.fallback)
    #expect(f.app.marks.first?.kind == .llm && f.app.marks.first?.sources == ["Claude Haiku 5.5"])
}

@Test func microphoneMeterKeepsTwentyHertz() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-meter-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let writer = try WAVWriter(destination: root.appendingPathComponent("meter.wav"), sampleRate: 48_000)
    let state = CaptureState(writer: writer, rate: 48_000, onLevel: { _ in }, onError: { _ in })
    let silence = [Float](repeating: 0, count: 960) // A 20 ms input buffer.
    #expect(state.level(samples: []) == nil)
    var updates: [CaptureLevel] = []
    for _ in 0..<50 { if let value = state.level(samples: silence) { updates.append(value) } }
    #expect(updates.first?.elapsed == 0.02)
    #expect(updates.filter { $0.elapsed > 0.02 }.count == 20)
    #expect(updates.last?.elapsed == 1)
    #expect(updates.allSatisfy { $0.db == -120 })
    let invalid = [Float](repeating: .nan, count: 960)
    let invalidLevels = (0..<5).compactMap { _ in state.level(samples: invalid) }
    #expect(!invalidLevels.isEmpty && invalidLevels.allSatisfy { $0.db.isFinite })
    _ = try writer.finish()
}

@Test @MainActor func cancellingAndRestartingDuringTargetCaptureStartsOnlyOneTake() async throws {
    let f = try fixture(); defer { f.cleanup() }
    var shown = 0
    f.app.showPanel = { _ in shown += 1 }
    f.app.start()
    #expect(f.app.phase == .starting)
    f.app.cancel()
    #expect(f.app.phase == .idle)
    f.app.start()
    try await wait { f.app.phase == .listening }
    #expect(shown == 1)
    #expect(try f.store.recordings().count == 1)
    f.app.cancel()
    #expect(f.app.phase == .idle)
}

@Test @MainActor func approvingADictationCountsTowardTheNextSuggestion() async throws {
    let f = try fixture(); defer { f.cleanup() }
    #expect(f.app.suggestions.dictations == 0 && f.app.suggestions.next == .dictate)
    let (take, _) = try f.take(); f.app.reviewFromHistory(take)
    try await wait { f.app.phase == .review }
    #expect(f.app.suggestions.dictations == 0)
    f.app.cancel()
    let transcript = try #require(try f.store.transcripts(take.id).first { $0.text != nil })
    _ = try f.store.approve(recordingID: take.id, consolidationID: f.store.addConsensus(recordingID: take.id, transcriptID: transcript.id, text: "Approved."), text: "Approved.")
    f.app.refreshHistory()
    #expect(f.app.suggestions.dictations == 1 && f.app.suggestions.next == .dictate)
}

@Test @MainActor func importingOrTurningOnAModelOfYourVoiceMovesTurnOnWithoutAHistoryRefresh() throws {
    let f = try fixture(); defer { f.cleanup() }
    let package = try JSONDecoder().decode(ModelPackage.self, from: Data("""
        {"format":1,"name":"Fennec v1","base":"fast","runtime":"whisper","files":[],"trained_on":[],"heldout_wer":null,"created_at":"2026-10-14T18:02:00Z"}
        """.utf8))
    f.app.models.packages = [(package, f.root.appendingPathComponent("models/fennec-v1.fennecmodel"))]
    #expect(f.app.suggestions.newest == .init(id: "imported:fennec-v1.fennecmodel", name: "Fennec v1", createdAt: "2026-10-14T18:02:00Z", on: false))
    // Turning it on answers Turn on.
    f.app.models.enabled.insert("imported:fennec-v1.fennecmodel")
    #expect(f.app.suggestions.newest?.on == true)
    f.app.models.packages = []
    #expect(f.app.suggestions.newest == nil)
}

@Test @MainActor func notNowPostponesTheSuggestionAndTheMenuNamesIt() throws {
    let f = try fixture(); defer { f.cleanup() }
    for _ in 0..<20 {
        let (take, processed) = try f.take()
        let transcript = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "fast", text: "Approved.", error: nil, startedAt: "now", latency: 1)
        _ = try f.store.approve(recordingID: take.id, consolidationID: f.store.addConsensus(recordingID: take.id, transcriptID: transcript, text: "Approved."), text: "Approved.")
    }
    f.app.refreshHistory()
    #expect(f.app.suggestions.next == .tune && Suggestions.Next.tune.item == "Tune: Compare Models on Your Dictations…")
    f.app.notNow()
    #expect(f.app.suggestions.next == nil && f.defaults.string(forKey: DefaultsKey.tuneNotNow) != nil)
    // A model of your voice to turn on comes first; Not now waits for another one.
    let package = try JSONDecoder().decode(ModelPackage.self, from: Data("""
        {"format":1,"name":"Fennec v1","base":"fast","runtime":"whisper","files":[],"trained_on":[],"heldout_wer":null,"created_at":"2026-10-14T18:02:00Z"}
        """.utf8))
    f.app.models.packages = [(package, f.root.appendingPathComponent("models/fennec-v1.fennecmodel"))]
    #expect(f.app.suggestions.next == .turnOn("Fennec v1") && Suggestions.Next.turnOn("Fennec v1").item == "Turn On Fennec v1")
    f.app.notNow()
    #expect(f.app.suggestions.next == nil)
    f.app.tuned()
    #expect(f.defaults.string(forKey: DefaultsKey.tunedAt) != nil)
}

@Test @MainActor func aNewerKeyCheckWinsOverAnOlderSlowerOne() async throws {
    let f = try fixture(); defer { f.cleanup() }
    var saved = "old", older: CheckedContinuation<Void, Never>?, olderAnswered = false
    f.app.readKey = { _ in saved }
    f.app.checkKeyOverride = { key in
        guard key == "old" else { return .init(status: .works(left: 5)) }
        await withCheckedContinuation { older = $0 }
        olderAnswered = true
        return .init(status: .rejected)
    }
    f.app.checkKey()
    try await wait { older != nil }
    saved = "new"
    f.app.checkKey()
    #expect(f.app.key == nil)
    try await wait { f.app.key != nil }
    // The older check's rejection, arriving later, never pauses the models.
    older?.resume()
    try await wait { olderAnswered }
    #expect(f.app.key == .works(left: 5))
}

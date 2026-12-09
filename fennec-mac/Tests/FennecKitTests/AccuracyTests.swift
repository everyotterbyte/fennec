import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

/// Fast and slow cloud models in use, both answering "hello world", and one on this Mac that isn't ready.
@MainActor private func fixture() throws -> AppFixture {
    let f = try AppFixture(cloud: ["fast", "slow"], local: ["local"])
    f.app.models.enabled = ["fast", "slow"]
    f.app.inferenceOverride = { model, _, _ in
        try await Task.sleep(for: .milliseconds(model.id == "fast" ? 10 : 100))
        return Inference(text: "hello world", latency: model.id == "fast" ? 0.1 : 0.2, cost: 0.001)
    }
    return f
}

private extension DataFixture {
    /// A dictation of "hello world", approved, or with `parent` a say-it-again clip of it.
    func approved(parent: String? = nil) throws -> (Recording, Int64) {
        let (take, processed) = try take(parent: parent)
        try approve(take, transcript(take, processed, model: "seed", text: "hello world"), text: "hello world")
        return (take, processed)
    }
    /// A set recorded in Fennec, like Setup's voice test, with one kept take per phrase.
    func recordedSet(count: Int = 1, processed: Bool = true) throws -> String {
        let phrases = (0..<count).map { TestPhrase(id: "p\($0)", category: "prose", text: "hello world", spokenHint: nil) }
        let set = try store.createRecordedSet(name: "Voice test", phrases: phrases)
        for phrase in phrases {
            let take = try store.beginTestTake(set: set, phrase: phrase, microphone: Microphone(uid: "mic", name: "Microphone"))
            let writer = try WAVWriter(destination: store.url(for: take.path), sampleRate: 16_000)
            try writer.append([Float](repeating: 0.1, count: 3200))
            try store.finishRecording(take.id, info: writer.finish())
            if processed {
                let path = String(take.path.dropLast(4)) + ".processed.wav"
                try FileManager.default.copyItem(at: store.url(for: take.path), to: store.url(for: path))
                _ = try store.addProcessed(recordingID: take.id, path: path, result: ProcessedAudio(duration: 0.2, pausesShortened: 0, noSpeech: false))
            }
            try store.keepTestTake(take.id)
        }
        return set
    }
}

@MainActor private final class BackfillGate {
    var opened = false
    var waiting: [CheckedContinuation<Void, Never>] = []
    var active: [String: Int] = [:]
    var peak = 0
    var completedFast = Set<URL>()
    func wait() async {
        if !opened { await withCheckedContinuation { waiting.append($0) } }
    }
    func open() { opened = true; let pending = waiting; waiting = []; for continuation in pending { continuation.resume() } }
}

@Test @MainActor func fastBackfillModelContinuesWhileAnotherModelIsStalled() async throws {
    let f = try fixture(); defer { f.cleanup() }
    for _ in 0..<3 { _ = try f.approved() }
    let gate = BackfillGate()
    f.app.inferenceOverride = { model, audio, _ in
        if model.id == "slow" { await gate.wait() }
        else { gate.completedFast.insert(audio) }
        return Inference(text: "hello world", latency: 0.01)
    }
    let plan = try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["fast", "slow"])
    let task = Task { await f.app.backfill(plan) }
    // Fast's answers are saved while slow still holds every recording's batch open.
    try await wait { gate.completedFast.count == 3 && !gate.waiting.isEmpty && (try? f.app.backfillPlan(set: TestSet.dictationsID, selected: ["fast"]).count) == 0 }
    gate.open(); await task.value
    #expect(try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["fast", "slow"]).count == 0)
}

@Test @MainActor func backfillBoundsConcurrencyAndStopDrainsOnlyActiveRequests() async throws {
    let f = try fixture(); defer { f.cleanup() }
    for _ in 0..<3 { _ = try f.approved() }
    let base = f.app.models.catalog[0]
    let entries = (0..<8).map { index in var model = base; model.id = "cloud-\(index)"; return model }
    f.app.models.catalog = entries
    for model in entries { f.app.models.states[model.id] = "Ready" }
    let gate = BackfillGate()
    f.app.inferenceOverride = { model, _, _ in
        gate.active[model.id, default: 0] += 1
        gate.peak = max(gate.peak, gate.active.values.reduce(0, +))
        defer { gate.active[model.id, default: 1] -= 1 }
        await gate.wait()
        return Inference(text: "hello world", latency: 0.01)
    }
    let selected = Set(entries.map(\.id))
    let plan = try f.app.backfillPlan(set: TestSet.dictationsID, selected: selected)
    #expect(plan.count == 24)
    let task = Task { await f.app.backfill(plan) }
    try await wait { gate.waiting.count == 6 }
    #expect(gate.peak == 6)
    f.app.cancelBackfill(); gate.open(); await task.value
    // The six requests in flight were saved; nothing more was sent.
    #expect(try f.app.backfillPlan(set: TestSet.dictationsID, selected: selected).count == 18)
}

@Test @MainActor func backfillSkipsSuccessRetriesFailuresAndPreservesFinalsAndGuesses() async throws {
    let f = try fixture(); defer { f.cleanup() }
    let (take, processed) = try f.approved()
    let (cancelled, _) = try f.take(); try f.store.markCancelled(cancelled.id)
    _ = try f.approved(parent: take.id)
    _ = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "fast", text: "hello world", error: nil, startedAt: "now", latency: 0.1)
    _ = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "fast", text: nil, error: "offline", startedAt: "later", latency: 0.1)
    _ = try f.store.addTranscript(recordingID: take.id, processedID: processed, model: "slow", text: nil, error: "offline", startedAt: "now", latency: 0.1)
    let plan = try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["fast", "slow"])
    #expect(plan.count == 1 && plan.jobs.count == 1)
    #expect(abs(plan.durationCost - 0.004 * 0.2 / 60) < 1e-9)
    await f.app.backfill(plan)
    #expect(!f.app.backfilling)
    #expect(try f.store.transcripts(take.id).count == 5)
    let row = try f.store.recordings().first { $0.id == take.id }
    #expect(row?.guess == "hello world" && row?.finalText == "hello world")
    #expect(try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["fast", "slow"]).count == 0)
    #expect(try f.store.scores(models: ["fast", "slow"])["slow"]?.count == 1)
    #expect(throws: (any Error).self) { try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["local"]) }
    f.app.models.states["slow"] = "Needs key"
    #expect(throws: (any Error).self) { try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["slow"]) }
}

@Test @MainActor func backfillRecordedSetAndStopKeepCompletedResults() async throws {
    let f = try fixture(); defer { f.cleanup() }
    // Six recordings' requests go out at once; the seventh waits.
    let id = try f.recordedSet(count: 7)
    let plan = try f.app.backfillPlan(set: id, selected: ["slow"])
    #expect(plan.count == 7)
    let gate = BackfillGate()
    f.app.inferenceOverride = { _, _, _ in await gate.wait(); return Inference(text: "hello world", latency: 0.1) }
    let task = Task { await f.app.backfill(plan) }
    try await wait { gate.waiting.count == 6 }
    f.app.cancelBackfill(); gate.open()
    await task.value
    #expect(try f.app.backfillPlan(set: id, selected: ["slow"]).count == 1)
    #expect(try f.store.recordings().isEmpty)
    let fair = try f.store.scores(models: ["slow"], sets: [id])
    #expect(fair["slow"]?.count == 6 && fair["slow"]?.wer == 0)
}

@Test @MainActor func backfillFailuresCanBeRetriedAndOldAudioResultsNeedANewRun() async throws {
    let f = try fixture(); defer { f.cleanup() }
    let (take, old) = try f.approved()
    _ = try f.store.addTranscript(recordingID: take.id, processedID: old, model: "fast", text: "hello world", error: nil, startedAt: "now", latency: 0.1)
    _ = try f.store.addProcessed(recordingID: take.id, path: take.path, result: ProcessedAudio(duration: 0.2, pausesShortened: 0, noSpeech: false))
    #expect(try f.store.scores(models: ["fast"])["fast"]?.count == 0)
    let plan = try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["fast"])
    f.app.inferenceOverride = { _, _, _ in throw FennecError("Offline") }
    await f.app.backfill(plan)
    #expect(try f.store.transcripts(take.id).first?.error?.contains("Offline") == true)
    #expect(try f.store.transcripts(take.id).count == 3)
    #expect(try f.app.backfillPlan(set: TestSet.dictationsID, selected: ["fast"]).count == 1)
    f.app.inferenceOverride = { _, _, _ in Inference(text: "hello world", latency: 0.1) }
    await f.app.backfill(plan)
    #expect(try f.store.transcripts(take.id).count == 4)
    #expect(try f.store.scores(models: ["fast"])["fast"]?.wer == 0)
}

@Test @MainActor func unprocessedTestTakeIsPreparedBeforeCloudBackfill() async throws {
    let f = try fixture(); defer { f.cleanup() }
    let id = try f.recordedSet(processed: false)
    let take = try #require(f.store.testRecordings(sets: [id]).first)
    let raw = try Data(contentsOf: f.store.url(for: take.path))
    #expect(try f.store.latestProcessed(take.id) == nil)
    await f.app.backfill(try f.app.backfillPlan(set: id, selected: ["fast"]))
    #expect(try f.store.latestProcessed(take.id) != nil)
    #expect(try f.store.scores(models: ["fast"], sets: [id])["fast"]?.wer == 0)
    #expect(try Data(contentsOf: f.store.url(for: take.path)) == raw)
    #expect(sql(f.root, "SELECT id FROM consolidations").isEmpty)
}

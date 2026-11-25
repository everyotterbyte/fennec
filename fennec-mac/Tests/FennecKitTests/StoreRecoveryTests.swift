import Foundation
import Testing
@testable import FennecKit

@Test func recordingSurvivesStaleHeaderAndPartialSample() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let take = try fixture.begin()
    let final = try fixture.store.url(for: take.path)
    var writer: WAVWriter? = try WAVWriter(destination: final, sampleRate: 48_000)
    try writer?.append([0.25, -0.5, 0.125])
    writer = nil // Simulate process teardown without finish/rename.
    let temporary = final.appendingPathExtension("tmp")
    let file = try FileHandle(forUpdating: temporary)
    try file.seek(toOffset: 0)
    try file.write(contentsOf: WAVWriter.header(rate: 48_000, bytes: 0)) // Crash before the last header update.
    try file.seekToEnd(); try file.write(contentsOf: Data([0x7F])); try file.close()
    #expect(try fixture.store.recover() == 1)
    let info = try WAVInfo.read(final)
    #expect(info.frames == 3)
    #expect(info.sampleRate == 48_000)
    #expect(!FileManager.default.fileExists(atPath: temporary.path))
    #expect(try fixture.store.recordings().first?.status == .recovered)
    #expect(try fixture.store.recover() == 0)
}

@Test func recoveryHandlesCrashBetweenRenameAndDatabaseUpdate() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let take = try fixture.begin(), url = try fixture.store.url(for: take.path)
    let writer = try WAVWriter(destination: url, sampleRate: 16_000)
    try writer.append([0.1, 0.2]); _ = try writer.finish()
    #expect(try fixture.store.recover() == 1)
    #expect(try fixture.store.recordings().first?.status == .recovered)
}

@Test func malformedRecoveryDoesNotHideOtherRecordings() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let bad = try fixture.begin(), good = try fixture.begin()
    let badURL = try fixture.store.url(for: bad.path).appendingPathExtension("tmp")
    let bytes = Data("an incomplete header".utf8)
    try bytes.write(to: badURL)
    let writer = try WAVWriter(destination: fixture.store.url(for: good.path), sampleRate: 16_000)
    try writer.append([0.2]); _ = try writer.finish()
    #expect(try fixture.store.recover() == 1)
    #expect(fixture.store.recoveryErrors.count == 1)
    #expect(try fixture.store.recordings().count == 2)
    #expect(try Data(contentsOf: badURL) == bytes)
}

@Test func pendingDeletionRestoresFilesBeforeOpeningHistory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-deletion-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var store: Store? = try Store(root: root)
    let take = try store!.beginRecording(microphone: Microphone(uid: "u", name: "Mic"), targetName: "App", targetBundleID: "app")
    let raw = try store!.url(for: take.path), writer = try WAVWriter(destination: raw, sampleRate: 16000)
    try writer.append([0.2]); try store!.finishRecording(take.id, info: writer.finish())
    let stage = root.appendingPathComponent(".deletion-test")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    try JSONSerialization.data(withJSONObject: ["ids": [take.id], "paths": [take.path]]).write(to: stage.appendingPathComponent("journal.json"))
    try FileManager.default.moveItem(at: raw, to: stage.appendingPathComponent("0"))
    store = nil
    let recovered = try Store(root: root)
    #expect(FileManager.default.fileExists(atPath: raw.path))
    #expect(try recovered.recordings().count == 1)
    #expect(!FileManager.default.fileExists(atPath: stage.path))
}

@Test func dataFolderHasOneOwnerAndCanBeReopened() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-lock-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var first: Store? = try Store(root: root)
    let take = try first!.beginRecording(microphone: Microphone(uid: "mic", name: "Mic"), targetName: "Target", targetBundleID: "target")
    #expect(throws: (any Error).self) { _ = try Store(root: root) }
    #expect(try first?.recordings().count == 1)
    first = nil
    let reopened = try Store(root: root)
    #expect(try reopened.recordings().first?.id == take.id)
}

@Test func unrelatedAudioAndSuggestionsCannotBeLinked() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    let first = try fixture.begin(), second = try fixture.begin()
    let processed = try fixture.store.addProcessed(recordingID: first.id, path: "first.wav", result: ProcessedAudio(duration: 1, pausesShortened: 0, noSpeech: false))
    #expect(throws: (any Error).self) {
        _ = try fixture.store.addTranscript(recordingID: second.id, processedID: processed, model: "apple", text: "Wrong take", error: nil, startedAt: "now", latency: 1)
    }
    let transcript = try fixture.store.addTranscript(recordingID: first.id, processedID: processed, model: "apple", text: "First", error: nil, startedAt: "now", latency: 1)
    #expect(throws: (any Error).self) { _ = try fixture.store.addConsensus(recordingID: second.id, transcriptID: transcript, text: "Wrong take") }
    let guess = try fixture.store.addConsensus(recordingID: first.id, transcriptID: transcript, text: "First")
    #expect(throws: (any Error).self) { _ = try fixture.store.approve(recordingID: second.id, consolidationID: guess, text: "Wrong final") }
    #expect(try fixture.store.recordings().allSatisfy { $0.finalText == nil })
}

@Test func relativePathsSurviveMoveAndRejectTraversalAndSymlinks() throws {
    let fixture = try DataFixture(); defer { fixture.cleanup() }
    #expect(throws: (any Error).self) { _ = try fixture.store.url(for: "../outside.wav") }
    #expect(throws: (any Error).self) { _ = try fixture.store.url(for: "/tmp/outside.wav") }
    try FileManager.default.createSymbolicLink(at: fixture.root.appendingPathComponent("escape"), withDestinationURL: FileManager.default.temporaryDirectory)
    #expect(throws: (any Error).self) { _ = try fixture.store.url(for: "escape/outside.wav") }
    let take = try fixture.begin()
    #expect(!take.path.hasPrefix("/"))
    #expect(try fixture.store.url(for: take.path).path.hasPrefix(fixture.root.path + "/"))
}

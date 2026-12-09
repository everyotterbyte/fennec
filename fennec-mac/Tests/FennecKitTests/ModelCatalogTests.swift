import AVFoundation
import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

private func bundledModels() throws -> [Model] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Fennec/Resources/models.json")
    return try JSONDecoder().decode([Model].self, from: Data(contentsOf: url))
}

@Test func catalogHasOnlyModelsThisAppRunsWithVerifiedArtifacts() throws {
    let entries = try bundledModels()
    #expect(Set(entries.map(\.id)).count == entries.count)
    for model in entries {
        #expect(model.lab?.isEmpty == false)
        if model.kind != "local" { continue }
        #expect(URL(string: try #require(model.source))?.scheme == "https")
        #expect(model.checkedAt != nil)
        if model.runtime == "apple" { continue }
        let download = try #require(model.download)
        #expect(download.bytes > 0)
        #expect(download.sha256.count == 64 && download.sha256.allSatisfy(\.isHexDigit))
        #expect(URL(string: download.url)?.scheme == "https")
        #expect(!model.requiredFiles.isEmpty)
        #expect(model.memory != nil && model.license != nil)
    }
    #expect(Set(entries.filter { $0.runtime == "whisper.cpp" }.map(\.id)) == ["whisper-large-v3", "whisper-large-v3-turbo", "whisper-large-v3-q5_0", "whisper-large-v3-turbo-q5_0", "distil-whisper-large-v3.5", "whisper-small.en"])
    #expect(entries.contains { $0.runtime == "transcribe.cpp" && $0.model == "voxtral" })
    #expect(Set(entries.filter { $0.runtime == "sherpa-onnx" }.compactMap(\.model)) == ["cohere", "parakeet", "canary", "moonshine", "sensevoice"])
    #expect(entries.first { $0.id == "openrouter:mai-transcribe-2" }?.lab == "Microsoft")
    let cloud = entries.filter { $0.kind == "cloud" }
    #expect(cloud.count == 33)
    #expect(Set(cloud.compactMap(\.model)).count == cloud.count)
    for model in cloud {
        #expect(model.provider == "openrouter")
        #expect(URL(string: model.source ?? "")?.host == "openrouter.ai")
        #expect(model.pricePerMinute != nil || (model.inputTokenPrice != nil && model.outputTokenPrice != nil))
    }
    // Existing downloaded model directories and historical IDs must survive.
    for id in ["whisper-large-v3", "whisper-large-v3-turbo", "cohere-transcribe-2b", "parakeet-tdt-0.6b-v3"] {
        #expect(entries.contains { $0.id == id && $0.download != nil })
    }
}

@Test @MainActor func openRouterMigrationPreservesEnabledChoicesAndSeparatesOldResults() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-router-migration-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "fennec-router-migration-\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set(["whisper-large-v3", "assemblyai:universal-3-5-pro", "mistral:voxtral-small", "elevenlabs:scribe-v2", "openrouter:mai-transcribe-2"], forKey: DefaultsKey.enabledModels)
    var entries = try bundledModels()
    for i in entries.indices where entries[i].kind == "cloud" { entries[i].provider = "test-fennec-catalog" }
    let models = try Models(root: root, entries: entries, defaults: preferences, prepareAtLaunch: false)
    let expected: Set<String> = ["whisper-large-v3", "openrouter:assemblyai/universal-3-5-pro", "openrouter:mistralai/voxtral-small-24b-2507-stt", "openrouter:elevenlabs/scribe-v2", "openrouter:mai-transcribe-2"]
    #expect(models.enabled == expected)
    #expect(Set(preferences.stringArray(forKey: DefaultsKey.enabledModels) ?? []) == expected)
    #expect(Set(models.active.map(\.id)) == expected)
    #expect(!models.catalog.contains { $0.id == "mistral:voxtral-small" })
    let reopened = try Models(root: root, entries: entries, defaults: preferences, prepareAtLaunch: false)
    #expect(reopened.enabled == expected)
    preferences.removeObject(forKey: DefaultsKey.enabledModels)
    let fresh = try Models(root: root, entries: entries, defaults: preferences, prepareAtLaunch: false)
    #expect(fresh.enabled.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_OPENROUTER_QA"] != nil))
func openRouterModelsTranscribeSpokenSampleWithOneKey() async throws {
    let savedKey = try Keys.get("openrouter")
    let key = try #require(savedKey)
    let audio = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-openrouter-qa-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: audio) }
    let say = try Process.run(URL(fileURLWithPath: "/usr/bin/say"), arguments: ["-o", audio.path, "--data-format=LEI16@16000", "Please send the report tomorrow morning."])
    say.waitUntilExit()
    let file = try AVAudioFile(forReading: audio)
    let duration = Double(file.length) / file.processingFormat.sampleRate
    for model in try bundledModels().filter({ $0.kind == "cloud" }) {
        do {
            let result = try await CloudSpeech.transcribe(model, audio: audio, key: key, duration: duration)
            #expect(!result.text.isEmpty)
            print("OPENROUTER QA \(model.model ?? model.id): passed")
        } catch { Issue.record("OpenRouter \(model.model ?? model.id): \(error.localizedDescription)") }
    }
    for method in ["openai", "anthropic"] {
        let result = try await Combiner.run(method: method, instructions: "Return the input unchanged.", input: "Please send the report tomorrow morning.", key: key)
        #expect(result.text.contains("report"))
        print("OPENROUTER COMBINER QA \(method): passed")
    }
}

@Test func modelCompatibilitySeparatesDiskRAMAndArchitecture() throws {
    var model = try #require(bundledModels().first { $0.id == "whisper-large-v3" })
    #expect(model.limitations(memory: 16_000_000_000, disk: 1, installed: false, appleSilicon: true).contains { $0.contains("disk space") })
    #expect(model.limitations(memory: 16_000_000_000, disk: 1, installed: true, appleSilicon: true).isEmpty)
    #expect(model.limitations(memory: 1, disk: Int64.max, installed: true, appleSilicon: true).contains { $0.contains("RAM") })
    #expect(model.limitations(memory: 1, disk: 1, installed: false, appleSilicon: true).count == 2)
    model.hardware = "apple-silicon"
    #expect(model.limitations(memory: Int64.max, disk: nil, installed: true, appleSilicon: false).contains("Requires Apple silicon."))
    model.kind = "cloud"
    #expect(model.limitations(memory: 1, disk: 1, installed: false, appleSilicon: false).isEmpty)
}

@Test @MainActor func installedCountsUseVerifiedFilesAndIgnoreEnabledAndCloudModels() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-inventory-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var entries = try bundledModels().filter { ["whisper-small.en", "whisper-large-v3-turbo"].contains($0.id) }
    // A model larger than any Mac's memory, from a lab Models doesn't list.
    var large = entries[0]; large.id = "too-large"; large.lab = "Alibaba"; large.memory = .max
    entries.append(large)
    let suite = "fennec-inventory-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set([], forKey: DefaultsKey.enabledModels)
    let models = try Models(root: root, entries: entries, defaults: defaults, prepareAtLaunch: false)
    #expect(!entries.contains { models.installed($0) })
    #expect(models.visibleCatalog.count == 2 && !models.visibleCatalog.contains { $0.labName == "Alibaba" })
    let model = try #require(entries.first { $0.id == "whisper-small.en" })
    let directory = models.root.appendingPathComponent(model.id)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("partial download".utf8).write(to: directory.appendingPathComponent("ggml-model.bin"))
    #expect(!models.installed(model))
    try Data(model.download!.sha256.utf8).write(to: directory.appendingPathComponent(".verified"))
    #expect(entries.filter { models.installed($0) } == [model])
    models.states[model.id] = "Loading failed"
    #expect(models.installed(model))
    models.enabled.insert(model.id); models.enabled.remove(model.id)
    #expect(models.installed(model))
    models.setEnabled(large, true)
    #expect(!models.enabled.contains(large.id))
    #expect(models.progress[large.id] == nil)
    #expect(models.notice.contains("RAM"))
    var cloud = model; cloud.id = "cloud"; cloud.kind = "cloud"
    #expect(!models.installed(cloud))
}

@Test @MainActor func aModelGoneFromTheCatalogStopsRunningAndKeepsItsFiles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-gone-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "fennec-gone-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["whisper-tiny.en", "whisper-small.en"], forKey: DefaultsKey.enabledModels)
    let weights = root.appendingPathComponent("models/whisper-tiny.en/ggml-model.bin")
    try FileManager.default.createDirectory(at: weights.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("weights".utf8).write(to: weights)
    let models = try Models(root: root, entries: bundledModels(), defaults: defaults, prepareAtLaunch: false)
    #expect(models.active.map(\.id) == ["whisper-small.en"])
    #expect(FileManager.default.fileExists(atPath: weights.path))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_CATALOG_RUNTIME_QA"] != nil))
func addedSherpaFamiliesTranscribeSyntheticSpeech() async throws {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FENNEC_CATALOG_RUNTIME_QA"]!)
    let audio = root.appendingPathComponent("speech.wav")
    if !FileManager.default.fileExists(atPath: audio.path) { _ = try AudioProcessor.process(raw: root.appendingPathComponent("speech.aiff"), destination: audio) }
    let runtime = LocalModels()
    for model in try bundledModels().filter({ ["canary-180m-flash", "moonshine-tiny-en", "sensevoice-small"].contains($0.id) }) {
        let directory = root.appendingPathComponent(model.id)
        if !FileManager.default.fileExists(atPath: directory.path) { _ = try await ModelInstaller.install(model, root: root) { _ in } }
        try await runtime.prepare(model, directory: directory)
        let result = try await runtime.transcribe(model, audio: audio, language: "en")
        print("CATALOG RUNTIME \(model.id): \(result.text)")
        #expect(result.text.lowercased().contains("send"))
        #expect(result.text.lowercased().contains("tomorrow"))
        await runtime.unload(model.id)
    }
}

@Test(arguments: ["whisper.cpp", "transcribe.cpp"])
func modelPackageValidationChecksHashesRuntimeBaseNameAndPaths(runtime: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-package-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let filename = runtime == "whisper.cpp" ? "ggml-model.bin" : "model.gguf"
    let file = root.appendingPathComponent(filename)
    try Data("fixture weights".utf8).write(to: file)
    let catalog = try JSONDecoder().decode([Model].self, from: JSONSerialization.data(withJSONObject: [["id": "test-base", "name": "Base", "kind": "local", "runtime": runtime, "model": "voxtral"]]))
    var json: [String: Any] = ["format": 1, "name": "My model", "base": "test-base", "runtime": runtime, "files": [["path": filename, "bytes": 15, "sha256": try ModelFiles.digest(file)]], "trained_on": ["train-01"], "heldout_wer": 0.1, "created_at": "2026-10-16T00:00:00Z"]
    func write() throws { try JSONSerialization.data(withJSONObject: json).write(to: root.appendingPathComponent("manifest.json")) }
    try write()
    #expect(try ModelFiles.validate(root, catalog: catalog, existingNames: []).name == "My model")
    #expect(throws: (any Error).self) { _ = try ModelFiles.validate(root, catalog: catalog, existingNames: ["my MODEL"]) }
    for (field, value) in [("format", 2 as Any), ("base", "missing" as Any), ("runtime", "unknown" as Any)] {
        let old = json[field]; json[field] = value; try write()
        #expect(throws: (any Error).self) { _ = try ModelFiles.validate(root, catalog: catalog, existingNames: []) }
        json[field] = old
    }
    try write(); try Data("changed weights".utf8).write(to: file)
    #expect(throws: (any Error).self) { _ = try ModelFiles.validate(root, catalog: catalog, existingNames: []) }
    for unsafe in ["../escape", "/tmp/escape", "folder/../../escape", "x\\y"] { #expect(throws: (any Error).self) { _ = try ModelFiles.child(unsafe, in: root) } }
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: FileManager.default.temporaryDirectory)
    #expect(throws: (any Error).self) { _ = try ModelFiles.child("link/file", in: root) }
}

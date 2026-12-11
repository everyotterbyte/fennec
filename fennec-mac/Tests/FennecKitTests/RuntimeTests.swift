import Foundation
import Darwin
import Metal
import Testing
@testable import FennecKit

/// Run separately from the ordinary suite so the RSS peak belongs to this
/// runtime. The JSON report stays outside the repository alongside the audio.
@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_VOXTRAL_QA"] != nil))
func voxtralPackageTranscribesAndReleases() async throws {
    let config = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FENNEC_VOXTRAL_QA"]!)
    struct Configuration: Decodable { var package: String; var audio: [String]; var report: String }
    let options = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: config))
    let catalogURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Fennec/Resources/models.json")
    let catalog = try JSONDecoder().decode([Model].self, from: Data(contentsOf: catalogURL))
    let importRoot = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-voxtral-import-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: importRoot, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: importRoot) }
    let (manifest, directory) = try ModelFiles.importPackage(URL(fileURLWithPath: options.package), root: importRoot, catalog: catalog, existingNames: [])
    var model = try #require(catalog.first { $0.id == manifest.base })
    model.id = "qa:voxtral"; model.name = manifest.name; model.download = nil
    let runtime = LocalModels()
    func memory() -> [String: UInt64] {
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return ["peak_rss_bytes": UInt64(usage.ru_maxrss), "resident_bytes": status == KERN_SUCCESS ? info.resident_size : 0,
                "peak_footprint_bytes": status == KERN_SUCCESS ? UInt64(max(0, info.ledger_phys_footprint_peak)) : 0,
                "metal_allocated_bytes": UInt64(MTLCreateSystemDefaultDevice()?.currentAllocatedSize ?? 0),
                "footprint_bytes": status == KERN_SUCCESS ? info.phys_footprint : 0]
    }
    let before = memory()
    let loadStart = Date()
    try await runtime.prepare(model, directory: directory)
    let loadSeconds = Date().timeIntervalSince(loadStart), loaded = memory()
    var results: [[String: Any]] = []
    for path in options.audio {
        let result = try await runtime.transcribe(model, audio: URL(fileURLWithPath: path), language: "en")
        #expect(!result.text.isEmpty)
        results.append(["audio": path, "text": result.text, "latency_seconds": result.latency, "memory": memory()])
    }
    await runtime.unload(model.id)
    await #expect(throws: (any Error).self) { try await runtime.transcribe(model, audio: URL(fileURLWithPath: options.audio[0]), language: "en") }
    let report: [String: Any] = ["before": before, "loaded": loaded, "load_seconds": loadSeconds,
                               "results": results, "unloaded": memory(), "physical_memory_bytes": ProcessInfo.processInfo.physicalMemory]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: options.report), options: .atomic)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_RUNTIME_QA"] != nil))
func nativeRuntimesTranscribeSyntheticSpeech() async throws {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FENNEC_RUNTIME_QA"]!)
    let audio = root.appendingPathComponent("speech.wav")
    if !FileManager.default.fileExists(atPath: audio.path) { _ = try AudioProcessor.process(raw: root.appendingPathComponent("speech.aiff"), destination: audio) }
    let catalog = try JSONDecoder().decode([Model].self, from: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Fennec/Resources/models.json")))
    #expect(try ModelFiles.digest(root.appendingPathComponent("whisper/ggml-model.bin")) == "921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f")
    let runtime = LocalModels()
    let models = catalog.filter { ["whisper-large-v3", "cohere-transcribe-2b", "parakeet-tdt-0.6b-v3"].contains($0.id) }
    for model in models {
        let directory = root.appendingPathComponent(model.runtime == "whisper.cpp" ? "whisper" : model.model!)
        if !FileManager.default.fileExists(atPath: directory.path), model.runtime == "sherpa-onnx" {
            let archive = root.appendingPathComponent(model.model! + ".tar.bz2")
            if FileManager.default.fileExists(atPath: archive.path) {
                #expect(try ModelFiles.digest(archive) == model.download?.sha256)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try ModelInstaller.extract(archive, into: directory, limit: 10_000_000_000)
            }
        }
        guard FileManager.default.fileExists(atPath: directory.path) else { throw FennecError("Missing runtime QA model: \(model.id)") }
        try await runtime.prepare(model, directory: directory)
        let result = try await runtime.transcribe(model, audio: audio, language: "en")
        print("NATIVE RUNTIME \(model.runtime == "whisper.cpp" ? "whisper.cpp (tiny.en test weights)" : model.id): \(result.text) [\(result.latency)s]")
        #expect(result.text.lowercased().contains("report"))
        #expect(result.text.lowercased().contains("tomorrow"))
        await runtime.unload(model.id)
    }
}

@Test func archivesRejectTraversalLinksAndDuplicateFiles() throws {
    func tar(_ entries: [(String, UInt8, String)]) -> Data {
        var output = Data()
        for (name, type, value) in entries {
            var header = [UInt8](repeating: 0, count: 512)
            func field(_ value: String, at index: Int, length: Int) { for (offset, byte) in value.utf8.prefix(length).enumerated() { header[index+offset] = byte } }
            field(name, at: 0, length: 100); field("0000600", at: 100, length: 8); field("0000000", at: 108, length: 8); field("0000000", at: 116, length: 8)
            let bytes = type == 48 ? Data(value.utf8) : Data()
            field(String(format: "%011o", bytes.count), at: 124, length: 12); field("00000000000", at: 136, length: 12)
            for i in 148..<156 { header[i] = 32 }; header[156] = type
            if type != 48 { field(value, at: 157, length: 100) }
            field("ustar", at: 257, length: 6); field("00", at: 263, length: 2)
            field(String(format: "%06o", header.reduce(0) { $0+Int($1) }), at: 148, length: 6); header[154] = 0; header[155] = 32
            output.append(contentsOf: header); output.append(bytes)
            output.append(Data(repeating: 0, count: (512-bytes.count%512)%512))
        }
        output.append(Data(repeating: 0, count: 1024)); return output
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-archive-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    for (index, entries) in [[("../escape", UInt8(48), "data")], [("/tmp/escape", UInt8(48), "data")], [("link", UInt8(50), "/tmp")], [("link", UInt8(49), "other")], [("same", UInt8(48), "one"), ("same", UInt8(48), "two")]].enumerated() {
        let archive = root.appendingPathComponent("\(index).tar"), destination = root.appendingPathComponent("out-\(index)")
        try tar(entries).write(to: archive); try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try ModelInstaller.extract(archive, into: destination, limit: 1000) }
    }
    let archive = root.appendingPathComponent("valid.tar"), destination = root.appendingPathComponent("valid")
    try tar([("folder/model.bin", 48, "weights")]).write(to: archive); try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    try ModelInstaller.extract(archive, into: destination, limit: 100)
    #expect(try String(contentsOf: destination.appendingPathComponent("folder/model.bin"), encoding: .utf8) == "weights")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_NETWORK_QA"] == "1"))
func nativeDownloadUsesHTTPSAndCanBeCancelled() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-network-qa-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("README.md")
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            let download = ModelDownload(destination: destination) { _ in }
            _ = try await download.start(URL(string: "https://raw.githubusercontent.com/ggml-org/whisper.cpp/v1.9.2/README.md")!)
            #expect(try Data(contentsOf: destination).count > 1000)
        }
        group.addTask { try await Task.sleep(for: .seconds(30)); throw FennecError("Native HTTPS download timed out.") }
        _ = try await group.next(); group.cancelAll()
    }
    let content = try Data(contentsOf: destination), hash = try ModelFiles.digest(destination)
    func model(_ id: String, hash: String) throws -> Model {
        let json: [String: Any] = ["id": id, "name": id, "kind": "local", "runtime": "whisper.cpp", "download": ["url": "https://raw.githubusercontent.com/ggml-org/whisper.cpp/v1.9.2/README.md", "bytes": content.count, "sha256": hash, "file": "ggml-model.bin"]]
        return try JSONDecoder().decode(Model.self, from: JSONSerialization.data(withJSONObject: json))
    }
    let installed = try await ModelInstaller.install(model("valid-fixture", hash: hash), root: root) { _ in }
    #expect(try Data(contentsOf: installed.appendingPathComponent("ggml-model.bin")) == content)
    #expect(try String(contentsOf: installed.appendingPathComponent(".verified"), encoding: .utf8) == hash)
    let bad = try model("bad-fixture", hash: String(repeating: "0", count: 64))
    await #expect(throws: (any Error).self) { _ = try await ModelInstaller.install(bad, root: root) { _ in } }
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("bad-fixture").path))
    #expect(try !FileManager.default.contentsOfDirectory(atPath: root.path).contains(where: { $0.hasPrefix(".download-") }))
    let cancelled = root.appendingPathComponent("cancelled")
    let task = Task {
        let download = ModelDownload(destination: cancelled) { _ in }
        _ = try await download.start(URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3.bin")!)
    }
    task.cancel()
    await #expect(throws: (any Error).self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: cancelled.path))
}

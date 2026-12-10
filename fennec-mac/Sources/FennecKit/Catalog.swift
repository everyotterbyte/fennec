import CryptoKit
import Foundation

public struct Model: Codable, Identifiable, Sendable, Hashable {
    public var id: String
    public var name: String
    /// "cloud" or "local"; the catalog's own string, so a kind this build doesn't know is neither.
    public var kind: String
    public var isCloud: Bool { kind == "cloud" }
    public var isLocal: Bool { kind == "local" }
    public var runtime: String?
    /// The runtime, if this build knows it.
    public var engine: Runtime? { runtime.flatMap(Runtime.init) }
    public enum Runtime: String { case apple, whisper = "whisper.cpp", sherpa = "sherpa-onnx", transcribe = "transcribe.cpp" }
    public var provider: String?
    public var model: String?
    public var memory: Int64?
    public var pricePerMinute: Double?
    public var inputTokenPrice: Double?
    public var outputTokenPrice: Double?
    public var priceDescription: String {
        if let pricePerMinute { return String(format: "From $%.4f / minute", pricePerMinute) }
        if let inputTokenPrice, let outputTokenPrice { return String(format: "$%.2f input / $%.2f output per million tokens", inputTokenPrice * 1_000_000, outputTokenPrice * 1_000_000) }
        return "Price unavailable"
    }
    public var source: String?
    public var checkedAt: String?
    public var download: Download?
    public var lab: String?
    /// Versions of one model share a family; the top 4 holds at most one per family.
    public var family: String?
    public var license: String?
    public var hardware: String?
    /// The languages it hears, as ISO 639-1 codes, English first; nil when English is the only one (spec › Languages).
    public var languages: [String]?
    /// It can be sent no language: it works out which of its languages it hears.
    public var withoutLanguage: Bool?
    /// Whether it runs on a dictation in `language`, a code or Mixed: one in a language it hears, Mixed when it can be sent
    /// none and hears every one of the `speaker`'s languages.
    public func hears(_ language: String, speaker: [String] = [Language.english]) -> Bool {
        let heard = languages ?? [Language.english]
        return language == Language.mixed ? withoutLanguage == true && speaker.allSatisfy(heard.contains) : heard.contains(language)
    }
    public var labName: String { lab ?? provider ?? "Other" }
    /// A model of the speaker's voice, imported from a `.fennecmodel` package; its ID names the package's folder.
    public static func isOwn(_ id: String) -> Bool { id.hasPrefix("imported:") }
    public var isOwn: Bool { Self.isOwn(id) }
    /// Yours first, then the others on this Mac, then the cloud: 0, 1 and 2.
    public var place: Int { isOwn ? 0 : isLocal ? 1 : 2 }
    /// Peak installation space: payload plus an estimate for unpacked archives.
    public var installationBytes: Int64? { download.map { [.whisper, .transcribe].contains(engine) ? $0.bytes : $0.bytes * 3 } }
    public var requiredFiles: [String] {
        if engine == .whisper { return ["ggml-model.bin"] }
        if engine == .transcribe, model == "voxtral" { return ["model.gguf"] }
        guard engine == .sherpa else { return [] }
        switch model {
        case "cohere", "canary": return ["encoder.int8.onnx", "decoder.int8.onnx", "tokens.txt"]
        case "parakeet": return ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"]
        case "moonshine": return ["encoder_model.ort", "decoder_model_merged.ort", "tokens.txt"]
        case "sensevoice": return ["model.int8.onnx", "tokens.txt"]
        default: return []
        }
    }
    public func limitations(memory physicalMemory: Int64, disk availableDisk: Int64?, installed: Bool, appleSilicon: Bool) -> [String] {
        guard isLocal else { return [] }
        var reasons: [String] = []
        if hardware == "apple-silicon", !appleSilicon { reasons.append("Requires Apple silicon.") }
        if let memory, memory > physicalMemory {
            reasons.append("Estimated RAM needed: \(ByteCountFormatter.string(fromByteCount: memory, countStyle: .memory)); this Mac has \(ByteCountFormatter.string(fromByteCount: physicalMemory, countStyle: .memory)).")
        }
        if !installed, let required = installationBytes, let availableDisk, required > availableDisk {
            reasons.append("Not enough disk space: about \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) needed; \(ByteCountFormatter.string(fromByteCount: availableDisk, countStyle: .file)) free.")
        }
        return reasons
    }
    public struct Download: Codable, Sendable, Hashable {
        public var url: String
        public var bytes: Int64
        public var sha256: String
        public var file: String
    }
}

/// A dictation's language (spec › Languages): an ISO 639-1 code, or Mixed.
public enum Language {
    public static let english = "en", mixed = "mixed"
    /// The catalog's languages written without spaces between words, which scoring can't rank: Japanese, Chinese, Thai,
    /// Lao, Khmer, Burmese and Tibetan. Settings doesn't offer them, and they have no voice test.
    public static let unspaced: Set<String> = ["ja", "zh", "th", "lo", "km", "my", "bo"]
    /// Its name in the Mac's language, or in `locale`'s.
    public static func name(_ code: String, in locale: Locale = .current) -> String {
        code == mixed ? "Mixed" : locale.localizedString(forLanguageCode: code).map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? code
    }
    /// A language's name, or a mix's: "English + Bulgarian".
    public static func name(_ code: String, mix: [String]) -> String { code == mixed ? mix.map { name($0) }.joined(separator: " + ") : name(code) }
    /// Its two-letter code as the panel shows it (EN, BG), or Mixed.
    public static func code(_ code: String) -> String { code == mixed ? "Mixed" : code.uppercased() }
    /// The speaker's languages one of its `models` hears, then Mixed when there are two or more and one of Mixed's models
    /// hears them all and can be sent none; with English alone, English.
    public static func choices(_ speaker: [String], models: (String) -> [Model]) -> [String] {
        guard speaker.count > 1 else { return [english] }
        let heard = speaker.filter { language in models(language).contains { $0.hears(language) } }
        return heard.count > 1 && models(mixed).contains(where: { $0.hears(mixed, speaker: heard) }) ? heard + [mixed] : heard
    }
    /// What a model is asked for a dictation in `language`: that language, or none for Mixed.
    public static func asked(_ language: String) -> String? { language == mixed ? nil : language }
}

public struct ModelPackage: Codable, Sendable, Identifiable {
    public let format: Int
    public let name: String
    public let base: String
    public let runtime: String
    public let files: [File]
    public let trained_on: [String]
    public let heldout_wer: Double?
    public let created_at: String
    public var id: String { name }
    public struct File: Codable, Sendable {
        public let path: String
        public let bytes: Int64
        public let sha256: String
    }
}

public enum ModelFiles {
    public static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        // FileHandle's Foundation buffers can otherwise remain autoreleased
        // until the caller returns, retaining gigabytes while checking weights.
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { return false }
            hash.update(data: chunk)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func child(_ path: String, in root: URL) throws -> URL {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains(".."), !path.contains("\\") else { throw FennecError("A model file path is unsafe.") }
        var child = root
        for part in path.split(separator: "/") {
            child.appendPathComponent(String(part))
            let values = try? child.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values?.isSymbolicLink != true else { throw FennecError("Model packages cannot contain symbolic links.") }
        }
        return child
    }
    public static func validate(_ packageURL: URL, catalog: [Model], existingNames: [String]) throws -> ModelPackage {
        let manifestURL = try child("manifest.json", in: packageURL)
        let manifest = try JSONDecoder().decode(ModelPackage.self, from: Data(contentsOf: manifestURL))
        guard manifest.format == 1 else { throw FennecError("Unsupported model package format.") }
        guard !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !(existingNames + catalog.map(\.name)).contains(where: { $0.caseInsensitiveCompare(manifest.name) == .orderedSame }) else { throw FennecError("A model with this name already exists, or the name is empty.") }
        guard let base = catalog.first(where: { $0.id == manifest.base }), base.runtime == manifest.runtime,
              [.whisper, .sherpa, .transcribe].contains(Model.Runtime(rawValue: manifest.runtime)) else { throw FennecError("The model’s base or runtime is not supported.") }
        guard !manifest.files.isEmpty, Set(manifest.files.map(\.path)).count == manifest.files.count,
              !manifest.files.contains(where: { $0.path == "manifest.json" }) else { throw FennecError("The package has no files or duplicate file paths.") }
        for file in manifest.files {
            let url = try child(file.path, in: packageURL)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .fileResourceIdentifierKey])
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard values.isRegularFile == true, (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                  Int64(values.fileSize ?? -1) == file.bytes, file.bytes > 0,
                  file.sha256.count == 64, try digest(url) == file.sha256.lowercased() else { throw FennecError("Size or SHA256 mismatch: \(file.path).") }
        }
        let names = manifest.files.map { URL(fileURLWithPath: $0.path).lastPathComponent }
        guard !base.requiredFiles.isEmpty, base.requiredFiles.allSatisfy(names.contains) else { throw FennecError("The package is missing files required by \(manifest.runtime).") }
        return manifest
    }
    /// `move`: the source is Fennec's own download, so its files are moved in rather than copied.
    public static func importPackage(_ source: URL, root: URL, catalog: [Model], existingNames: [String], move: Bool = false) throws -> (ModelPackage, URL) {
        let manifest = try validate(source, catalog: catalog, existingNames: existingNames)
        let destination = root.appendingPathComponent("imported-\(UUID().uuidString).fennecmodel")
        let stage = root.appendingPathComponent(".import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        for file in manifest.files {
            let target = try child(file.path, in: stage)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if move { try FileManager.default.moveItem(at: child(file.path, in: source), to: target) }
            else { try FileManager.default.copyItem(at: child(file.path, in: source), to: target) }
        }
        try JSONEncoder().encode(manifest).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        _ = try validate(stage, catalog: catalog, existingNames: existingNames)
        try FileManager.default.moveItem(at: stage, to: destination)
        return (manifest, destination)
    }
}

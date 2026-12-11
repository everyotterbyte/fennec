import Combine
import FennecKit
import Foundation

@MainActor
final class Models: ObservableObject {
    @Published var catalog: [Model]
    @Published var states: [String: String] = [:]
    @Published var progress: [String: Double] = [:]
    @Published var enabled: Set<String>
    /// Each other language's cloud models, and each mix's (`Models.mix`), as their tunes chose them (spec › Languages).
    @Published private(set) var chosen: [String: [String]]
    @Published var packages: [(ModelPackage, URL)] = []
    @Published var notice = ""
    /// The OpenRouter IDs of the cloud speech models: what a key must reach.
    var cloudSpeech: [String] { catalog.filter(\.isCloud).compactMap(\.model) }
    @Published var importing = false
    @Published private(set) var availableDisk: Int64?
    @Published private(set) var appleInstalled = false
    let local = LocalModels()
    let queue = LocalQueue()
    let apple = AppleTranscriber()
    let root: URL
    /// Import a trained model… added one (Dictation compares it on its held-out dictations).
    var imported: () -> Void = {}
    private var downloads: [String: Task<Void, Never>] = [:]
    private var preparing = Set<String>()
    private var enableWhenReady = Set<String>()
    private var builtins: [Model]
    private let defaults: UserDefaults
    /// The bundled catalog, or the tests' own entries, checked.
    static func bundled(_ supplied: [Model]? = nil) throws -> [Model] {
        guard let url = Bundle.module.url(forResource: "models", withExtension: "json") else { throw FennecError("The model catalog is missing.") }
        let entries = try supplied ?? JSONDecoder().decode([Model].self, from: Data(contentsOf: url))
        guard !entries.isEmpty, Set(entries.map(\.id)).count == entries.count else { throw FennecError("The model catalog is invalid.") }
        return entries
    }
    init(root: URL, entries supplied: [Model]? = nil, defaults: UserDefaults = .standard, prepareAtLaunch: Bool = true) throws {
        let entries = try Self.bundled(supplied)
        builtins = entries; catalog = entries; self.defaults = defaults; self.root = root.appendingPathComponent("models")
        enabled = Set(defaults.stringArray(forKey: DefaultsKey.enabledModels) ?? [])
        chosen = defaults.dictionary(forKey: DefaultsKey.languageModels) as? [String: [String]] ?? [:]
        let previous = enabled
        for (old, current) in ["assemblyai:universal-3-5-pro": "openrouter:assemblyai/universal-3-5-pro", "mistral:voxtral-small": "openrouter:mistralai/voxtral-small-24b-2507-stt", "elevenlabs:scribe-v2": "openrouter:elevenlabs/scribe-v2"] where entries.contains(where: { $0.id == current }) {
            if enabled.remove(old) != nil { enabled.insert(current) }
        }
        if enabled != previous {
            defaults.set(Array(enabled).sorted(), forKey: DefaultsKey.enabledModels)
        }
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        refreshDisk()
        try loadPackages()
        refreshKeys()
        for model in catalog where model.isLocal {
            states[model.id] = model.engine == .apple ? "Not loaded" : directory(model) == nil ? "Not downloaded" : "Downloaded"
            if prepareAtLaunch && enabled.contains(model.id) { prepare(model) }
        }
        if prepareAtLaunch { Task { appleInstalled = await apple.assetsInstalled() } }
    }
    var active: [Model] { catalog.filter { enabled.contains($0.id) } }
    /// A language's models (spec › Languages): the local ones and the speaker's own in use, and its cloud models: English's
    /// in use, another's as its tune last set them that are still in the catalog, or English's until then or when none is
    /// left. Mixed's are its mix's, while the `speaker`'s languages are still that mix, or else every one of theirs.
    func active(_ language: String, speaker: [String]) -> [Model] {
        let key = language == Language.mixed ? Self.mix(speaker) : language
        let cloud = Set(chosen[key] ?? []).intersection(catalog.filter(\.isCloud).map(\.id))
        if language == Language.mixed, cloud.isEmpty {
            let ids = Set(speaker.flatMap { active($0, speaker: speaker).map(\.id) })
            return catalog.filter { ids.contains($0.id) }
        }
        guard !cloud.isEmpty else { return active }
        return catalog.filter { $0.isCloud ? cloud.contains($0.id) : enabled.contains($0.id) }
    }
    var ready: [Model] { active.filter { states[$0.id] == "Ready" } }
    var memory: Int64 { active.filter { $0.isLocal }.reduce(0) { $0 + ($1.memory ?? 0) } }
    /// The speaker's own models' packages, by catalog ID.
    var own: [String: ModelPackage] { Dictionary(packages.map { ("imported:" + $0.1.lastPathComponent, $0.0) }) { $1 } }
    var visibleCatalog: [Model] { catalog.filter { !$0.isLocal || ["NVIDIA", "Cohere", "OpenAI", "Hugging Face"].contains($0.labName) } }
    func installed(_ model: Model) -> Bool {
        model.isLocal && (model.engine == .apple ? appleInstalled || isReady(model) : directory(model) != nil)
    }
    func refreshDisk() {
        availableDisk = (try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            ?? ((try? FileManager.default.attributesOfFileSystem(forPath: root.path)[.systemFreeSize]) as? NSNumber)?.int64Value
    }
    func limitations(_ model: Model) -> [String] {
        #if arch(arm64)
        let appleSilicon = true
        #else
        let appleSilicon = false
        #endif
        return model.limitations(memory: Int64(ProcessInfo.processInfo.physicalMemory), disk: availableDisk, installed: installed(model), appleSilicon: appleSilicon)
    }
    func parameters(_ model: Model) throws -> String {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as! [String: Any]
        object["locale"] = "en-US"
        if let package = packages.first(where: { "imported:" + $0.1.lastPathComponent == model.id }) {
            object["package"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(package.0))
        }
        return String(data: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)!
    }
    func isReady(_ model: Model) -> Bool { states[model.id] == "Ready" }
    func refreshKeys() {
        for provider in Set(catalog.filter { $0.isCloud }.compactMap(\.provider)) {
            let state: String
            do { state = try Keys.get(provider) == nil ? "Needs key" : "Ready" }
            catch { state = error.localizedDescription }
            for model in catalog where model.provider == provider && model.isCloud { states[model.id] = state }
        }
    }
    /// Turns on exactly the `selected` cloud models; local and fine-tuned choices are unchanged. Returns the names of
    /// selected models that could not come on, because a working key is missing.
    @discardableResult func useCloud(_ selected: Set<String>) -> [String] {
        for model in catalog where model.isCloud && selected.contains(model.id) != enabled.contains(model.id) { setEnabled(model, selected.contains(model.id)) }
        return catalog.filter { selected.contains($0.id) && !enabled.contains($0.id) }.map(\.name)
    }
    /// Where a mix's cloud models are kept: by its languages.
    static func mix(_ languages: [String]) -> String { Language.mixed + ":" + languages.joined(separator: "+") }
    /// Use these models for Bulgarian, or when mixing (`language` is `Models.mix`): exactly the `selected` cloud models are
    /// its own; English's and the rest never change.
    func useCloud(_ selected: Set<String>, for language: String) {
        chosen[language] = catalog.filter { $0.isCloud && selected.contains($0.id) }.map(\.id)
        defaults.set(chosen, forKey: DefaultsKey.languageModels)
    }
    func setEnabled(_ model: Model, _ on: Bool) {
        if on {
            refreshDisk()
            guard limitations(model).isEmpty else { notice = limitations(model).joined(separator: " "); return }
            guard isReady(model) else {
                if model.isCloud { Navigate.show(.keys) }
                else if model.engine == .apple { prepare(model, enable: true) }
                else if directory(model) == nil { download(model) }
                else { prepare(model, enable: true) }
                return
            }
            enabled.insert(model.id)
        } else { enableWhenReady.remove(model.id); enabled.remove(model.id); if model.engine != .apple, model.isLocal { states[model.id] = "Downloaded" }; Task { await local.unload(model.id) } }
        saveEnabled()
    }
    private func saveEnabled() { defaults.set(Array(enabled), forKey: DefaultsKey.enabledModels) }
    func directory(_ model: Model) -> URL? {
        if let package = packages.first(where: { "imported:" + $0.1.lastPathComponent == model.id }) { return package.1 }
        let directory = root.appendingPathComponent(model.id.replacingOccurrences(of: ":", with: "-"))
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent(".verified").path) ? directory : nil
    }
    func prepare(_ model: Model, enable: Bool = false) {
        guard limitations(model).isEmpty else { states[model.id] = limitations(model).joined(separator: " "); return }
        if enable { enableWhenReady.insert(model.id) }
        guard !preparing.contains(model.id) else { return }
        preparing.insert(model.id); states[model.id] = "Loading…"
        Task {
            do {
                if model.engine == .apple { try await apple.prepare(); appleInstalled = true }
                else if let path = directory(model) { try await local.prepare(model, directory: path) }
                else { throw FennecError("Not downloaded") }
                states[model.id] = "Ready"
                if enableWhenReady.remove(model.id) != nil { enabled.insert(model.id); saveEnabled() }
                if !enabled.contains(model.id) { await local.unload(model.id); if model.engine != .apple { states[model.id] = "Downloaded" } }
            } catch { enableWhenReady.remove(model.id); states[model.id] = error.localizedDescription }
            preparing.remove(model.id)
        }
    }
    func download(_ model: Model) {
        guard downloads[model.id] == nil else { return }
        refreshDisk()
        guard limitations(model).isEmpty else { notice = limitations(model).joined(separator: " "); return }
        states[model.id] = "Downloading…"; progress[model.id] = 0
        downloads[model.id] = Task {
            do {
                _ = try await ModelInstaller.install(model, root: root) { fraction in Task { @MainActor in self.progress[model.id] = fraction } }
                refreshDisk()
                prepare(model, enable: true)
            } catch is CancellationError { states[model.id] = "Not downloaded" }
            catch let error as URLError where error.code == .cancelled { states[model.id] = "Not downloaded" }
            catch { states[model.id] = error.localizedDescription }
            downloads[model.id] = nil; progress[model.id] = nil; refreshDisk()
        }
    }
    func cancelDownload(_ model: Model) { downloads[model.id]?.cancel() }
    /// `removed` runs once its files are gone.
    func remove(_ model: Model, removed: @escaping () -> Void = {}) {
        guard let directory = directory(model) else { return }
        enableWhenReady.remove(model.id); enabled.remove(model.id); saveEnabled()
        Task {
            await local.unload(model.id)
            do {
                try FileManager.default.removeItem(at: directory)
                removed()
                refreshDisk()
                if model.isOwn { try loadPackages() } else { states[model.id] = "Not downloaded" }
            } catch { notice = error.localizedDescription }
        }
    }
    /// Import a trained model…: the package chosen, checked and copied in, with what happened in `notice`.
    func importPackage(_ source: URL) {
        Task {
            do { _ = try await add(source); notice = "Model imported. Enable it in Models to load it."; imported() }
            catch { notice = error.localizedDescription }
        }
    }
    /// Checks a package and adds it (moving its files in when `move`, as for a download), one at a time; returns the
    /// speaker's new model.
    func add(_ source: URL, move: Bool = false) async throws -> Model {
        guard !importing else { throw FennecError("Another model is being imported. Try again when it’s done.") }
        importing = true
        defer { importing = false }
        let names = packages.map { $0.0.name }, root = root, catalog = builtins
        let (_, folder) = try await Task.detached { try ModelFiles.importPackage(source, root: root, catalog: catalog, existingNames: names, move: move) }.value
        try loadPackages()
        guard let model = self.catalog.first(where: { $0.id == "imported:" + folder.lastPathComponent }) else { throw FennecError("The model was imported but couldn’t be loaded.") }
        return model
    }
    private func loadPackages() throws {
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]).filter { $0.pathExtension == "fennecmodel" }
        var loaded: [(ModelPackage, URL)] = []
        for directory in directories {
            do {
                guard (try directory.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw FennecError("An imported model is an unsafe symbolic link.") }
                let manifest = try JSONDecoder().decode(ModelPackage.self, from: Data(contentsOf: ModelFiles.child("manifest.json", in: directory)))
                guard manifest.format == 1, builtins.contains(where: { $0.id == manifest.base && $0.runtime == manifest.runtime }) else { throw FennecError("An imported model has an unsupported manifest.") }
                loaded.append((manifest, directory))
            } catch { notice = "Could not load \(directory.lastPathComponent): \(error.localizedDescription) Its files are kept in the models folder." }
        }
        packages = loaded; catalog = builtins
        for (manifest, directory) in loaded {
            var model = builtins.first { $0.id == manifest.base }!
            // The speaker's own models are trained on English only, whatever their base hears.
            model.id = "imported:" + directory.lastPathComponent; model.name = manifest.name; model.download = nil; model.languages = nil; model.withoutLanguage = nil
            catalog.append(model); states[model.id] = states[model.id] ?? "Downloaded"
        }
    }
}

/// One model on this Mac at a time; a dictation (`live`) goes ahead of background work waiting, never of one running.
actor LocalQueue {
    private var occupied = false
    private var live: [CheckedContinuation<Void, Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private func acquire(live first: Bool) async {
        if occupied { await withCheckedContinuation { if first { live.append($0) } else { waiters.append($0) } } }
        occupied = true
    }
    private func release() {
        if !live.isEmpty { live.removeFirst().resume() } else if !waiters.isEmpty { waiters.removeFirst().resume() } else { occupied = false }
    }
    func transcribe(_ model: Model, audio: URL, language: String?, apple: AppleTranscriber, local: LocalModels, live first: Bool = false) async throws -> Inference {
        await acquire(live: first); defer { release() }
        if model.engine == .apple { let result = try await apple.transcribe(audio); return Inference(text: result.text, latency: result.latency) }
        return try await local.transcribe(model, audio: audio, language: language)
    }
}

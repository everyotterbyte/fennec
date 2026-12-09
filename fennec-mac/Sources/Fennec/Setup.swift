import AppKit
import Combine
import FennecKit

/// First-launch Setup (Design 2.0): the explainer, Key, Voice test, Your model and Done, in one window.
/// It opens where it was left; closing finishes later.
@MainActor
final class Setup: ObservableObject {
    enum Step: Int, CaseIterable { case explainer, key, voiceTest, yourModel, done }
    /// The step bar's steps; the explainer has none and Done shows them all ticked.
    static let steps = ["Key", "Voice test", "Your model"]

    @Published var step: Step { didSet { defaults.set(step.rawValue, forKey: DefaultsKey.setupStep) } }
    /// The key as typed or pasted. It is kept in the Keychain once OpenRouter accepts it, never anywhere else.
    @Published var key = "" { didSet { if key != oldValue { checkKey() } } }
    /// Nil while the field is empty.
    @Published var keyStatus: OpenRouterKey.Status?
    @Published var checking = false
    /// Your model: record training speech now instead of just dictating.
    @Published var recordTraining = false
    /// Your model shows Record training speech.
    @Published var recording = false
    /// The voice test's introduction shows Pick your models, and its ticks, a draft until Use these models.
    @Published var picking = false
    @Published var picked = Set<String>()
    /// Picked models that couldn't come on.
    @Published var pickMessage = ""
    let dictation: Dictation
    var onFinish: (() -> Void)?
    private let defaults: UserDefaults
    private let writeKey: (String, String) throws -> Void
    private let check: (String, Set<String>) async -> OpenRouterKey.Check
    private var checkTask: Task<Void, Never>?
    /// How long typing pauses before the key is checked.
    var debounce = Duration.milliseconds(400)

    init(dictation: Dictation, defaults: UserDefaults = .standard,
         writeKey: @escaping (String, String) throws -> Void = { try Keys.set($0, value: $1) },
         check: @escaping (String, Set<String>) async -> OpenRouterKey.Check = { await OpenRouterKey.check($0, speech: $1) }) {
        self.dictation = dictation; self.defaults = defaults; self.writeKey = writeKey; self.check = check
        step = Step(rawValue: defaults.integer(forKey: DefaultsKey.setupStep)) ?? .explainer
        key = ((try? dictation.readKey("openrouter")) ?? nil) ?? ""
        // Without a key the later steps can't run, so Setup goes back to Key.
        if key.isEmpty && step.rawValue > Step.key.rawValue { step = .key }
        if !key.isEmpty { checkKey() }
    }

    // MARK: Key

    /// Only the field's current value, once its check is complete, can move Setup on.
    var keyWorks: Bool { if !checking, case .works = keyStatus { return true }; return false }
    /// No credit, no Luna or Haiku, no speech models and offline can change without a new key.
    var canCheckAgain: Bool { !checking && [.noCredit, .noCombiner, .noSpeech, .offline].contains(keyStatus) }
    /// Checks the key with OpenRouter; a newer check replaces an older one, and the old answer is gone at once.
    func checkKey() {
        checkTask?.cancel()
        keyStatus = nil
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { checking = false; return }
        checking = true
        let speech = Set(dictation.models.cloudSpeech)
        checkTask = Task {
            // Typing a key letter by letter sends one check, not one per letter.
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            let result = await check(value, speech)
            guard !Task.isCancelled else { return }
            checking = false; keyStatus = result.status
            guard result.status != .rejected, result.status != .offline else { return }
            defaults.set(result.models.sorted(), forKey: DefaultsKey.openRouterKeyModels)
            do { try writeKey("openrouter", value) } catch { keyStatus = .offline; dictation.message = error.localizedDescription; return }
            dictation.models.refreshKeys(); dictation.keyChecked(result.status)
            if case .works = result.status { chooseCombining(result.models) }
        }
    }
    /// Keeps a combining choice the key can use (or Consensus), otherwise Luna if the key allows it, else Haiku.
    private func chooseCombining(_ allowed: Set<String>) {
        let current = defaults.string(forKey: DefaultsKey.combining) ?? "openai"
        guard let model = Combiner.models.first(where: { $0.id == current }), !allowed.contains(model.slug) else { return }
        defaults.set(allowed.contains(Combiner.models[0].slug) ? "openai" : "anthropic", forKey: DefaultsKey.combining)
    }
    /// The cloud speech models the key can use; all of them before its first check.
    var speechModels: [Model] { Self.speechModels(dictation.models.catalog, defaults: defaults) }
    static func speechModels(_ catalog: [Model], defaults: UserDefaults = .standard) -> [Model] {
        let allowed = Set(defaults.stringArray(forKey: DefaultsKey.openRouterKeyModels) ?? [])
        return catalog.filter { $0.isCloud && (allowed.isEmpty || allowed.contains($0.model ?? "")) }
    }
    /// The voice test's estimate: the duration prices of those models for 20 phrases of 5 to 10 seconds after pauses are cut.
    var voiceTestCost: (low: Double, high: Double, tokenPriced: [String]) { Self.voiceTestCost(speechModels) }
    static func voiceTestCost(_ models: [Model]) -> (low: Double, high: Double, tokenPriced: [String]) {
        let perMinute = models.reduce(0) { $0 + ($1.pricePerMinute ?? 0) }
        return (perMinute * 20 * 5 / 60, perMinute * 20 * 10 / 60, models.filter { $0.pricePerMinute == nil }.map(\.name))
    }

    // MARK: Steps

    func back() { if let previous = Step(rawValue: step.rawValue - 1) { step = previous } }
    /// Your model's default button: Record training speech opens on Setup's step bar, or Setup goes on to Done.
    /// Pick your models' Use these models: they come on without comparing, and Setup goes on to Your model.
    func usePicked() {
        let off = dictation.models.useCloud(picked)
        pickMessage = off.isEmpty ? "" : "Not turned on, because a working key is missing: \(ListFormatter.localizedString(byJoining: off))."
        if off.isEmpty { picking = false; step = .yourModel }
    }
    func chooseModel() { if recordTraining { recording = true } else { step = .done } }
    /// Finish: Setup is finished, and Run setup again starts at the explainer.
    func finish() {
        defaults.set(true, forKey: DefaultsKey.onboardingCompleted); step = .explainer
        onFinish?()
    }
}

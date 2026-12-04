import AppKit
import AVFoundation
import FennecKit

/// Report a Problem… and Suggest an Idea… (spec › Menu bar): GitHub's issue form in the browser, with the Mac app chosen
/// and, for a problem, the diagnostics filled in. The diagnostics are technical facts only: never a key, a dictation's
/// text or audio, a name, an address or a path.
@MainActor enum Feedback {
    enum Form: String { case problem, idea }

    static func open(_ form: Form, dictation: Dictation, serverConnected: Bool) {
        NSWorkspace.shared.open(url(form, diagnostics: form == .problem ? diagnostics(dictation, serverConnected: serverConnected) : nil))
    }

    /// The new-issue link; the form's field IDs are in `.github/ISSUE_TEMPLATE/`.
    static func url(_ form: Form, diagnostics: String?) -> URL {
        var parts = URLComponents(string: "https://github.com/everyotterbyte/fennec/issues/new")!
        parts.queryItems = [URLQueryItem(name: "template", value: "\(form.rawValue).yml"), URLQueryItem(name: "part", value: "Mac app")]
            + (diagnostics.map { [URLQueryItem(name: "diagnostics", value: $0)] } ?? [])
        // URLComponents leaves "+" as is, and GitHub reads it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    static func diagnostics(_ dictation: Dictation, serverConnected: Bool, defaults: UserDefaults = .standard,
                            microphone: AVAuthorizationStatus = Recorder.access, pasting: Bool = AXIsProcessTrusted()) -> String {
        let info = Bundle.main.infoDictionary ?? [:], models = dictation.models
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "development") (\(info["CFBundleVersion"] as? String ?? "–"))"
        let memory = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        let combining = Combiner.models.first { $0.id == defaults.string(forKey: DefaultsKey.combining) ?? "openai" }?.name ?? "Consensus"
        let keys = [("openrouter", "OpenRouter"), ("openai", "OpenAI"), ("anthropic", "Anthropic")]
            .filter { ((try? dictation.readKey($0.0)) ?? nil) != nil }.map(\.1)
        // The speaker's own models are only counted: a package's name is whatever they called it.
        let own = models.active.count(where: \.isOwn)
        let speech = models.active.filter { !$0.isOwn }.map(\.name).sorted() + (own > 0 ? ["\(own) of your own"] : [])
        let problems = Need.all(dictation, microphone: microphone).map(\.line)
        let takes = ((try? dictation.store.testSets()) ?? []).filter { $0.id != TestSet.dictationsID }.reduce(0) { $0 + $1.count }
        func yes(_ value: Bool) -> String { value ? "yes" : "no" }
        return """
        Fennec \(version)
        macOS \(ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: ""))
        \(chip), \(memory) GB
        Speech models: \(speech.joined(separator: ", ").ifEmpty("none"))
        Combining: \(combining)
        Setup finished: \(yes(Need.setupFinished))
        Microphone allowed: \(yes(microphone == .authorized))
        Pasting allowed: \(yes(pasting))
        Keys: \(keys.joined(separator: ", ").ifEmpty("none"))
        Fennec server connected: \(yes(serverConnected))
        Problems: \(problems.joined(separator: "; ").ifEmpty("none"))
        Dictations: \(dictation.history.count { $0.isApproved && !$0.isTrainingSpeech }), training speech: \(dictation.history.count { $0.isApproved && $0.isTrainingSpeech }), voice test takes: \(takes), your models: \(models.catalog.count(where: \.isOwn))
        """
    }

    private static var chip: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var name = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
        return String(cString: name).ifEmpty("Unknown chip")
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

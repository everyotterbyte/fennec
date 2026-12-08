import Foundation

public struct Inference: Sendable {
    public let text: String
    public let latency: Double
    public let cost: Double
    public let raw: String?
    public init(text: String, latency: Double, cost: Double = 0, raw: String? = nil) { self.text = text; self.latency = latency; self.cost = cost; self.raw = raw }
}

private final class ProviderRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // API credentials must never follow a redirect to another host or HTTP.
        completionHandler(request.url?.scheme == "https" && request.url?.host == task.originalRequest?.url?.host ? request : nil)
    }
}

/// A provider's refusal, so the panel can tell a rejected key (401, 403) and no credit (402) from other failures.
public struct ProviderStatus: LocalizedError {
    public let code: Int
    public var errorDescription: String? { "The provider returned HTTP \(code). Check the key, quota and model availability." }
}

public struct HTTP: Sendable {
    private static let providerSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        #if DEBUG
        if Cassette.folder != nil { configuration.protocolClasses = [Cassette.self] }
        #endif
        return URLSession(configuration: configuration, delegate: ProviderRedirects(), delegateQueue: nil)
    }()
    public let session: URLSession
    private let timeout: TimeInterval
    public init(session: URLSession? = nil, timeout: TimeInterval = 300) { self.session = session ?? Self.providerSession; self.timeout = timeout }
    public func send(_ request: URLRequest) async throws -> Data {
        for attempt in 0...2 {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { throw FennecError("The provider returned an invalid response.") }
                if (200..<300).contains(response.statusCode) { return data }
                if response.statusCode == 429 || response.statusCode >= 500, attempt < 2 {
                    let hint = response.value(forHTTPHeaderField: "Retry-After")
                    let seconds = hint.flatMap(Double.init) ?? hint.flatMap { value -> Double? in
                        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                        return formatter.date(from: value)?.timeIntervalSinceNow
                    } ?? pow(2, Double(attempt))
                    guard !seconds.isFinite || seconds <= 90 else {
                        throw FennecError("The provider asked to retry after more than 90 seconds. Retry later or check the provider’s quota.")
                    }
                    try await Task.sleep(for: .seconds(seconds.isFinite ? max(0.1, seconds) : pow(2, Double(attempt))))
                    continue
                }
                // Never include response bodies: providers sometimes echo request data.
                throw ProviderStatus(code: response.statusCode)
            } catch let error as URLError where attempt < 2 && error.code != .cancelled {
                try await Task.sleep(for: .seconds(pow(2, Double(attempt))))
            }
        }
        throw FennecError("The provider could not be reached after three attempts.")
    }
    public func json(_ url: String, method: String = "POST", headers: [String: String], body: [String: Any]? = nil) async throws -> (Data, [String: Any]) {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method; request.timeoutInterval = timeout
        request.allHTTPHeaderFields = headers
        if let body { request.setValue("application/json", forHTTPHeaderField: "Content-Type"); request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let data = try await send(request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FennecError("The provider returned invalid JSON.") }
        return (data, json)
    }
}

public enum CloudSpeech {
    /// `language`: the ISO 639-1 code it is asked in, or nil to send none (spec › Languages).
    public static func transcribe(_ model: Model, audio: URL, language: String? = Language.english, key: String, duration: Double, http: HTTP = HTTP()) async throws -> Inference {
        guard model.provider == "openrouter", let slug = model.model, !slug.isEmpty else { throw FennecError("Cloud transcription requires an OpenRouter model.") }
        let started = Date(), bytes = try Data(contentsOf: audio, options: .mappedIfSafe)
        var body: [String: Any] = ["model": slug, "input_audio": ["data": bytes.base64EncodedString(), "format": "wav"]]
        if let language { body["language"] = language }
        let (raw, json) = try await http.json("https://openrouter.ai/api/v1/audio/transcriptions", headers: ["Authorization": "Bearer \(key)"], body: body)
        guard let text = json["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FennecError("OpenRouter returned no transcript.") }
        let usage = json["usage"] as? [String: Any] ?? [:]
        let cost = usage["cost"] as? Double ?? model.pricePerMinute.map { $0 * duration / 60 }
            ?? (usage["input_tokens"] as? Double ?? 0) * (model.inputTokenPrice ?? 0) + (usage["output_tokens"] as? Double ?? 0) * (model.outputTokenPrice ?? 0)
        return Inference(text: text.trimmingCharacters(in: .whitespacesAndNewlines), latency: Date().timeIntervalSince(started), cost: cost, raw: String(data: raw, encoding: .utf8))
    }
}

public enum KeyCheck {
    /// The provider refused the key itself, as opposed to a network or service problem.
    public struct Rejected: LocalizedError { public let errorDescription: String? }
    public static let names = ["openrouter": "OpenRouter", "openai": "OpenAI", "anthropic": "Anthropic"]
    /// A free, read-only request that shows whether the provider accepts the key.
    public static func verify(_ provider: String, key: String, http: HTTP = HTTP()) async throws {
        guard let name = names[provider] else { throw FennecError("Unknown provider.") }
        var request = URLRequest(url: URL(string: ["openrouter": "https://openrouter.ai/api/v1/key", "openai": "https://api.openai.com/v1/models", "anthropic": "https://api.anthropic.com/v1/models"][provider]!)!)
        request.timeoutInterval = 20
        if provider == "anthropic" { request.allHTTPHeaderFields = ["x-api-key": key, "anthropic-version": "2026-10-21"] }
        else { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let response: URLResponse
        do { (_, response) = try await http.session.data(for: request) }
        catch { throw FennecError("Couldn’t reach \(name). Check your internet connection and try again.") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Rejected(errorDescription: "\(name) didn’t accept this key. Check that you copied all of it.") }
        if status == 403 { throw FennecError("\(name) recognized the key, but it isn’t allowed to list models. Requests may still work.") }
        guard (200..<300).contains(status) else { throw FennecError("\(name) couldn’t check the key right now (HTTP \(status)). Try again shortly.") }
    }
}

/// Setup's key check: two free, read-only OpenRouter requests. `GET /api/v1/key` says whether the key
/// is accepted and how much of its limit is left; `GET /api/v1/models/user` lists the models this key may
/// use after the account's provider preferences, privacy settings and guardrails. No body is ever shown.
public enum OpenRouterKey {
    /// `works` carries what the key itself may still spend (its own limit, or the budget that blocks it first), or nil when
    /// neither applies; it is never the account's balance, which a normal key can't read.
    public enum Status: Sendable, Equatable { case works(left: Double?), rejected, noCombiner, noSpeech, noCredit, offline }
    public struct Check: Sendable, Equatable {
        public let status: Status
        /// The OpenRouter model IDs the key can use, for leaving the others out of the voice test.
        public let models: Set<String>
        public init(status: Status, models: Set<String> = []) { self.status = status; self.models = models }
    }
    /// The combining models, as OpenRouter names them.
    public static let combiners = Set(Combiner.models.map(\.slug))
    /// The illustrated guide to getting a key, on GitHub.
    public static let guide = URL(string: "https://github.com/everyotterbyte/fennec/blob/main/fennec-mac/docs/openrouter-key.md")!

    /// A prompt the user hands to an AI agent that can use their browser, to set up the key with them.
    /// `speech`: the OpenRouter IDs of the speech models Fennec supports.
    public static func agentPrompt(speech: [String]) -> String {
        """
        Help me get an OpenRouter API key for Fennec, a Mac dictation app. Fennec sends my recorded speech to \
        several speech-to-text models on OpenRouter and combines what they hear with a small language model.

        Walk me through it in my browser, one step at a time. Keep it quick: only these four steps are needed.
        1. Sign in to https://openrouter.ai, or help me create an account.
        2. At https://openrouter.ai/settings/credits, check that the account has credit. If it has some, go on. \
        If it has none, show me "Add credits" and wait while I add a little ($5 to $10 is plenty to start). \
        Never pay, enter card details, change payment methods or turn on Auto Top-Up yourself: billing is mine.
        3. At https://openrouter.ai/settings/keys, click "New key": name it "Fennec", set Expiration to \
        "No expiration" and Credit limit to "No limit". Stop there, before "Create": the next dialog shows the \
        key, and you must never see it.
        4. Hand over to me: I click "Create", copy the key, paste it into Fennec's Setup and close the dialog. \
        Wait until I say I'm done. Never look at, show, save or send the key.

        Once the key works, offer me two optional extras, and do each only if I say yes:
        - A spend limit: edit the Fennec key on the keys page and give it a credit limit, for example $10.
        - Only Fennec's models: a "Model & provider access" guardrail, assigned to the key, with Restriction \
        Mode "Only Allow..." and these Allowed Models only: the combining models \
        \(Combiner.models.map(\.slug).joined(separator: " and ")) and these speech-to-text models, all of them, so \
        Fennec's voice test can find the ones that hear me best: \(speech.joined(separator: ", "))

        If something on the site doesn't match these steps, look at what's there and work out the equivalent. \
        Fennec's own guide, with screenshots: \(guide.absoluteString)
        """
    }

    /// `speech`: the OpenRouter IDs of the speech models Fennec supports; the key must be able to use one of them.
    public static func check(_ key: String, speech: Set<String>, http: HTTP = HTTP()) async -> Check {
        func get(_ url: String) async -> (Int, [String: Any])? {
            var request = URLRequest(url: URL(string: url)!)
            request.timeoutInterval = 20
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            guard let (data, response) = try? await http.session.data(for: request) else { return nil }
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
        }
        guard let (status, json) = await get("https://openrouter.ai/api/v1/key") else { return Check(status: .offline) }
        if status == 401 || status == 403 { return Check(status: .rejected) }
        guard status == 200, let info = json["data"] as? [String: Any] else { return Check(status: .offline) }
        // Every output modality, so the speech models (output "transcription") are listed too.
        guard let (listStatus, list) = await get("https://openrouter.ai/api/v1/models/user?output_modalities=all") else { return Check(status: .offline) }
        if listStatus == 401 { return Check(status: .rejected) }
        guard listStatus == 200, let entries = list["data"] as? [[String: Any]] else { return Check(status: .offline) }
        let models = Set(entries.compactMap { $0["id"] as? String })
        // What the key may still spend: its own limit, and the budget that blocks requests first (zero or less blocks).
        // Neither is the account's balance, so with neither there is no figure to show.
        let left = [info["limit_remaining"] as? Double, (info["effective_budget"] as? [String: Any])?["remaining_usd"] as? Double].compactMap { $0 }.min()
        if let left, left <= 0 { return Check(status: .noCredit, models: models) }
        if models.isDisjoint(with: combiners) { return Check(status: .noCombiner, models: models) }
        if models.isDisjoint(with: speech) { return Check(status: .noSpeech, models: models) }
        return Check(status: .works(left: left), models: models)
    }
}

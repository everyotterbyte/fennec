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
    /// A 402 for OpenRouter's in-flight budget: too much credit set aside for requests still open, not none left.
    public let inFlight: Bool
    public init(code: Int, inFlight: Bool = false) { self.code = code; self.inFlight = inFlight }
    /// A 402 body's `error.metadata.reason` is OpenRouter's in-flight budget; nothing else of the body is read.
    static func inFlight(_ body: Data) -> Bool {
        (((try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any])?["metadata"] as? [String: Any])?["reason"] as? String == "in_flight_budget_exhausted"
    }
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
    private let attempts: Int
    /// `attempts`: 1 for a paid OpenRouter request, whose retries `OpenRouterLimit` owns.
    public init(session: URLSession? = nil, timeout: TimeInterval = 300, attempts: Int = 3) { self.session = session ?? Self.providerSession; self.timeout = timeout; self.attempts = attempts }
    public func send(_ request: URLRequest) async throws -> Data {
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { throw FennecError("The provider returned an invalid response.") }
                if (200..<300).contains(response.statusCode) { return data }
                if response.statusCode == 429 || response.statusCode >= 500, attempt < attempts - 1 {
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
                // Never include response bodies: providers sometimes echo request data. Only a 402's reason is read.
                throw ProviderStatus(code: response.statusCode, inFlight: response.statusCode == 402 && ProviderStatus.inFlight(data))
            } catch let error as URLError where attempt < attempts - 1 && error.code != .cancelled {
                try await Task.sleep(for: .seconds(pow(2, Double(attempt))))
            }
        }
        throw FennecError("The provider could not be reached after \(attempts) attempts.")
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

/// The app's OpenRouter requests that cost money. OpenRouter sets credit aside for each request in flight, up to what is
/// left, and refuses the rest with an in-flight 402; a 429 asks for fewer too. So the requests go through one limit, at
/// most `most` at a time: a dictation's ahead of the rest, a refused one ahead of both. A refusal lowers the limit to the
/// others in flight, once a burst; nothing new starts until they settle, then the refused request goes alone. Only that
/// probe refused again is no credit. Each `cap` answers in a row raise the limit by one again. The limit owns the
/// retries: a 5xx or a lost connection is sent twice more, and Retry-After is never waited for.
public actor OpenRouterLimit {
    public static let most = 6
    private enum Outcome { case answered, refused, none }
    private struct Waiter { let id: UUID; let batch: UUID?; let rank: Int; let go: CheckedContinuation<Bool, any Error> }
    private(set) var cap = most
    private(set) var running = 0
    private var answered = 0, draining = false
    private var waiting: [Waiter] = []
    /// Batches a failure ended: their requests not yet sent never are.
    private var ended = Set<UUID>()
    var waitingCount: Int { waiting.count }
    /// Waits out a request's deadline and the pause before it is sent again. The tests pass their own, so neither is
    /// measured against a busy runner's clock.
    private let sleep: @Sendable (Double) async throws -> Void
    public init(sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) { self.sleep = sleep }

    public struct Sent: Sendable {
        public let result: Result<Inference, any Error>
        /// When its request first started, and the seconds it was out, never the wait for a place.
        public let started: Date?
        public let seconds: Double
    }
    /// One request through the limit, nil when `wanted`, asked as it is about to go, says no. `deadline`: the seconds it
    /// may be out, over every attempt. A failure that `Fanout.trouble` names ends `batch`.
    public nonisolated func send(live: Bool, deadline: Double? = nil, batch: UUID? = nil, wanted: @escaping @Sendable () async -> Bool = { true },
                                 _ work: @escaping @Sendable () async throws -> Inference) async -> Sent? {
        var started: Date?, seconds = 0.0, again = false, retries = 0
        while true {
            let probe: Bool
            do { probe = try await start(batch: batch, live: live, again: again) }
            catch { return Sent(result: .failure(error), started: started, seconds: seconds) }
            // Cancelled or ended as the place was handed on: not sent.
            guard await isOn(batch) else { await finish(.none, probe: probe); return Sent(result: .failure(CancellationError()), started: started, seconds: seconds) }
            guard await wanted() else { await finish(.none, probe: probe); return nil }
            let began = Date(), result: Result<Inference, any Error>
            started = started ?? began
            do { result = .success(try await Self.within(deadline.map { $0 - seconds }, of: deadline, sleep, work)) } catch { result = .failure(error) }
            seconds += Date().timeIntervalSince(began)
            let error: (any Error)? = if case .failure(let error) = result { error } else { nil }
            let status = error as? ProviderStatus, refused = status?.inFlight == true || status?.code == 429
            if refused, !probe { await finish(.refused, probe: false); again = true; continue }
            if retries < 2, status.map({ $0.code >= 500 }) ?? ((error as? URLError)?.code == .networkConnectionLost) {
                await finish(.none, probe: probe); retries += 1
                try? await sleep(Double(retries))
                continue
            }
            // The batch ends before the place is handed on, so none of its requests takes it.
            if let error, let batch, Fanout.trouble(error) != nil { await end(batch) }
            await finish(refused ? .refused : error == nil || status != nil ? .answered : .none, probe: probe)
            return Sent(result: result, started: started, seconds: seconds)
        }
    }
    /// A place, true when it goes alone as a probe. Waiting doesn't count as the request's time.
    private func start(batch: UUID?, live: Bool, again: Bool) async throws -> Bool {
        try Task.checkCancellation()
        if let batch, ended.contains(batch) { throw CancellationError() }
        let id = UUID(), rank = again ? 0 : live ? 1 : 2
        // A cancelled task leaves the line; one already let in holds its place and settles like any request.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (go: CheckedContinuation<Bool, any Error>) in
                waiting.insert(Waiter(id: id, batch: batch, rank: rank, go: go), at: waiting.firstIndex { $0.rank > rank } ?? waiting.endIndex)
                wake()
            }
        } onCancel: { Task { await self.leave(id) } }
    }
    private func leave(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).go.resume(throwing: CancellationError())
    }
    private func end(_ batch: UUID) {
        ended.insert(batch)
        for waiter in waiting where waiter.batch == batch { waiter.go.resume(throwing: CancellationError()) }
        waiting.removeAll { $0.batch == batch }
    }
    func forget(_ batch: UUID) { ended.remove(batch) }
    private func isOn(_ batch: UUID?) -> Bool { !Task.isCancelled && !(batch.map(ended.contains) ?? false) }
    private func finish(_ outcome: Outcome, probe: Bool) {
        running -= 1
        switch outcome {
        case .answered:
            if probe { draining = false }
            if !draining { answered += 1 }
            if answered >= cap { cap = min(Self.most, cap + 1); answered = 0 }
        case .refused:
            if !draining { draining = true; cap = max(1, running) }
            answered = 0
        case .none: break
        }
        wake()
    }
    private func wake() {
        if draining {
            if running == 0, !waiting.isEmpty { running += 1; waiting.removeFirst().go.resume(returning: true) }
            return
        }
        while running < cap, !waiting.isEmpty { running += 1; waiting.removeFirst().go.resume(returning: false) }
    }
    /// `work`'s answer, or `TimedOut` (`total`) once `seconds` have passed; the request is cancelled then.
    private static func within(_ seconds: Double?, of total: Double?, _ sleep: @escaping @Sendable (Double) async throws -> Void,
                               _ work: @escaping @Sendable () async throws -> Inference) async throws -> Inference {
        guard let seconds, let total else { return try await work() }
        guard seconds > 0 else { throw TimedOut(seconds: total) }
        return try await withThrowingTaskGroup(of: Inference?.self) { group in
            group.addTask { try await work() }
            group.addTask { try await sleep(seconds); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let first else { throw TimedOut(seconds: total) }
            return first
        }
    }
}

public struct TimedOut: LocalizedError {
    public let seconds: Double
    public var errorDescription: String? { "No answer within \(Int(seconds)) seconds." }
}

/// One take sent to several cloud models as one batch, through the app's `OpenRouterLimit`. Each model's answer comes as
/// it is in; its own failure (no words, a provider error, past its deadline) stays its own. `trouble` is OpenRouter's or
/// the connection's, not a model's: it ends the batch. Nothing more is sent, the requests already out finish, and every
/// model not sent carries that one error.
public enum Fanout {
    public enum Trouble: Sendable { case offline, keyRejected, noCredit }
    public struct Answer: Sendable {
        public let model: Model
        public let result: Result<Inference, any Error>
        public let started: Date?
        public let seconds: Double
    }
    /// Only a missing connection is offline; a dropped one is sent again, and a bad certificate or response is the model's.
    /// A 403 is the model's too: OpenRouter refuses some models for a key, such as by moderation.
    public static func trouble(_ error: any Error) -> Trouble? {
        let offline: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff]
        if let error = error as? URLError { return offline.contains(error.code) ? .offline : nil }
        switch (error as? ProviderStatus)?.code { case 401: return .keyRejected; case 402: return .noCredit; default: return nil }
    }
    /// `live`: a dictation, sent ahead of the rest. `deadline`: the seconds a model's request may be out, retries included;
    /// past it, `TimedOut`. `wanted`, asked as each request is about to go: a model no longer wanted gets no answer.
    public static func run(_ models: [Model], through limit: OpenRouterLimit, live: Bool = false, deadline: Double? = nil,
                           wanted: @escaping @Sendable (Model) async -> Bool = { _ in true },
                           ask: @escaping @Sendable (Model) async throws -> Inference) -> AsyncStream<Answer> {
        AsyncStream { continuation in
            let task = Task {
                let batch = UUID()
                await withTaskGroup(of: Answer?.self) { group in
                    for model in models {
                        group.addTask {
                            await limit.send(live: live, deadline: deadline, batch: batch, wanted: { await wanted(model) }, { try await ask(model) })
                                .map { Answer(model: model, result: $0.result, started: $0.started, seconds: $0.seconds) }
                        }
                    }
                    var ending: (any Error)?, unsent: [Answer] = []
                    for await answer in group {
                        guard let answer else { continue }
                        if case .failure(let error) = answer.result {
                            if error is CancellationError { unsent.append(answer); continue }
                            if ending == nil, trouble(error) != nil { ending = error }
                        }
                        continuation.yield(answer)
                    }
                    // Left in line when the batch ended: that one reason; otherwise cancelled with the batch.
                    for answer in unsent { continuation.yield(ending.map { Answer(model: answer.model, result: .failure($0), started: answer.started, seconds: answer.seconds) } ?? answer) }
                }
                await limit.forget(batch)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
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
    public static let guide = URL(string: "https://github.com/fennec-voice/fennec/blob/main/fennec-mac/docs/openrouter-key.md")!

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

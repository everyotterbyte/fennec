import Foundation
import Testing
@testable import FennecKit

private final class ProviderProtocol: URLProtocol, @unchecked Sendable {
    struct Reply { let status: Int; var headers: [String: String] = [:]; var body: String = "{}" }
    final class State: @unchecked Sendable {
        let lock = NSLock()
        var replies: [Reply] = []
        var requests: [URLRequest] = []
        func reset(_ replies: [Reply]) { lock.lock(); defer { lock.unlock() }; self.replies = replies; requests = [] }
        func next(_ request: URLRequest) -> Reply { lock.lock(); defer { lock.unlock() }; requests.append(request); return replies.isEmpty ? Reply(status: 400) : replies.removeFirst() }
        func all() -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return requests }
    }
    static let state = State()
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.state.next(request)
        // Status 0: the network is down.
        if reply.status == 0 { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func mockHTTP() -> HTTP {
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ProviderProtocol.self]
    return HTTP(session: URLSession(configuration: config))
}

private func body(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open(); defer { stream.close() }
    var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(contentsOf: buffer.prefix(n)) }
    return data
}

private func entry(_ provider: String, _ id: String) throws -> Model {
    try JSONDecoder().decode(Model.self, from: JSONSerialization.data(withJSONObject: ["id": provider, "name": provider, "kind": "cloud", "provider": provider, "model": id, "pricePerMinute": 0.004]))
}

@Suite(.serialized) struct ProviderTests {
    @Test func allCloudModelsUseOpenRouterAndRetainBilledCost() async throws {
        let catalogURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Fennec/Resources/models.json")
        let models = try JSONDecoder().decode([Model].self, from: Data(contentsOf: catalogURL)).filter { $0.kind == "cloud" }
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: audio); defer { try? FileManager.default.removeItem(at: audio) }
        for model in models {
            ProviderProtocol.state.reset([.init(status: 200, body: "{\"text\":\"right\",\"usage\":{\"cost\":0.007}}")])
            let result = try await CloudSpeech.transcribe(model, audio: audio, key: "test-only-key", duration: 60, http: mockHTTP())
            #expect(result.text == "right" && result.cost == 0.007)
            #expect(result.raw?.contains("usage") == true)
            let requests = ProviderProtocol.state.all()
            #expect(requests.count == 1)
            let request = try #require(requests.first)
            #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/audio/transcriptions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only-key")
            let json = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
            #expect(json["model"] as? String == model.model)
            // With English alone, exactly the request before languages (spec › Languages).
            #expect(Set(json.keys) == ["model", "input_audio", "language"] && json["language"] as? String == "en")
            #expect((json["input_audio"] as? [String: String]) == ["format": "wav", "data": "AQID"])
        }
    }
    @Test func aDictationInAnotherLanguageAsksItOrNoneForMixed() async throws {
        let model = try entry("openrouter", "lab/model")
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: audio); defer { try? FileManager.default.removeItem(at: audio) }
        var sent: [[String: Any]] = []
        for language in ["bg", nil] as [String?] {
            ProviderProtocol.state.reset([.init(status: 200, body: "{\"text\":\"zdravei\"}")])
            _ = try await CloudSpeech.transcribe(model, audio: audio, language: language, key: "test-only-key", duration: 1, http: mockHTTP())
            let request = try #require(ProviderProtocol.state.all().first)
            sent.append(try #require(JSONSerialization.jsonObject(with: body(request)) as? [String: Any]))
        }
        #expect(sent[0]["language"] as? String == "bg")
        #expect(Set(sent[1].keys) == ["model", "input_audio"])
    }
    @Test func transcriptionPricesUseTheirActualUnitsAndEmptyRepliesFail() async throws {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: audio); defer { try? FileManager.default.removeItem(at: audio) }
        let model = try entry("openrouter", "microsoft/mai-transcribe-2")
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"text\":\"words\"}")])
        let duration = try await CloudSpeech.transcribe(model, audio: audio, key: "test-only-key", duration: 30, http: mockHTTP())
        #expect(duration.cost == 0.002)
        var tokens = model; tokens.pricePerMinute = nil; tokens.inputTokenPrice = 0.0000025; tokens.outputTokenPrice = 0.00001
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"text\":\"words\",\"usage\":{\"input_tokens\":100,\"output_tokens\":10}}")])
        let tokenResult = try await CloudSpeech.transcribe(tokens, audio: audio, key: "test-only-key", duration: 30, http: mockHTTP())
        #expect(abs(tokenResult.cost - 0.00035) < 1e-9)
        #expect(tokens.priceDescription.contains("per million tokens"))
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"text\":\"   \"}")])
        await #expect(throws: (any Error).self) { _ = try await CloudSpeech.transcribe(model, audio: audio, key: "test-only-key", duration: 30, http: mockHTTP()) }
        #expect(ProviderProtocol.state.all().count == 1)
    }
    @Test func onlyA402sInFlightReasonIsReadAndNeverShown() async throws {
        let inFlight = "{\"error\":{\"message\":\"secret request echo\",\"code\":402,\"metadata\":{\"reason\":\"in_flight_budget_exhausted\",\"headers\":{\"Retry-After\":\"120\"}}}}"
        for (reply, expected) in [(inFlight, true), ("{\"error\":{\"message\":\"Insufficient credits\",\"code\":402}}", false), ("secret request echo", false)] {
            ProviderProtocol.state.reset([.init(status: 402, headers: ["Retry-After": "120"], body: reply)])
            do { _ = try await mockHTTP().json("https://test.invalid/", headers: [:]); Issue.record("Expected a 402") }
            catch let status as ProviderStatus { #expect(status.code == 402 && status.inFlight == expected && !status.localizedDescription.contains("secret")) }
            #expect(ProviderProtocol.state.all().count == 1)
        }
    }
    @Test func rateLimitHonorsHintAndPermanentErrorsAreNotRetried() async throws {
        ProviderProtocol.state.reset([.init(status: 429, headers: ["Retry-After": "0"]), .init(status: 200, body: "{\"ok\":true}")])
        _ = try await mockHTTP().json("https://test.invalid/", headers: [:])
        #expect(ProviderProtocol.state.all().count == 2)
        ProviderProtocol.state.reset([.init(status: 401, body: "secret request echo")])
        do { _ = try await mockHTTP().json("https://test.invalid/", headers: [:]); Issue.record("Expected failure") }
        catch { #expect(!error.localizedDescription.contains("secret request echo")) }
        #expect(ProviderProtocol.state.all().count == 1)
    }
    @Test func retriesAreBoundedAndCancellationInterruptsBackoff() async throws {
        ProviderProtocol.state.reset([.init(status: 503), .init(status: 503), .init(status: 503)])
        await #expect(throws: (any Error).self) { _ = try await mockHTTP().json("https://test.invalid/", headers: [:]) }
        #expect(ProviderProtocol.state.all().count == 3)
        // A paid OpenRouter request is sent once: its retries are the limit's.
        ProviderProtocol.state.reset([.init(status: 503), .init(status: 200, body: "{}")])
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ProviderProtocol.self]
        await #expect(throws: ProviderStatus.self) { _ = try await HTTP(session: URLSession(configuration: config), attempts: 1).json("https://test.invalid/", headers: [:]) }
        #expect(ProviderProtocol.state.all().count == 1)
        ProviderProtocol.state.reset([.init(status: 429, headers: ["Retry-After": "60"])])
        let task = Task { _ = try await mockHTTP().json("https://test.invalid/", headers: [:]) }
        try await Task.sleep(for: .milliseconds(50)); task.cancel()
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(ProviderProtocol.state.all().count == 1)
    }
    @Test func longQuotaWaitFailsPromptlyAndBackfillCanUseAShorterTimeout() async throws {
        ProviderProtocol.state.reset([.init(status: 429, headers: ["Retry-After": "86400"])])
        do { _ = try await mockHTTP().json("https://test.invalid/", headers: [:]); Issue.record("Expected a quota error") }
        catch { #expect(error.localizedDescription.contains("Retry later")) }
        #expect(ProviderProtocol.state.all().count == 1)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ProviderProtocol.self]
        let http = HTTP(session: URLSession(configuration: config), timeout: 90)
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"ok\":true}")])
        _ = try await http.json("https://test.invalid/", headers: [:])
        #expect(ProviderProtocol.state.all().first?.timeoutInterval == 90)
    }
    @Test func directKeysRunCombiningWithEachMakerAndOpenRouterOtherwise() async throws {
        #expect(Combiner.route(method: "openai", directKey: nil) == "OpenRouter")
        #expect(Combiner.route(method: "openai", directKey: "") == "OpenRouter")
        #expect(Combiner.route(method: "openai", directKey: "k") == "OpenAI")
        #expect(Combiner.route(method: "anthropic", directKey: "k") == "Anthropic")

        ProviderProtocol.state.reset([.init(status: 200, body: "{\"status\":\"completed\",\"output\":[{\"type\":\"reasoning\",\"summary\":[]},{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"final words\"}]}],\"usage\":{\"input_tokens\":100,\"output_tokens\":10}}")])
        let openai = try await Combiner.run(method: "openai", instructions: "instructions", input: "transcripts", key: "router-key", directKey: "openai-key", http: mockHTTP())
        #expect(openai.text == "final words" && abs(openai.cost - 0.000015) < 1e-12)
        var request = ProviderProtocol.state.all()[0]
        var json = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer openai-key")
        #expect(json["model"] as? String == "gpt-6-luna" && json["store"] as? Bool == false)
        #expect(json["instructions"] as? String == "instructions" && json["input"] as? String == "transcripts")
        #expect((json["reasoning"] as? [String: String]) == ["effort": "low"])

        ProviderProtocol.state.reset([.init(status: 200, body: "{\"content\":[{\"type\":\"text\",\"text\":\"final words\"}],\"stop_reason\":\"end_turn\",\"usage\":{\"input_tokens\":100,\"output_tokens\":10}}")])
        let anthropic = try await Combiner.run(method: "anthropic", instructions: "instructions", input: "transcripts", key: nil, directKey: "anthropic-key", http: mockHTTP())
        #expect(anthropic.text == "final words" && abs(anthropic.cost - 0.000015) < 1e-12)
        request = ProviderProtocol.state.all()[0]
        json = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
        #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "anthropic-key" && request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(json["model"] as? String == "claude-haiku-5-5" && json["system"] as? String == "instructions")
        #expect((json["thinking"] as? [String: String]) == ["type": "disabled"])
        #expect(json["temperature"] == nil && (json["messages"] as? [[String: String]]) == [["role": "user", "content": "transcripts"]])

        // Without a direct key the OpenRouter route is used, as before.
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"choices\":[{\"message\":{\"content\":\"final words\"},\"finish_reason\":\"stop\"}]}")])
        _ = try await Combiner.run(method: "anthropic", instructions: "instructions", input: "transcripts", key: "router-key", directKey: nil, http: mockHTTP())
        #expect(ProviderProtocol.state.all()[0].url?.host == "openrouter.ai")

        ProviderProtocol.state.reset([.init(status: 200, body: "{\"status\":\"incomplete\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"partial\"}]}]}")])
        await #expect(throws: (any Error).self) { _ = try await Combiner.run(method: "openai", instructions: "i", input: "t", key: nil, directKey: "openai-key", http: mockHTTP()) }
        for reason in ["max_tokens", "refusal"] {
            ProviderProtocol.state.reset([.init(status: 200, body: "{\"content\":[{\"type\":\"text\",\"text\":\"partial\"}],\"stop_reason\":\"\(reason)\"}")])
            await #expect(throws: (any Error).self) { _ = try await Combiner.run(method: "anthropic", instructions: "i", input: "t", key: nil, directKey: "anthropic-key", http: mockHTTP()) }
        }
        ProviderProtocol.state.reset([])
        await #expect(throws: (any Error).self) { _ = try await Combiner.run(method: "anthropic", instructions: "i", input: "t", key: nil, directKey: nil, http: mockHTTP()) }
        #expect(ProviderProtocol.state.all().isEmpty)
    }
    @Test func keyChecksUseFreeReadOnlyRequestsAndExplainRejection() async throws {
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"data\":{}}"), .init(status: 200), .init(status: 200)])
        try await KeyCheck.verify("openrouter", key: "router-key", http: mockHTTP())
        try await KeyCheck.verify("openai", key: "openai-key", http: mockHTTP())
        try await KeyCheck.verify("anthropic", key: "anthropic-key", http: mockHTTP())
        let requests = ProviderProtocol.state.all()
        #expect(requests.map { $0.url!.absoluteString } == ["https://openrouter.ai/api/v1/key", "https://api.openai.com/v1/models", "https://api.anthropic.com/v1/models"])
        #expect(requests.allSatisfy { ($0.httpMethod ?? "GET") == "GET" && $0.httpBody == nil })
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer router-key")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer openai-key")
        #expect(requests[2].value(forHTTPHeaderField: "x-api-key") == "anthropic-key" && requests[2].value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        // Only 401 rejects the key itself; a restricted key or a provider error is not a rejection.
        for (status, phrase, rejected) in [(401, "didn’t accept", true), (403, "isn’t allowed to list models", false), (500, "HTTP 500", false)] {
            ProviderProtocol.state.reset([.init(status: status, body: "{\"error\":\"echoed router-key\"}")])
            do { try await KeyCheck.verify("openrouter", key: "router-key", http: mockHTTP()); Issue.record("A failed check passed") }
            catch {
                #expect(error.localizedDescription.contains(phrase) && !error.localizedDescription.contains("router-key"))
                #expect((error is KeyCheck.Rejected) == rejected)
            }
        }
        await #expect(throws: (any Error).self) { try await KeyCheck.verify("mistral", key: "k", http: mockHTTP()) }
    }
    @Test func setupKeyCheckTellsTheStatusesApartWithTwoFreeRequests() async throws {
        let speech: Set<String> = ["elevenlabs/scribe-v2", "deepgram/nova-3"]
        let key = "{\"data\":{\"label\":\"sk-or-v1-abc…\",\"limit\":20,\"limit_remaining\":18.4,\"usage\":1.6,\"is_free_tier\":false,\"effective_budget\":null}}"
        let models = "{\"data\":[{\"id\":\"openai/gpt-6-luna\"},{\"id\":\"elevenlabs/scribe-v2\"},{\"id\":\"deepgram/nova-3\"}]}"
        ProviderProtocol.state.reset([.init(status: 200, body: key), .init(status: 200, body: models)])
        let check = await OpenRouterKey.check("router-key", speech: speech, http: mockHTTP())
        #expect(check == .init(status: .works(left: 18.4), models: ["openai/gpt-6-luna", "elevenlabs/scribe-v2", "deepgram/nova-3"]))
        let requests = ProviderProtocol.state.all()
        #expect(requests.map { $0.url!.absoluteString } == ["https://openrouter.ai/api/v1/key", "https://openrouter.ai/api/v1/models/user?output_modalities=all"])
        #expect(requests.allSatisfy { ($0.httpMethod ?? "GET") == "GET" && $0.httpBody == nil && $0.value(forHTTPHeaderField: "Authorization") == "Bearer router-key" })
        func data(_ fields: String) -> String { "{\"data\":{\(fields)}}" }
        let cases: [([ProviderProtocol.Reply], OpenRouterKey.Status)] = [
            // No key limit and no budget: no figure, since a key can't read the account's balance. Purchase history isn't credit.
            ([.init(status: 200, body: data("\"limit_remaining\":null,\"is_free_tier\":true,\"effective_budget\":null")), .init(status: 200, body: models)], .works(left: nil)),
            // The budget that blocks first counts when it leaves less than the key's own limit.
            ([.init(status: 200, body: data("\"limit_remaining\":18.4,\"effective_budget\":{\"scope\":\"member\",\"remaining_usd\":6.5}")), .init(status: 200, body: models)], .works(left: 6.5)),
            ([.init(status: 200, body: data("\"limit_remaining\":null,\"effective_budget\":{\"scope\":\"workspace\",\"remaining_usd\":0}")), .init(status: 200, body: models)], .noCredit),
            ([.init(status: 200, body: data("\"limit\":5,\"limit_remaining\":0")), .init(status: 200, body: models)], .noCredit),
            ([.init(status: 401, body: "{\"error\":\"echoed router-key\"}")], .rejected),
            ([.init(status: 200, body: key), .init(status: 200, body: "{\"data\":[{\"id\":\"elevenlabs/scribe-v2\"}]}")], .noCombiner),
            // Luna but no speech model Fennec supports: the voice test could never score anything.
            ([.init(status: 200, body: key), .init(status: 200, body: "{\"data\":[{\"id\":\"openai/gpt-6-luna\"},{\"id\":\"some/other-stt\"}]}")], .noSpeech),
            ([.init(status: 0)], .offline),
            ([.init(status: 200, body: key), .init(status: 0)], .offline),
            ([.init(status: 503)], .offline)
        ]
        for (replies, status) in cases {
            ProviderProtocol.state.reset(replies)
            #expect(await OpenRouterKey.check("router-key", speech: speech, http: mockHTTP()).status == status)
        }
    }
    @Test func agentPromptNamesEveryModelTheKeyNeedsAndLeavesTheKeyAndBillingToTheUser() {
        let prompt = OpenRouterKey.agentPrompt(speech: ["elevenlabs/scribe-v2", "deepgram/nova-3"])
        for needed in ["openai/gpt-6-luna", "anthropic/claude-haiku-5.5", "elevenlabs/scribe-v2", "deepgram/nova-3", OpenRouterKey.guide.absoluteString,
                       "Never pay", "Auto Top-Up", "before \"Create\"", "Never look at"] {
            #expect(prompt.contains(needed))
        }
    }
    @Test func combiningUsesOpenRouterForBothPinnedModelsAndRejectsTruncation() async throws {
        for (method, model, expectedCost) in [("openai", "openai/gpt-6-luna", 0.000015), ("anthropic", "anthropic/claude-haiku-5.5", 0.000015)] {
            ProviderProtocol.state.reset([.init(status: 200, body: "{\"choices\":[{\"message\":{\"content\":\"final words\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":10}}")])
            let result = try await Combiner.run(method: method, instructions: "instructions", input: "transcripts", key: "test-only-key", http: mockHTTP())
            #expect(result.text == "final words")
            #expect(abs(result.cost - expectedCost) < 1e-9)
            let request = ProviderProtocol.state.all()[0]
            let json = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
            #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only-key")
            #expect(json["model"] as? String == model)
            #expect(method == "openai" ? (json["reasoning"] as? [String: String]) == ["effort": "low"] : (json["reasoning"] as? [String: Bool]) == ["enabled": false])
            #expect((json["messages"] as? [[String: String]]) == [["role": "system", "content": "instructions"], ["role": "user", "content": "transcripts"]])
        }
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"choices\":[{\"message\":{\"content\":\"final words\"}}],\"usage\":{\"cost\":0.123}}")])
        let billed = try await Combiner.run(method: "anthropic", instructions: "instructions", input: "transcripts", key: "test-only-key", http: mockHTTP())
        #expect(billed.cost == 0.123)
        ProviderProtocol.state.reset([.init(status: 200, body: "{\"choices\":[{\"message\":{\"content\":\"partial\"},\"finish_reason\":\"length\"}]}")])
        await #expect(throws: (any Error).self) { _ = try await Combiner.run(method: "anthropic", instructions: "instructions", input: "transcripts", key: "test-only-key", http: mockHTTP()) }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["FENNEC_KEYCHAIN_QA"] == "1"))
func keychainRoundTripNeverUsesAProviderAccount() throws {
    let account = "fennec-qa-\(UUID().uuidString)"
    #expect(try Keys.get(account) == nil)
    #expect(throws: (any Error).self) { try Keys.set(account, value: "bad\u{0}key") }
    #expect(try Keys.get(account) == nil)
    try Keys.set(account, value: "fennec-test-only-value")
    defer { try? Keys.set(account, value: "") }
    #expect(try Keys.get(account) == "fennec-test-only-value")
    try Keys.set(account, value: "replacement-test-value")
    #expect(try Keys.get(account) == "replacement-test-value")
    try Keys.set(account, value: "")
    #expect(try Keys.get(account) == nil)
}

// MARK: One take to several models

private func speech(_ count: Int) throws -> [Model] {
    try (0..<count).map { try JSONDecoder().decode(Model.self, from: JSONSerialization.data(withJSONObject: ["id": "m\($0)", "name": "M\($0)", "kind": "cloud", "provider": "openrouter", "model": "maker/m\($0)"])) }
}

/// OpenRouter's in-flight budget: more than `budget` requests open at once are refused with an in-flight 402.
private actor Budget {
    let budget: Int
    private(set) var open = 0, peak = 0, refused = 0, asked: [String] = []
    init(_ budget: Int) { self.budget = budget }
    func ask(_ model: Model) async throws -> Inference {
        asked.append(model.id)
        guard open < budget else { refused += 1; throw ProviderStatus(code: 402, inFlight: true) }
        open += 1; peak = max(peak, open)
        try? await Task.sleep(for: .milliseconds(20))
        open -= 1
        return Inference(text: "words", latency: 0.02)
    }
    func note(_ model: Model) -> Int { asked.append(model.id); return asked.filter { $0 == model.id }.count }
}

private func answers(_ stream: AsyncStream<Fanout.Answer>) async -> [String: Result<Inference, any Error>] {
    var all: [String: Result<Inference, any Error>] = [:]
    for await answer in stream { all[answer.model.id] = answer.result }
    return all
}
private func code(_ result: Result<Inference, any Error>?) -> Int? { if case .failure(let error) = result { (error as? ProviderStatus)?.code } else { nil } }

@Test func aBatchGetsThroughOpenRouterInFlightRefusalsAsAWhole() async throws {
    let budget = Budget(3), limit = OpenRouterLimit()
    let all = await answers(Fanout.run(try speech(12), through: limit) { try await budget.ask($0) })
    // Refused while others were in flight: the batch held back and sent them again; every model answered.
    #expect(all.count == 12 && all.values.allSatisfy { (try? $0.get())?.text == "words" })
    let refused = await budget.refused, peak = await budget.peak, cap = await limit.cap
    // A burst lowers the limit once, to the others in flight, never below the budget they show.
    #expect(refused > 0 && peak <= 3 && cap >= 3)
}

@Test func aRefusalThatArrivesAfterTheOthersSettledIsNotNoCredit() async throws {
    // M0 answers and leaves before M1's in-flight refusal comes back: M1 goes again alone, and answers.
    let budget = Budget(1)
    let all = await answers(Fanout.run(try speech(2), through: OpenRouterLimit()) { model in
        if model.id == "m0" { try await Task.sleep(for: .milliseconds(10)); return Inference(text: "words", latency: 0.01) }
        if await budget.note(model) == 1 { try await Task.sleep(for: .milliseconds(80)); throw ProviderStatus(code: 402, inFlight: true) }
        return Inference(text: "words", latency: 0.01)
    })
    #expect(all.count == 2 && all.values.allSatisfy { (try? $0.get()) != nil })
}

@Test func noCreditFailsTheWholeBatchWithOneReason() async throws {
    // Nothing left: the request sent alone after the refusals is refused too, so it is no credit.
    let empty = Budget(0)
    var all = await answers(Fanout.run(try speech(12), through: OpenRouterLimit()) { try await empty.ask($0) })
    #expect(all.count == 12 && all.values.allSatisfy { code($0) == 402 })
    // A 402 without the in-flight reason is no credit at once: of twelve, the six waiting are never sent and carry it,
    // and the five already out still answer.
    let sent = Budget(99)
    all = await answers(Fanout.run(try speech(12), through: OpenRouterLimit()) { model in
        _ = await sent.note(model)
        if model.id == "m0" { try await Task.sleep(for: .milliseconds(20)); throw ProviderStatus(code: 402) }
        try await Task.sleep(for: .milliseconds(300)); return Inference(text: "words", latency: 0.3)
    })
    let asked = await sent.asked
    #expect(asked.count == 6 && all.count == 12)
    #expect(all.filter { (try? $0.value.get()) != nil }.count == 5 && all.filter { code($0.value) == 402 }.count == 7)
}

@Test func aModelsOwnFailureStaysItsOwn() async throws {
    // No transcript, and a 403 such as moderation, are the model's: the others are sent and answer.
    let all = await answers(Fanout.run(try speech(4), through: OpenRouterLimit()) { model in
        if model.id == "m0" { throw FennecError("OpenRouter returned no transcript.") }
        if model.id == "m1" { throw ProviderStatus(code: 403) }
        return Inference(text: "words", latency: 0.01)
    })
    #expect(Set(all.filter { (try? $0.value.get()) == nil }.map(\.key)) == ["m0", "m1"] && all.count == 4)
}

@Test func aServerErrorIsSentTwiceMoreByTheLimit() async throws {
    let tries = Budget(99)
    let all = await answers(Fanout.run(try speech(1), through: OpenRouterLimit(sleep: { _ in })) { model in
        if await tries.note(model) < 3 { throw ProviderStatus(code: 503) }
        return Inference(text: "words", latency: 0.01)
    })
    #expect((try? all["m0"]?.get())?.text == "words")
}

@Test func waitingForARequestToStartCountsTowardsNeitherDeadlineNorLatency() async throws {
    // Four rounds of six: the last starts after about 0.9 seconds, past the deadline had it counted from the start.
    var all: [Fanout.Answer] = []
    for await answer in Fanout.run(try speech(24), through: OpenRouterLimit(), deadline: 0.8, ask: { _ in
        try await Task.sleep(for: .milliseconds(300)); return Inference(text: "words", latency: 0.3)
    }) { all.append(answer) }
    #expect(all.count == 24 && all.allSatisfy { (try? $0.result.get()) != nil && $0.seconds < 0.8 })
}

@Test func aRequestSentAgainHasOnlyWhatIsLeftOfItsDeadline() async throws {
    // M0 is refused after 0.125 s and would answer in 0.125 s more: 0.25 s out, past its 0.2 s.
    let tries = Budget(99)
    var all: [Fanout.Answer] = []
    for await answer in Fanout.run(try speech(2), through: OpenRouterLimit(), deadline: 0.2, ask: { model in
        if model.id == "m1" { try await Task.sleep(for: .milliseconds(150)); return Inference(text: "words", latency: 0.15) }
        let attempt = await tries.note(model)
        try await Task.sleep(for: .milliseconds(125))
        if attempt == 1 { throw ProviderStatus(code: 402, inFlight: true) }
        return Inference(text: "words", latency: 0.125)
    }) { all.append(answer) }
    let first = try #require(all.first { $0.model.id == "m0" })
    #expect(first.result.isTimedOut && first.seconds >= 0.19 && first.seconds < 0.4 && first.started != nil)
}

@Test func aCancelledBatchLeavesTheLineAndFreesOnlyItsOwnPlaces() async throws {
    let limit = OpenRouterLimit(), models = try speech(8), sent = Budget(99)
    // Six requests in flight and two waiting for a place.
    let batch = Task { for await _ in Fanout.run(models, through: limit, ask: { model in _ = await sent.note(model); try await Task.sleep(for: .seconds(60)); return Inference(text: "late", latency: 60) }) {} }
    while true {
        let running = await limit.running, waiting = await limit.waitingCount
        if running == OpenRouterLimit.most && waiting == 2 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    batch.cancel(); await batch.value
    // The six settle and the two leave the line unsent: nothing is left running or waiting, and never less than nothing.
    let end = ContinuousClock.now + .seconds(10)
    while await limit.running != 0, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(50))
    let running = await limit.running, waiting = await limit.waitingCount, asked = await sent.asked
    #expect(running == 0 && waiting == 0 && asked.count == 6)
    #expect(try await limit.send(live: false) { Inference(text: "now", latency: 0) }?.result.get().text == "now")
}

private extension Result where Success == Inference, Failure == any Error {
    var isTimedOut: Bool { if case .failure(let error) = self { error is TimedOut } else { false } }
}

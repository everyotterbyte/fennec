#if DEBUG
import CryptoKit
import Foundation
import Synchronization

/// Debug-only switches for scenario runs (spec › Scenarios). A release build has none of this.
public enum TestMode {
    static let environment = ProcessInfo.processInfo.environment
    /// An isolated data folder. With it, keys live only in memory and the global shortcut stays off.
    public static let home = environment["FENNEC_TEST_HOME"]
    /// A folder of WAVs the microphone plays instead, one per recording, in filename order.
    public static let audio = home == nil ? nil : environment["FENNEC_TEST_AUDIO"]
    /// A Fennec server's address and key, saved at launch as Connect saves them (the key in memory), so a test run reaches
    /// a server without typing them.
    public static let serverURL = home == nil ? nil : environment["FENNEC_SERVER_URL"]
    public static let serverKey = home == nil ? nil : environment["FENNEC_SERVER_KEY"]
    /// A file that gets the session page's newest one-time link instead of the browser, so a test run's own browser
    /// (Playwright) opens the page the hand-off made.
    public static let pageLinks = home == nil ? nil : environment["FENNEC_PAGE_LINKS"]
    /// What a test run reads as the context around the cursor, as `screen_context`'s JSON, since it has no target app.
    public static let context = home == nil ? nil : environment["FENNEC_TEST_CONTEXT"].flatMap { try? JSONDecoder().decode(ScreenContext.self, from: Data($0.utf8)) }
    static let keys = Mutex<[String: String]>([:])
}

/// Provider calls recorded once and replayed, beneath `HTTP.send`'s retries. `FENNEC_CASSETTE` names the folder,
/// `FENNEC_CASSETTE_MODE=record` makes real calls for requests it has no response to yet and saves each response;
/// anything else replays with no network.
/// `FENNEC_CASSETTE_SPEED` scales recorded latency (0 instant, 1 as recorded). `FENNEC_CASSETTE_FAULTS`, such as
/// `402=audio/transcriptions,timeout=whisper-1`, fails calls whose URL or model contains the text. Every call is logged
/// to `cassette.log` in the test home, and a replay the app gave up on as `cancelled`; a request carrying `screen_context`
/// ends its line with `context`. Only responses are saved: never a request body (it holds audio) or a header.
final class Cassette: URLProtocol, @unchecked Sendable {
    static let folder = TestMode.home == nil ? nil : TestMode.environment["FENNEC_CASSETTE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    private static let recording = TestMode.environment["FENNEC_CASSETTE_MODE"] == "record"
    private static let speed = Double(TestMode.environment["FENNEC_CASSETTE_SPEED"] ?? "") ?? 1
    private static let faults = (TestMode.environment["FENNEC_CASSETTE_FAULTS"] ?? "").split(separator: ",").compactMap { rule -> (kind: String, match: String)? in
        let parts = rule.split(separator: "=", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
    private static let live = URLSession(configuration: .ephemeral)
    private static let log = Mutex<FileHandle?>({
        guard let home = TestMode.home else { return nil }
        let url = URL(fileURLWithPath: home).appendingPathComponent("cassette.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try? FileHandle(forWritingTo: url); _ = try? handle?.seekToEnd()
        return handle
    }())
    private var loading: Task<Void, Never>?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var copy = request
        let body = copy.httpBody ?? copy.httpBodyStream.map(Self.read) ?? Data()
        copy.httpBody = body
        let request = copy
        // Only this task answers the client once loading starts.
        nonisolated(unsafe) let call = self
        loading = Task {
            let url = request.url!, json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], model = json?["model"] as? String ?? ""
            // JSON is hashed with sorted keys: a dictionary's order changes from launch to launch.
            let canonical = json.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) } ?? body
            let id = SHA256.hash(data: Data("\(request.httpMethod ?? "GET") \(url.absoluteString)\n".utf8) + canonical).prefix(12).map { String(format: "%02x", $0) }.joined()
            let file = Self.folder!.appendingPathComponent("\(id).json")
            let context = String(decoding: body, as: UTF8.self).contains("screen_context") ? " context" : ""
            func note(_ what: String) { Self.log.withLock { try? $0?.write(contentsOf: Data("\(what) \(request.httpMethod ?? "GET") \(url.absoluteString) \(model) \(id)\(context)\n".utf8)) } }
            do {
                if let fault = Self.faults.first(where: { url.absoluteString.contains($0.match) || model.contains($0.match) }) {
                    note("fault-\(fault.kind)")
                    guard let status = Int(fault.kind) else {
                        try await Task.sleep(for: .seconds(request.timeoutInterval * Self.speed)); throw URLError(.timedOut)
                    }
                    return call.respond(url, status: status, body: Data("{\"error\":{\"code\":\(status)}}".utf8))
                }
                // Recording calls only what the cassette doesn't have yet, so a run that stopped part-way costs nothing to repeat.
                if Self.recording, !FileManager.default.fileExists(atPath: file.path) {
                    let started = Date(), (data, response) = try await Self.live.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    // A refusal for credit is never saved, and passes on only its status and OpenRouter's in-flight reason.
                    if status == 402 {
                        let inFlight = ProviderStatus.inFlight(data) ? ",\"metadata\":{\"reason\":\"in_flight_budget_exhausted\"}" : ""
                        note("refused"); return call.respond(url, status: status, body: Data("{\"error\":{\"code\":402\(inFlight)}}".utf8))
                    }
                    let saved = Self.sanitize(data, path: url.path)
                    // A provider that is overloaded or rate-limited isn't saved: the app's retry, or the next recording, records it.
                    let failed = ((try? JSONSerialization.jsonObject(with: saved)) as? [String: Any])?["error"] != nil
                    if status == 429 || status >= 500 || failed && status == 200 { note("transient"); return call.respond(url, status: status, body: saved) }
                    let entry: [String: Any] = ["method": request.httpMethod ?? "GET", "url": url.absoluteString, "model": model, "status": status,
                                                "latency": Date().timeIntervalSince(started), "body": String(decoding: saved, as: UTF8.self)]
                    try FileManager.default.createDirectory(at: Self.folder!, withIntermediateDirectories: true)
                    try JSONSerialization.data(withJSONObject: entry, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
                    note("recorded"); return call.respond(url, status: status, body: saved)
                }
                guard let data = try? Data(contentsOf: file), let entry = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let status = entry["status"] as? Int, let latency = entry["latency"] as? Double, let saved = entry["body"] as? String else {
                    note("unmatched"); fputs("Cassette: no recording for \(request.httpMethod ?? "GET") \(url.absoluteString) \(model)\n", stderr)
                    throw URLError(.resourceUnavailable)
                }
                try await Task.sleep(for: .seconds(latency * Self.speed))
                note("replayed"); call.respond(url, status: status, body: Data(saved.utf8))
            } catch {
                // The app stopped waiting, as at the voice test's deadline.
                if error is CancellationError { note("cancelled") }
                call.client?.urlProtocol(call, didFailWithError: error)
            }
        }
    }
    override func stopLoading() { loading?.cancel() }
    private func respond(_ url: URL, status: Int, body: Data) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body); client?.urlProtocolDidFinishLoading(self)
    }
    private static func read(_ stream: InputStream) -> Data {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        stream.open(); defer { stream.close() }
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return data
    }
    /// Keeps only what Fennec reads: a key's limits (never its label), the model IDs, a transcript or a combined text, its
    /// usage and an error's message; a body that isn't JSON keeps nothing.
    /// An error's message and code, never the rest a provider may echo.
    private static func error(_ json: [String: Any]) -> [String: Any] {
        (json["error"] as? [String: Any]).map { ["error": $0.filter { ["message", "code"].contains($0.key) }] } ?? [:]
    }
    private static func sanitize(_ data: Data, path: String) -> Data {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return Data() }
        let kept: [String: Any]
        switch path {
        case "/api/v1/key": kept = ["data": ((json["data"] as? [String: Any]) ?? [:]).filter { ["limit_remaining", "effective_budget"].contains($0.key) }]
        case "/api/v1/models/user": kept = ["data": ((json["data"] as? [[String: Any]]) ?? []).map { ["id": $0["id"] ?? ""] }]
        case "/api/v1/audio/transcriptions": kept = json.filter { ["text", "usage"].contains($0.key) }.merging(error(json)) { $1 }
        case "/api/v1/chat/completions":
            kept = json.filter { $0.key == "usage" }.merging(error(json)) { $1 }.merging(["choices": ((json["choices"] as? [[String: Any]]) ?? []).map { choice in
                ["finish_reason": choice["finish_reason"] ?? NSNull(), "message": ["content": (choice["message"] as? [String: Any])?["content"] ?? ""]]
            }]) { $1 }
        default: return data
        }
        return (try? JSONSerialization.data(withJSONObject: kept, options: .sortedKeys)) ?? data
    }
}
#endif

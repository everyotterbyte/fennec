import CryptoKit
import Foundation

/// Fennec server's app-facing API, contract 1, format 1 (`fennec-server/docs/spec.md` › The API). Every call but `/health`
/// carries the key; no response body, link or key is ever logged, and error messages never repeat a take's text.
public enum ServerAddress {
    /// The server's address as typed: HTTPS, or plain HTTP only to this Mac (localhost or a loopback address), with no
    /// user, query or fragment. A trailing slash is dropped.
    public static func parse(_ text: String) throws -> URL {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), allowed(url), url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw FennecError("Use an https:// address, or a server on this Mac.")
        }
        return url
    }
    /// HTTPS anywhere, or HTTP to localhost or a loopback address. Links the server hands out (uploads, downloads, the
    /// page) are held to the same rule.
    public static func allowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && loopback(host)
    }
    /// Scheme, host and port: the key belongs to the origin it was saved for and is never sent to another.
    public static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }
    static func loopback(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" || host == "0:0:0:0:0:0:0:1" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { part in UInt8(part).map { String($0) == part } ?? false }
    }
}

/// A refusal or failure from the server, said plainly. `code` is the API's error code when it gave one.
public struct ServerError: LocalizedError, Sendable, Equatable {
    public let status: Int
    public let code: String?
    public let message: String
    public init(status: Int, code: String?, message: String) { self.status = status; self.code = code; self.message = message }
    public var errorDescription: String? { message }
    /// The server or the network didn't answer: worth trying again later.
    public var unreachable: Bool { status == 0 || status >= 500 }
    public static let offline = ServerError(status: 0, code: nil, message: "Your server can’t be reached.")
}

public struct ServerHealth: Decodable, Sendable, Equatable {
    public let format: Int
    public let serverVersion: String
    public let modal: String
    public var modalConnected: Bool { modal == "connected" }
}

/// The user's session on the server.
public struct ServerSession: Decodable, Sendable, Equatable {
    public struct Takes: Decodable, Sendable, Equatable {
        public let sent: Int, arrived: Int, toReview: Int, approved: Int, leftOut: Int
        /// Takes not yet answered on the page in this session, the count the page shows.
        public let leftToLookAt: Int
        public init(sent: Int, arrived: Int, toReview: Int, approved: Int, leftOut: Int, leftToLookAt: Int) {
            self.sent = sent; self.arrived = arrived; self.toReview = toReview; self.approved = approved; self.leftOut = leftOut; self.leftToLookAt = leftToLookAt
        }
    }
    public struct Run: Decodable, Sendable, Equatable {
        public struct Failure: Decodable, Sendable, Equatable { public let code: String; public let message: String }
        public let id: String, base: String, name: String, state: String
        public let step: Int?, steps: Int?, loss: Double?
        public let error: Failure?
        public init(id: String, base: String, name: String, state: String, step: Int? = nil, steps: Int? = nil, loss: Double? = nil, error: Failure? = nil) {
            self.id = id; self.base = base; self.name = name; self.state = state; self.step = step; self.steps = steps; self.loss = loss; self.error = error
        }
    }
    public let format: Int
    public let id: String
    /// The `client_id` of the manifest that opened it (which send of Fennec's it is), or nil.
    public let clientId: String?
    public let state: String
    public let createdAt: String
    public let expiresAt: String
    public let takes: Takes
    public let changesUnconfirmed: Int
    public let runs: [Run]
    public let modelsUnconfirmed: Int
    public init(id: String, clientId: String? = nil, state: String = "open", createdAt: String, expiresAt: String, takes: Takes, changesUnconfirmed: Int = 0, runs: [Run] = [], modelsUnconfirmed: Int = 0) {
        format = 1; self.id = id; self.clientId = clientId; self.state = state; self.createdAt = createdAt; self.expiresAt = expiresAt; self.takes = takes
        self.changesUnconfirmed = changesUnconfirmed; self.runs = runs; self.modelsUnconfirmed = modelsUnconfirmed
    }
    public var expiry: Date? { ISO8601DateFormatter.server(expiresAt) }
    /// Fixes and models on the server that aren't in Fennec yet, the number the session's page shows.
    public var uncollected: Int { changesUnconfirmed + modelsUnconfirmed }
    /// Fennec warns this long before a session with something uncollected is deleted.
    public static let warning: TimeInterval = 24 * 3_600
    /// Whether to warn: something isn't in Fennec yet and the server deletes the session within a day.
    public func expiresSoon(now: Date = Date()) -> Bool {
        guard state != "deleting", uncollected > 0, let expiry else { return false }
        return expiry.timeIntervalSince(now) < Self.warning
    }
}

/// What the web changed that Fennec doesn't have yet (server spec › Changes).
public struct ServerChange: Decodable, Sendable, Equatable {
    public let id: String
    public let takeId: String
    public let baseTextVersion: String
    /// `text`, `use` or `reviewed`; a kind this build doesn't know is never applied or confirmed.
    public let kind: String
    public let text: String?
    public let use: String?
    /// A `reviewed` change's approved text: this text change, or nil for `baseTextVersion` itself.
    public let textChangeId: String?
    public let at: String
    public init(id: String, takeId: String, baseTextVersion: String, kind: String, text: String? = nil, use: String? = nil, textChangeId: String? = nil, at: String = "2026-11-25T10:00:00Z") {
        self.id = id; self.takeId = takeId; self.baseTextVersion = baseTextVersion; self.kind = kind; self.text = text; self.use = use; self.textChangeId = textChangeId; self.at = at
    }
}

/// What Fennec tells the server it did with a change: saved it (`applied`), or kept its own text (`declined`), with
/// that text and its version so the server's copy follows Fennec's.
public struct ChangeAnswer: Sendable, Equatable {
    public let id: String
    /// Fennec's text and version when it declined; nil when it applied the change.
    public let kept: Kept?
    public struct Kept: Sendable, Equatable { public let text: String; public let version: String }
    public init(id: String, kept: Kept? = nil) { self.id = id; self.kept = kept }
    var json: [String: Any] {
        guard let kept else { return ["id": id, "outcome": "applied"] }
        return ["id": id, "outcome": "declined", "text": kept.text, "text_version": kept.version]
    }
}

/// A finished model of the session, with its held-out scores and its package's manifest, kept as the server sent it.
public struct ServerModel: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let base: String
    public let createdAt: String
    public let baseWER: Double?
    public let adapterWER: Double?
    public let confirmed: Bool
    /// The session's held-out takes (recording IDs), which no model of it trained on; nil while the server doesn't know them.
    public let heldoutTakes: [String]?
    /// `package.manifest`, byte for byte as the server sent it, and decoded.
    public let manifestJSON: Data
    public let manifest: ModelPackage
    public var bytes: Int64 { manifest.files.reduce(0) { $0 + $1.bytes } }
    public init(id: String, name: String, base: String, createdAt: String, baseWER: Double?, adapterWER: Double?, confirmed: Bool, heldoutTakes: [String]? = [], manifestJSON: Data) throws {
        self.id = id; self.name = name; self.base = base; self.createdAt = createdAt; self.baseWER = baseWER; self.adapterWER = adapterWER; self.confirmed = confirmed
        self.heldoutTakes = heldoutTakes
        self.manifestJSON = manifestJSON; manifest = try JSONDecoder().decode(ModelPackage.self, from: manifestJSON)
    }
}

/// A take's upload, as the session's manifest lists it.
public struct SessionUpload: Sendable, Equatable {
    public let id: String
    /// The processed WAV, relative to the data folder.
    public let path: String
    public let bytes: Int64
    public let sha256: String
    public var arrived = false
    public init(id: String, path: String, bytes: Int64, sha256: String, arrived: Bool = false) { self.id = id; self.path = path; self.bytes = bytes; self.sha256 = sha256; self.arrived = arrived }
}

/// A file of a model, as its download link names it.
public struct ServerFile: Sendable, Equatable {
    public let path: String
    public let bytes: Int64
    public let sha256: String
    public let url: URL
}

extension ISO8601DateFormatter {
    /// The server's times: ISO 8601 UTC, with or without fractions of a second.
    static func server(_ text: String) -> Date? { plain.date(from: text) ?? fractional.date(from: text) }
    // Made once: a formatter is slow to make, and never changed after, so parsing with it is thread-safe.
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()
    nonisolated(unsafe) private static let fractional = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
}

/// Calls and uploads never follow a redirect: the key and the recordings must not go anywhere else.
final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct ServerClient: Sendable {
    public let base: URL
    private let key: String
    private let session: URLSession
    /// The API's calls; uploads and downloads use their own sessions, which carry no key.
    public static let defaultSession = URLSession(configuration: .ephemeral, delegate: NoRedirects.shared, delegateQueue: nil)
    public init(base: URL, key: String, session: URLSession = ServerClient.defaultSession) { self.base = base; self.key = key; self.session = session }

    private static func decoder() -> JSONDecoder { let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase; return decoder }

    /// One call to `/api/v1/<path>`: its status and body, or an error that says what went wrong without repeating a body.
    func call(_ method: String, _ path: String, body: [String: Any]? = nil, authorized: Bool = true, timeout: TimeInterval = 30) async throws -> (Int, Data) {
        var request = URLRequest(url: base.appending(path: "api/v1/" + path))
        request.httpMethod = method; request.timeoutInterval = timeout
        if authorized { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await send(request)
    }
    private func send(_ request: URLRequest) async throws -> (Int, Data) {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: NoRedirects.shared) } catch let error as URLError where error.code == .cancelled { throw CancellationError() } catch { throw ServerError.offline }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw ServerError(status: 401, code: "unauthorized", message: "Your server didn’t accept this key.") }
        return (status, data)
    }
    /// The API's error code and message, or a plain message for a status without one.
    static func failure(_ status: Int, _ data: Data) -> ServerError {
        let error = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
        let code = error?["code"] as? String
        let message = status >= 500 ? "Your server had a problem (HTTP \(status)). Try again shortly."
            : (error?["message"] as? String).map { "Your server refused: \($0)" } ?? "Your server refused the request (HTTP \(status))."
        return ServerError(status: status, code: code, message: message)
    }
    private func decode<T: Decodable>(_ type: T.Type, _ status: Int, _ data: Data, expect: Set<Int> = [200, 201]) throws -> T {
        guard expect.contains(status) else { throw Self.failure(status, data) }
        do { return try Self.decoder().decode(T.self, from: data) } catch { throw ServerError(status: status, code: "invalid", message: "Your server answered in a way Fennec doesn’t understand.") }
    }

    // MARK: Calls

    public func health() async throws -> ServerHealth {
        let (status, data) = try await call("GET", "health", authorized: false, timeout: 10)
        let health = try decode(ServerHealth.self, status, data)
        guard health.format == 1 else { throw ServerError(status: status, code: "format", message: "This server speaks another version of Fennec’s API. Update Fennec or the server.") }
        return health
    }
    /// The user's session, or nil when there is none.
    public func currentSession() async throws -> ServerSession? {
        let (status, data) = try await call("GET", "session")
        if status == 404 { return nil }
        return try decode(ServerSession.self, status, data)
    }
    /// Opens a session with the manifest; nil when the user already has one (`session_exists`).
    public func open(manifest: Data) async throws -> ServerSession? {
        var request = URLRequest(url: base.appending(path: "api/v1/session"))
        request.httpMethod = "POST"; request.timeoutInterval = 120; request.httpBody = manifest
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization"); request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (status, data) = try await send(request)
        if status == 409, Self.failure(status, data).code == "session_exists" { return nil }
        return try decode(ServerSession.self, status, data)
    }
    /// Sends one take's audio: its upload link, the file with exactly the link's headers, then `uploaded` with its
    /// checksum. A take that already arrived is left alone; a stored file that failed the server's check is sent once more.
    public func upload(_ take: SessionUpload, file: URL, uploads: URLSession = .shared) async throws {
        for attempt in 0...1 {
            let (status, data) = try await call("POST", "session/takes/\(take.id)/upload")
            if status == 409, Self.failure(status, data).code == "arrived" { return }
            guard status == 200, let link = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let address = link["url"] as? String,
                  let url = URL(string: address), ServerAddress.allowed(url) else { throw status == 200 ? ServerError(status: status, code: "invalid", message: "Your server gave an upload link Fennec won’t use.") : Self.failure(status, data) }
            var request = URLRequest(url: url)
            request.httpMethod = link["method"] as? String ?? "PUT"; request.timeoutInterval = 120
            for (name, value) in link["headers"] as? [String: String] ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
            let response: URLResponse
            do { (_, response) = try await uploads.upload(for: request, fromFile: file, delegate: NoRedirects.shared) } catch let error as URLError where error.code == .cancelled { throw CancellationError() } catch { throw ServerError.offline }
            let stored = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(stored) else {
                // An expired link or a refused checksum: once more with a fresh link.
                if (400..<500).contains(stored) && attempt == 0 { continue }
                throw ServerError(status: stored, code: "store", message: stored >= 500 ? "Your server’s file store had a problem (HTTP \(stored)). Try again shortly." : "Your server’s file store refused a recording (HTTP \(stored)).")
            }
            let (done, answer) = try await call("POST", "session/takes/\(take.id)/uploaded", body: ["sha256": take.sha256, "bytes": take.bytes])
            if done == 200 { return }
            let error = Self.failure(done, answer)
            if attempt == 0, ["checksum_mismatch", "not_uploaded"].contains(error.code) { continue }
            throw error
        }
    }
    /// A one-time link that opens the session's page signed in.
    public func webLink() async throws -> URL {
        let (status, data) = try await call("POST", "session/web-link")
        guard status == 200 else { throw Self.failure(status, data) }
        guard let address = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["url"] as? String, let url = URL(string: address), ServerAddress.allowed(url) else {
            throw ServerError(status: status, code: "invalid", message: "Your server gave a page link Fennec won’t open.")
        }
        return url
    }
    /// Every pending change, oldest first, page by page.
    public func changes() async throws -> [ServerChange] {
        struct Page: Decodable { let changes: [ServerChange]; let cursor: String? }
        var all: [ServerChange] = [], cursor: String?
        while true {
            var path = "session/changes"
            if let cursor, let escaped = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { path += "?after=\(escaped)" }
            var request = URLRequest(url: URL(string: base.appending(path: "api/v1/").absoluteString + path)!)
            request.timeoutInterval = 30; request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (status, data) = try await send(request)
            let page = try decode(Page.self, status, data, expect: [200])
            if page.changes.isEmpty || page.cursor == nil || page.cursor == cursor { return all + page.changes }
            all += page.changes; cursor = page.cursor
        }
    }
    /// Tells the server what became of these changes, at most 1,000 a call. A session already gone is not an error.
    public func confirm(_ answers: [ChangeAnswer]) async throws {
        for start in stride(from: 0, to: answers.count, by: 1_000) {
            let (status, data) = try await call("POST", "session/changes/confirm", body: ["confirmed": answers[start..<min(answers.count, start + 1_000)].map(\.json)])
            guard status == 200 || status == 404 else { throw Self.failure(status, data) }
        }
    }
    /// Withdraws a take deleted in Fennec, so training doesn't wait for it. A take or session the server no longer has,
    /// and a refusal because training already fixed the takes (`409`), need nothing more.
    public func withdraw(take id: String) async throws {
        let (status, data) = try await call("DELETE", "session/takes/\(id)")
        guard (200..<300).contains(status) || status == 404 || status == 409 else { throw Self.failure(status, data) }
    }
    public func models() async throws -> [ServerModel] {
        let (status, data) = try await call("GET", "session/models")
        guard status == 200 else { throw Self.failure(status, data) }
        guard let list = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["models"] as? [[String: Any]] else { throw ServerError(status: status, code: "invalid", message: "Your server answered in a way Fennec doesn’t understand.") }
        return list.compactMap { item in
            guard let id = item["id"] as? String, let name = item["name"] as? String, let base = item["base"] as? String,
                  let manifest = (item["package"] as? [String: Any])?["manifest"],
                  let json = try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]) else { return nil }
            let wer = item["heldout_wer"] as? [String: Any]
            return try? ServerModel(id: id, name: name, base: base, createdAt: item["created_at"] as? String ?? "", baseWER: wer?["base"] as? Double,
                                    adapterWER: wer?["adapter"] as? Double, confirmed: item["confirmed"] as? Bool ?? false,
                                    heldoutTakes: (item["heldout_takes"] as? [Any])?.compactMap { $0 as? String }, manifestJSON: json)
        }
    }
    /// The model's files with fresh links, checked against its manifest.
    public func download(_ model: ServerModel) async throws -> [ServerFile] {
        let (status, data) = try await call("POST", "session/models/\(model.id)/download")
        guard status == 200 else { throw Self.failure(status, data) }
        let list = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["files"] as? [[String: Any]]) ?? []
        let files = list.compactMap { file -> ServerFile? in
            guard let path = file["path"] as? String, let bytes = (file["bytes"] as? NSNumber)?.int64Value, let sha = file["sha256"] as? String,
                  let address = file["url"] as? String, let url = URL(string: address), ServerAddress.allowed(url) else { return nil }
            return ServerFile(path: path, bytes: bytes, sha256: sha.lowercased(), url: url)
        }
        let expected = model.manifest.files.map { "\($0.path) \($0.bytes) \($0.sha256.lowercased())" }.sorted()
        guard files.count == list.count, files.map({ "\($0.path) \($0.bytes) \($0.sha256)" }).sorted() == expected else {
            throw ServerError(status: status, code: "invalid", message: "The model’s files don’t match its manifest. It was not downloaded.")
        }
        return files
    }
    /// Fennec needs nothing more of this model: it imported it, or the user chose not to.
    public func confirm(model id: String) async throws {
        let (status, data) = try await call("POST", "session/models/\(id)/confirm")
        guard status == 200 || status == 404 else { throw Self.failure(status, data) }
    }
    public func finish() async throws {
        let (status, data) = try await call("POST", "session/finish")
        guard status == 200 else { throw Self.failure(status, data) }
    }
}

// MARK: The session's manifest

/// A take as a session sends it (server spec › Session manifest).
public struct SessionTake: Sendable, Equatable {
    public struct Heard: Sendable, Equatable { public let model: String; public let text: String }
    public let id: String
    public let createdAt: String
    public let text: String
    public let textVersion: String
    /// nil for an approved take; otherwise why it is To check, rewrote or recovered.
    public let toCheck: CheckReason?
    public let reviewed: Bool
    public let transcriptions: [Heard]
    /// The processed WAV, relative to the data folder; nil until it is made.
    public let audio: String?
    public let duration: Double
}

public enum SessionManifest {
    /// The API's limits.
    public static let maxText = 20_000, maxTranscriptions = 16, maxTakes = 20_000, maxAudio: Int64 = 32 << 20, maxBody = 20 << 20, maxSeconds = 3_600.0
    /// The manifest's body and each take's upload. Hashing reads every file, so this runs off the main actor. A take
    /// outside the API's limits (no audio, too long, too large) stays here and is counted in `left`.
    public static func build(_ takes: [SessionTake], root: URL, clientID: String, language: String = "en") throws -> (body: Data, uploads: [SessionUpload], left: Int) {
        var items: [[String: Any]] = [], uploads: [SessionUpload] = [], left = 0
        for take in takes {
            try Task.checkCancellation()
            guard let path = take.audio, take.duration > 0, take.duration <= maxSeconds, take.text.utf16.count <= maxText else { left += 1; continue }
            let file = root.appendingPathComponent(path)
            guard let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value, bytes >= 44, bytes <= maxAudio else { left += 1; continue }
            let sha = try ModelFiles.digest(file)
            items.append([
                "id": take.id, "created_at": take.createdAt, "duration_seconds": take.duration, "text": take.text, "text_version": take.textVersion,
                "state": take.toCheck == nil ? "approved" : "to_review", "to_check": take.toCheck?.rawValue ?? NSNull(), "reviewed": take.reviewed,
                "transcriptions": take.transcriptions.filter { $0.text.utf16.count <= maxText }.prefix(maxTranscriptions).map { ["model": $0.model, "text": $0.text] },
                "audio": ["bytes": bytes, "sha256": sha]
            ])
            uploads.append(SessionUpload(id: take.id, path: path, bytes: bytes, sha256: sha))
        }
        guard !items.isEmpty else { throw FennecError("No dictations are ready to send yet.") }
        guard items.count <= maxTakes else { throw FennecError("A session holds at most \(maxTakes) dictations.") }
        let body = try JSONSerialization.data(withJSONObject: ["format": 1, "client_id": clientID, "language": language, "takes": items] as [String: Any], options: [.sortedKeys])
        guard body.count <= maxBody else { throw FennecError("These dictations are too many for one session.") }
        return (body, uploads, left)
    }
}

// MARK: Downloads

/// A model file downloaded with range requests: a partial file is continued where it stopped, a complete one is checked
/// and kept, and one whose size or SHA-256 doesn't match is deleted. The links come fresh from the server every time.
public final class RangeDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private var written: Int64 = 0
    /// The file's size by its manifest: a server that sends more is stopped before the disk fills.
    private var expected: Int64 = 0
    private var reported: Int64 = 0
    private var failure: Error?
    private let progress: @Sendable (Int64) -> Void
    private init(progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }

    /// Downloads `files` into `folder`, reporting the bytes on disk across all of them.
    public static func fetch(_ files: [ServerFile], into folder: URL, session configuration: URLSessionConfiguration = .ephemeral, progress: @escaping @Sendable (Int64) -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var done: Int64 = 0
        for file in files {
            let target = try ModelFiles.child(file.path, in: folder)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let base = done
            try await fetch(file, to: target, configuration: configuration) { progress(base + $0) }
            done += file.bytes
        }
    }
    static func fetch(_ file: ServerFile, to target: URL, configuration: URLSessionConfiguration, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? -1
        if size > file.bytes { try FileManager.default.removeItem(at: target); size = -1 }
        if size < file.bytes {
            if size < 0 { FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]); size = 0 }
            let download = RangeDownload(progress: progress)
            try await download.run(file.url, to: target, from: size, expected: file.bytes, configuration: configuration)
        }
        progress(file.bytes)
        let final = (try FileManager.default.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value
        guard final == file.bytes, try ModelFiles.digest(target) == file.sha256 else {
            try? FileManager.default.removeItem(at: target)
            throw FennecError("A file of the model didn’t match its checksum. It was deleted; download it again.")
        }
    }
    /// The bytes still to come for `files` in `folder`: what a partial file lacks, and the whole of one that must restart.
    public static func remaining(_ files: [ModelPackage.File], in folder: URL) -> Int64 {
        files.reduce(0) { sum, file in
            let size = (try? ModelFiles.child(file.path, in: folder)).flatMap { (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber)?.int64Value } ?? 0
            return sum + (size > file.bytes ? file.bytes : file.bytes - size)
        }
    }
    private func run(_ url: URL, to target: URL, from offset: Int64, expected: Int64, configuration: URLSessionConfiguration) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        handle = try FileHandle(forWritingTo: target); written = offset; reported = offset; self.expected = expected
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate(); try? handle?.close() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock(); self.continuation = continuation; lock.unlock()
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: { task.cancel() }
    }
    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock(); defer { lock.unlock() }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            // A server that ignores the range sends the whole file: start again from the first byte.
            if status == 200 { try handle?.truncate(atOffset: 0); written = 0 }
            else if status == 206 { try handle?.seek(toOffset: UInt64(written)) }
            else { throw FennecError(status == 403 || status == 404 ? "The model’s download link expired. Try again." : "The model download failed (HTTP \(status)). Try again.") }
            completionHandler(.allow)
        } catch { failure = error; completionHandler(.cancel) }
    }
    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        do {
            guard written + Int64(data.count) <= expected else { throw FennecError("A file of the model is larger than its manifest says. It was not downloaded.") }
            try handle?.write(contentsOf: data); written += Int64(data.count)
        } catch { failure = error; dataTask.cancel() }
        // Progress every 4 MB, not every packet.
        let now = written, report = now - reported >= 4 << 20
        if report { reported = now }
        lock.unlock()
        if report { progress(now) }
    }
    /// Links carry no key; a redirect is followed only to an address the HTTPS-or-this-Mac rule allows, and never with one.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, ServerAddress.allowed(url) else { return completionHandler(nil) }
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(request)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let continuation = self.continuation; self.continuation = nil; let failure = self.failure; lock.unlock()
        try? handle?.synchronize()
        if let failure { continuation?.resume(throwing: failure) }
        else if let error = error as? URLError, error.code == .cancelled { continuation?.resume(throwing: CancellationError()) }
        else if error != nil { continuation?.resume(throwing: ServerError.offline) }
        else { continuation?.resume() }
    }
}

extension Words {
    /// The ranges in `text` of the words that `other` doesn't have in the same place, for marking what differs.
    public static func differing(_ text: String, from other: String) -> [NSRange] {
        let a = tokens(text), b = tokens(other)
        return align(a.map(\.text), b.map(\.text)).compactMap { pair in
            guard let i = pair.reference else { return nil }
            return pair.hypothesis.map { b[$0].text } == a[i].text ? nil : a[i].range
        }
    }
}

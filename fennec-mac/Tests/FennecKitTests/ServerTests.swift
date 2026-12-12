import CryptoKit
import Foundation
import Testing
@testable import Fennec
@testable import FennecKit

/// Fennec server as the app sees it: the API on 127.0.0.1:3211 and the file store's signed links on 127.0.0.1:3900,
/// answered in memory.
private final class FakeServer: URLProtocol, @unchecked Sendable {
    final class State: @unchecked Sendable {
        let lock = NSLock(), id = UUID().uuidString
        var session: [String: Any]?
        var manifest: [String: Any]?
        var stored: [String: Data] = [:]
        var arrived = Set<String>()
        var changes: [[String: Any]] = []
        var confirmed: [String] = []
        /// Each confirmation as sent, by change ID.
        var answers: [String: [String: String]] = [:]
        /// Takes withdrawn, and whether the dataset is frozen so none can be.
        var withdrawn: [String] = []
        var frozen = false
        /// The next `POST /session` opens the session but its reply is lost.
        var loseOpen = false
        var models: [[String: Any]] = []
        var files: [String: Data] = [:]
        var modelsConfirmed: [String] = []
        var deleteOnFinish = false
        var finished = false
        /// The network is down for every request while set.
        var offline = false
        /// Uploads to the store succeed this many times, then the network goes down.
        var puts: Int?
        /// A model file is cut off after this many bytes, once.
        var cut: Int?
        var requests: [String] = []
        /// Every request's host and port, wherever it went.
        var hosts: [String] = []
        /// Paths answered with a 307 to another address.
        var redirects: [String: String] = [:]
        var ranges: [String] = []
        func with<T>(_ work: (State) -> T) -> T { lock.lock(); defer { lock.unlock() }; return work(self) }
    }
    nonisolated(unsafe) static var state = State()
    /// Every test's server by its ID, which its sessions send: a request an earlier test left running lands in its own
    /// server, not in the next test's.
    private static let states = NSLock(), header = "X-Fake-Server"
    nonisolated(unsafe) private static var byID: [String: State] = [:]
    static func reset() -> State { let fresh = State(); states.withLock { byID[fresh.id] = fresh; state = fresh }; return fresh }
    static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeServer.self]; c.httpAdditionalHeaders = [header: states.withLock { state.id }]; return c
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, method = request.httpMethod ?? "GET", body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let state = Self.states.withLock { request.value(forHTTPHeaderField: Self.header).flatMap { Self.byID[$0] } ?? Self.state }
        let reply: (Int, Data, [String: String])? = state.with { s in
            s.requests.append("\(method) \(url.path)"); s.hosts.append("\(url.host() ?? ""):\(url.port ?? 0)")
            if s.offline { return nil }
            if let target = s.redirects[url.path] { return (307, Data(), ["Location": target]) }
            func json(_ status: Int, _ object: Any) -> (Int, Data, [String: String]) { (status, try! JSONSerialization.data(withJSONObject: object), ["Content-Type": "application/json"]) }
            func error(_ status: Int, _ code: String) -> (Int, Data, [String: String]) { json(status, ["error": ["code": code, "message": code]]) }
            let path = url.path
            if url.port == 3900 {
                if path.hasPrefix("/audio/"), method == "PUT" {
                    if let puts = s.puts { if puts == 0 { s.offline = true; return nil }; s.puts = puts - 1 }
                    s.stored[String(path.dropFirst(7))] = body; return (200, Data(), [:])
                }
                guard let data = s.files[path] else { return (404, Data(), [:]) }
                if let range = request.value(forHTTPHeaderField: "Range") {
                    s.ranges.append(range)
                    let start = Int(range.dropFirst(6).dropLast())!
                    return (206, data.subdata(in: start..<data.count), ["Content-Range": "bytes \(start)-\(data.count - 1)/\(data.count)"])
                }
                if let cut = s.cut { s.cut = nil; return (200, data.prefix(cut), ["Content-Length": "\(data.count)", "X-Cut": "1"]) }
                return (200, data, [:])
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fk_test" || path.hasSuffix("/health") else { return error(401, "unauthorized") }
            let route = String(path.dropFirst("/api/v1/".count)), parts = route.split(separator: "/").map(String.init)
            switch (method, route) {
            case ("GET", "health"): return json(200, ["format": 1, "server_version": "0.1.0", "modal": "connected"])
            case ("GET", "session"): return s.session.map { json(200, $0) } ?? error(404, "not_found")
            case ("POST", "session"):
                let manifest = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
                if let session = s.session {
                    // The same send again answers the session it opened.
                    return session["client_id"] as? String == manifest["client_id"] as? String ? json(201, session) : error(409, "session_exists")
                }
                s.manifest = manifest
                s.session = FakeServer.session(sent: (manifest["takes"] as! [Any]).count, client: manifest["client_id"] as! String)
                if s.loseOpen { s.loseOpen = false; return nil }
                return json(201, s.session!)
            case ("POST", "session/web-link"): return json(200, ["url": "http://127.0.0.1:8770/#link=secret", "expires_at": "2026-11-25T10:01:00Z"])
            case ("GET", "session/changes"):
                let pending = url.query?.contains("after") == true ? [] : s.changes.filter { !s.confirmed.contains($0["id"] as! String) }
                return json(200, ["changes": pending, "cursor": "c1"])
            case ("POST", "session/changes/confirm"):
                guard s.session != nil else { return error(404, "not_found") }
                for answer in (try! JSONSerialization.jsonObject(with: body) as! [String: Any])["confirmed"] as! [[String: String]] {
                    s.confirmed.append(answer["id"]!); s.answers[answer["id"]!] = answer
                }
                return json(200, ["format": 1])
            case ("GET", "session/models"): return json(200, ["models": s.models])
            case ("POST", "session/finish"):
                // With everything collected the real server starts deleting at once.
                s.finished = true; s.session?["state"] = s.deleteOnFinish ? "deleting" : "finished"; return json(200, s.session ?? [:])
            case ("DELETE", "session"): s.session = nil; return json(200, ["format": 1, "state": "deleting"])
            default: break
            }
            if method == "DELETE", parts.count == 3, parts[0] == "session", parts[1] == "takes" {
                guard s.session != nil, var manifest = s.manifest, var takes = manifest["takes"] as? [[String: Any]], takes.contains(where: { $0["id"] as? String == parts[2] }) else { return error(404, "not_found") }
                if s.frozen { return error(409, "dataset_frozen") }
                takes.removeAll { $0["id"] as? String == parts[2] }; manifest["takes"] = takes; s.manifest = manifest; s.withdrawn.append(parts[2])
                return json(200, s.session!)
            }
            if parts.count == 4, parts[0] == "session", parts[1] == "takes" {
                let id = parts[2], take = ((s.manifest?["takes"] as? [[String: Any]]) ?? []).first { $0["id"] as? String == id }
                guard let take, let audio = take["audio"] as? [String: Any] else { return error(404, "not_found") }
                if parts[3] == "upload" {
                    if s.arrived.contains(id) { return error(409, "arrived") }
                    return json(200, ["url": "http://127.0.0.1:3900/audio/\(id)", "method": "PUT", "headers": ["x-amz-checksum-sha256": "x"], "expires_at": "2026-11-25T10:05:00Z"])
                }
                guard let data = s.stored[id] else { return error(409, "not_uploaded") }
                guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == audio["sha256"] as? String else { s.stored[id] = nil; return error(422, "checksum_mismatch") }
                s.arrived.insert(id); return json(200, s.session!)
            }
            if parts.count == 4, parts[0] == "session", parts[1] == "models" {
                guard let model = s.models.first(where: { $0["id"] as? String == parts[2] }) else { return error(404, "not_found") }
                if parts[3] == "confirm" { s.modelsConfirmed.append(parts[2]); return json(200, ["format": 1]) }
                let files = (((model["package"] as! [String: Any])["manifest"] as! [String: Any])["files"] as! [[String: Any]]).map { file in
                    file.merging(["url": "http://127.0.0.1:3900/models/\(parts[2])/\(file["path"]!)"]) { $1 }
                }
                return json(200, ["files": files, "expires_at": "2026-11-25T11:00:00Z"])
            }
            return error(404, "not_found")
        }
        guard let reply else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        let response = HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: "HTTP/1.1", headerFields: reply.2)!
        if reply.0 == 307, let target = reply.2["Location"].flatMap(URL.init(string:)) {
            var next = request; next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.1)
        // The connection drops a moment after the bytes that made it.
        if reply.2["X-Cut"] != nil {
            nonisolated(unsafe) let call = self
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { call.client?.urlProtocol(call, didFailWithError: URLError(.networkConnectionLost)) }
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    static func session(sent: Int, arrived: Int = 0, expires: Date = Date().addingTimeInterval(3 * 86_400), changes: Int = 0, models: Int = 0, client: String? = nil) -> [String: Any] {
        ["format": 1, "id": "ses_1", "client_id": client ?? NSNull(), "state": "open", "language": "en", "created_at": "2026-11-25T10:00:00Z", "expires_at": ISO8601DateFormatter().string(from: expires),
         "takes": ["sent": sent, "arrived": arrived, "to_review": 1, "approved": sent - 1, "left_out": 0, "left_to_look_at": 3], "changes_unconfirmed": changes, "runs": [], "models_unconfirmed": models]
    }
    private static func read(_ stream: InputStream) -> Data {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        stream.open(); defer { stream.close() }
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        return data
    }
}

private let base = URL(string: "http://127.0.0.1:3211")!
private func client() -> ServerClient { ServerClient(base: base, key: "fk_test", session: URLSession(configuration: FakeServer.configuration)) }

/// Fennec with the fake server saved as Connect saves it, and a local Whisper to import models of.
@MainActor private final class TrainFixture: DataFixture {
    nonisolated let suite = "fennec-test-\(UUID().uuidString)"
    let defaults: UserDefaults
    let app: Dictation
    private(set) var train: Train!
    var keys = ["fennec-server": "fk_test"]
    init(folder: URL? = nil) throws {
        let root = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)"), store = try Store(root: root)
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(base.absoluteString, forKey: DefaultsKey.serverURL)
        let whisper = Model(id: "whisper-large-v3-turbo", name: "Whisper large-v3-turbo", kind: "local", runtime: "whisper.cpp")
        app = try Dictation(store: store, models: Models(root: root, entries: [whisper], defaults: defaults, prepareAtLaunch: false), defaults: defaults, recorder: FakeCapture())
        super.init(root: root, store: store)
        app.readKey = { [weak self] in self?.keys[$0] }
        relaunch()
    }
    /// A new Train on the same data, as after quitting and opening Fennec again.
    func relaunch() {
        train = Train(dictation: app, defaults: defaults, writeKey: { [weak self] in self?.keys[$0] = $1 }, api: URLSession(configuration: FakeServer.configuration),
                      transfers: URLSession(configuration: FakeServer.configuration), downloads: FakeServer.configuration)
        train.openURL = { _ in }
    }
    override func cleanup() { UserDefaults.standard.removePersistentDomain(forName: suite); super.cleanup() }
    /// What a wait for a model's download says when it times out.
    var stuck: String { "Trouble: \(train.trouble ?? "none"); models: \(train.modelErrors); last requests: \(FakeServer.state.with { $0.requests.suffix(6) })" }
}

@Suite(.serialized) struct ServerTests {
    @Test func onlyHTTPSOrThisMacIsAccepted() throws {
        for good in ["https://fennec.example.com", "https://fennec.example.com:8443/base/", "http://localhost:3211", "http://127.0.0.1:3211", "http://127.8.0.1", "http://[::1]:3211", " http://LOCALHOST:3211/ "] {
            #expect((try? ServerAddress.parse(good)) != nil, "\(good)")
        }
        for bad in ["http://192.168.1.20:3211", "http://fennec.example.com", "http://127.0.0.1.example.com", "http://localhost.example.com", "localhost:3211", "ftp://127.0.0.1",
                    "https://user:secret@fennec.example.com", "http://127.0.0.256", "http://0.0.0.0:3211", "https://fennec.example.com/?a=1", ""] {
            #expect((try? ServerAddress.parse(bad)) == nil, "\(bad)")
        }
        #expect(try ServerAddress.parse("http://127.0.0.1:3211/").absoluteString == "http://127.0.0.1:3211")
    }

    @Test @MainActor func manifestSendsApprovedAndToCheckTakesWithTheirVersions() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let store = data.store
        let approved = try data.dictation([("a", "send the bread"), ("b", "send the red")], final: "Send the red report.")
        let rewrote = try data.dictation([("a", "I will be there around eight tonight"), ("b", "I will be there around eight tonight")], final: "Sorry I can't make it tonight at all")
        let left = try data.dictation([("a", "left out")], final: "Left out.")
        try store.setUse([left.id], .leftOut)
        let (failed, processed) = try data.take()
        _ = try data.transcript(failed, processed, model: "a", text: nil, error: "Timed out")
        try store.markFailed(failed.id, error: "No model answered", noModelAnswered: true)
        let recovered = try data.begin()
        try WAVWriter(destination: store.url(for: recovered.path), sampleRate: 16_000).append([Float](repeating: 0.1, count: 1_600))
        try store.recover()
        sql(data.root, "INSERT INTO reviewed_versions VALUES ('\(approved.id)', '\(try store.textVersions(approved.id)[0])')")

        let takes = try store.sessionTakes()
        #expect(Set(takes.map(\.id)) == [approved.id, rewrote.id, recovered.id])
        let first = try #require(takes.first { $0.id == approved.id })
        #expect(first.toCheck == nil && first.reviewed && first.text == "Send the red report.")
        #expect(first.textVersion == sql(data.root, "SELECT id FROM finals WHERE recording_id = '\(approved.id)'").first!)
        #expect(first.transcriptions == [.init(model: "a", text: "send the bread"), .init(model: "b", text: "send the red")])
        let check = try #require(takes.first { $0.id == rewrote.id })
        #expect(check.toCheck == .rewrote && !check.reviewed)
        let lost = try #require(takes.first { $0.id == recovered.id })
        #expect(lost.toCheck == .recovered && lost.text.isEmpty && lost.textVersion == Store.noText && lost.audio == nil)

        let built = try SessionManifest.build(takes, root: data.root, clientID: "c1")
        #expect(built.left == 1 && built.uploads.count == 2)
        let json = try JSONSerialization.jsonObject(with: built.body) as! [String: Any]
        #expect(json["format"] as? Int == 1 && json["language"] as? String == "en" && json["client_id"] as? String == "c1")
        let items = json["takes"] as! [[String: Any]]
        let item = try #require(items.first { $0["id"] as? String == approved.id })
        #expect(item["state"] as? String == "approved" && item["to_check"] is NSNull && item["reviewed"] as? Bool == true)
        let audio = item["audio"] as! [String: Any], file = try store.url(for: try #require(first.audio))
        #expect(audio["bytes"] as? Int64 == (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! NSNumber).int64Value)
        #expect(audio["sha256"] as? String == SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined())
        #expect(items.first { $0["id"] as? String == rewrote.id }?["state"] as? String == "to_review")
        #expect(items.first { $0["id"] as? String == rewrote.id }?["to_check"] as? String == "rewrote")
    }

    @Test @MainActor func sendingResumesWhereItStoppedAndNeverResendsArrivedTakes() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        for i in 0..<6 { _ = try data.dictation([("a", "take \(i) heard")], final: "Take number \(i) said.") }
        data.app.refreshHistory()
        // The network drops after three takes reach the store.
        server.with { $0.puts = 3 }
        data.train.startSession()
        try await wait { data.train.trouble != nil }
        let before = server.with { $0.arrived }
        #expect(data.train.total == 6 && data.train.sending && before.count <= 3)
        #expect(data.train.trouble == "Your server can’t be reached.")
        #expect(try Set(data.store.sessionUploads().uploads.filter(\.arrived).map(\.id)) == before && data.train.arrived == before.count)

        // Fennec quits and opens again; the server is back.
        server.with { $0.offline = false; $0.puts = nil; $0.requests = [] }
        data.relaunch()
        #expect(data.train.sending)
        await data.train.refresh()
        try await wait { data.train.arrived == 6 }
        let (stored, arrived, requests) = server.with { ($0.stored, $0.arrived, $0.requests) }
        #expect(arrived.count == 6 && stored.count == 6)
        // Only the takes that hadn't arrived were sent again, each once.
        let puts = requests.filter { $0.hasPrefix("PUT /audio/") }.map { String($0.dropFirst("PUT /audio/".count)) }
        #expect(Set(puts) == arrived.subtracting(before) && puts.count == 6 - before.count)
        #expect(requests.filter { $0 == "POST /api/v1/session" }.isEmpty)
    }

    @Test @MainActor func aFailedChecksumIsSentOnceMoreAndArrivedTakesAreLeftAlone() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let take = try data.dictation([("a", "one")], final: "One take.")
        let built = try SessionManifest.build(try data.store.sessionTakes(), root: data.root, clientID: "c1")
        _ = try await client().open(manifest: built.body)
        let file = try data.store.url(for: built.uploads[0].path)
        // The store holds damaged bytes once: the server refuses the checksum and Fennec sends it again.
        server.with { $0.stored[take.id] = Data([1, 2, 3]) }
        try await client().upload(built.uploads[0], file: file, uploads: URLSession(configuration: FakeServer.configuration))
        #expect(server.with { $0.arrived } == [take.id])
        server.with { $0.requests = [] }
        try await client().upload(built.uploads[0], file: file, uploads: URLSession(configuration: FakeServer.configuration))
        #expect(server.with { $0.requests } == ["POST /api/v1/session/takes/\(take.id)/upload"])
    }

    @Test @MainActor func aWebFixAppliesAndWinsOverAnEditInFennecWhichStaysAsAnEarlierText() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let store = data.store
        let take = try data.dictation([("a", "please book the physio for tuesday")], final: "Please book the physio for Tuesday.")
        let version = try store.textVersions(take.id)[0]
        let fix = ServerChange(id: "chg_1", takeId: take.id, baseTextVersion: version, kind: "text", text: "Please book the physio for Thursday.")
        #expect(try store.apply(fix, session: "ses_1"))
        #expect(try data.recording(take.id).finalText == "Please book the physio for Thursday.")
        #expect(try store.textVersions(take.id) == ["chg_1", version])
        // The same change again changes nothing.
        #expect(try store.apply(fix, session: "ses_1"))
        #expect(try store.textVersions(take.id).count == 2)
        #expect(try store.savedChanges(session: "ses_1") == (1, 0))

        // The speaker edits in Fennec; the web's next fix was made from the version before. It wins, and the text
        // edited in Fennec stays as an earlier final.
        try store.editFinal(recordingID: take.id, text: "Please book the physio for Thursday at ten.")
        let edited = try store.textVersions(take.id)[0]
        let next = ServerChange(id: "chg_2", takeId: take.id, baseTextVersion: "chg_1", kind: "text", text: "Please book the physio for Friday.")
        #expect(try store.apply(next, session: "ses_1"))
        #expect(try data.recording(take.id).finalText == "Please book the physio for Friday.")
        #expect(try store.textVersions(take.id) == ["chg_2", edited, "chg_1", version])
        #expect(try store.savedChanges(session: "ses_1") == (2, 1) && store.unconfirmedChanges(session: "ses_1").contains("chg_2"))
        // Approved on the web: the web's text is what was reviewed.
        #expect(try store.apply(ServerChange(id: "chg_3", takeId: take.id, baseTextVersion: "chg_1", kind: "reviewed", textChangeId: "chg_2"), session: "ses_1"))
        #expect(try store.sessionTakes().first { $0.id == take.id }?.reviewed == true)
        #expect(try !store.apply(ServerChange(id: "chg_9", takeId: take.id, baseTextVersion: "chg_2", kind: "flag"), session: "ses_1"))
    }

    @Test @MainActor func anEarlierBuildsQuestionsAndChoicesCarryOver() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let open = try data.dictation([("a", "call mia")], final: "Call Mia.")
        let over = try data.dictation([("a", "send it")], final: "Send it.")
        let kept = try data.dictation([("a", "ring dad")], final: "Ring Dad.")
        // As an earlier build left them: an unanswered question of the session being sent, one of a session that is over,
        // and a choice to keep Fennec's text the server wasn't told of.
        try data.store.prepareSession([SessionUpload(id: open.id, path: "x", bytes: 1, sha256: "x")]); try data.store.adoptSession("ses_2")
        for (id, take, session, state, text) in [("c_open", open.id, "ses_2", "conflict", "Call Mira."), ("c_over", over.id, "ses_1", "conflict", "Send it later."), ("c_kept", kept.id, "ses_1", "kept", nil)] {
            try data.store.run("INSERT INTO server_changes (id, session_id, recording_id, kind, base_text_version, text, at, state) VALUES (?, ?, ?, 'text', 'v', ?, 'now', ?)",
                               [.text(id), .text(session), .text(take), text.map { .text($0) } ?? .null, .text(state)])
        }
        let store = data.store
        try store.migrateConflicts()
        // Again (every launch): nothing more changes.
        try store.migrateConflicts()
        // The open session's question takes the web's text now and waits to be confirmed applied; sent again, it is saved already.
        #expect(try store.recordings().first { $0.id == open.id }?.finalText == "Call Mira." && store.unconfirmedChanges(session: "ses_2") == ["c_open"])
        #expect(try store.apply(ServerChange(id: "c_open", takeId: open.id, baseTextVersion: "v", kind: "text", text: "Call Mira."), session: "ses_2") && store.textVersions(open.id).count == 2)
        // The one of a session that is over takes the web's text, keeping Fennec's as an earlier final, and is told.
        #expect(try store.recordings().first { $0.id == over.id }?.finalText == "Send it later." && store.textVersions(over.id).count == 2)
        // The kept choice is still declined with Fennec's text.
        #expect(try store.unconfirmedChanges(session: "ses_1") == ["c_kept"])
        #expect(try store.answers(["c_kept"]) == [ChangeAnswer(id: "c_kept", kept: .init(text: "Ring Dad.", version: store.textVersions(kept.id)[0]))])
    }

    @Test @MainActor func useAndReviewedAnswerToCheckAndRecoveredTakesGetTheirText() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let store = data.store
        let rewrote = try data.dictation([("a", "I will be there around eight tonight"), ("b", "I will be there around eight tonight")], final: "Sorry I can't make it tonight at all")
        #expect(try data.recording(rewrote.id).toCheck == .rewrote)
        #expect(try store.apply(ServerChange(id: "u1", takeId: rewrote.id, baseTextVersion: "x", kind: "use", use: "left_out"), session: "s"))
        let answered = try data.recording(rewrote.id)
        #expect(answered.use == .leftOut && answered.toCheck == nil)

        let recovered = try data.begin()
        try WAVWriter(destination: store.url(for: recovered.path), sampleRate: 16_000).append([Float](repeating: 0.1, count: 1_600))
        try store.recover()
        #expect(try data.recording(recovered.id).toCheck == .recovered)
        #expect(try store.apply(ServerChange(id: "t1", takeId: recovered.id, baseTextVersion: Store.noText, kind: "text", text: "Found it."), session: "s"))
        #expect(try store.apply(ServerChange(id: "r1", takeId: recovered.id, baseTextVersion: Store.noText, kind: "reviewed", textChangeId: "t1"), session: "s"))
        let found = try data.recording(recovered.id)
        #expect(found.finalText == "Found it." && found.toCheck == nil && found.trains)
        #expect(try store.textVersions(recovered.id) == ["t1"])
        #expect(try store.sessionTakes().first { $0.id == recovered.id }?.reviewed == true)
        // A change for a dictation deleted since is saved as it is, so it can be confirmed.
        try store.deleteConfirmed([recovered.id])
        #expect(try store.apply(ServerChange(id: "t2", takeId: recovered.id, baseTextVersion: "t1", kind: "text", text: "Gone."), session: "s"))
    }

    @Test @MainActor func pullingConfirmsOnlyWhatWasSaved() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let take = try data.dictation([("a", "call mia")], final: "Call Mia.")
        let other = try data.dictation([("a", "send it")], final: "Send it.")
        try data.store.editFinal(recordingID: other.id, text: "Send it now.")
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        let versions = (try data.store.textVersions(take.id)[0], try data.store.textVersions(other.id)[1])
        server.with {
            $0.session = FakeServer.session(sent: 2, arrived: 2, changes: 3)
            $0.changes = [
                ["id": "c_use", "take_id": take.id, "base_text_version": "1", "kind": "use", "use": "left_out", "at": "2026-11-25T10:00:00Z"],
                ["id": "c_text", "take_id": take.id, "base_text_version": versions.0, "kind": "text", "text": "Call Mira.", "at": "2026-11-25T10:01:00Z"],
                ["id": "c_conflict", "take_id": other.id, "base_text_version": versions.1, "kind": "text", "text": "Send it later.", "at": "2026-11-25T10:02:00Z"]
            ]
        }
        await data.train.refresh()
        #expect(server.with { $0.confirmed }.sorted() == ["c_conflict", "c_text", "c_use"])
        #expect(data.train.fixes == (2, 1))
        #expect(try data.recording(take.id).finalText == "Call Mira." && data.recording(take.id).use == .leftOut)
        #expect(try data.recording(other.id).finalText == "Send it later.")
        // Pulled again: nothing new is saved.
        await data.train.refresh()
        #expect(try data.store.textVersions(take.id).count == 2)
        #expect(server.with { $0.confirmed }.count == 3)
    }

    @Test func downloadsResumeWithARangeAndRefuseABadChecksum() async throws {
        let server = FakeServer.reset()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let weights = Data((0..<200_000).map { UInt8($0 % 251) }), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        server.with { $0.files["/models/m1/ggml-model.bin"] = weights; $0.cut = 70_000 }
        let file = ServerFile(path: "ggml-model.bin", bytes: Int64(weights.count), sha256: sha, url: URL(string: "http://127.0.0.1:3900/models/m1/ggml-model.bin")!)
        // The connection drops part-way: what arrived is kept.
        await #expect(throws: ServerError.self) { try await RangeDownload.fetch([file], into: folder, session: FakeServer.configuration) { _ in } }
        let partial = try Data(contentsOf: folder.appendingPathComponent("ggml-model.bin"))
        #expect(partial.count == 70_000)
        try await RangeDownload.fetch([file], into: folder, session: FakeServer.configuration) { _ in }
        #expect(server.with { $0.ranges } == ["bytes=70000-"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("ggml-model.bin")) == weights)

        // Bytes that don't match the checksum are deleted.
        let wrong = ServerFile(path: "other.bin", bytes: Int64(weights.count), sha256: String(repeating: "0", count: 64), url: file.url)
        await #expect(throws: FennecError.self) { try await RangeDownload.fetch([wrong], into: folder, session: FakeServer.configuration) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("other.bin").path))
    }

    @Test @MainActor func aChosenModelIsDownloadedImportedAndConfirmed() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let weights = Data((0..<50_000).map { UInt8($0 % 13) }), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        let manifest: [String: Any] = ["format": 1, "name": "physio-v1", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": weights.count, "sha256": sha]],
                                       "trained_on": ["ses_1"], "heldout_wer": 0.061, "created_at": "2026-11-25T12:00:00Z"]
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with {
            $0.session = FakeServer.session(sent: 1, arrived: 1, models: 1)
            $0.models = [["id": "mod_1", "run_id": "run_1", "name": "physio-v1", "base": "whisper-large-v3-turbo", "heldout_wer": ["base": 0.112, "adapter": 0.061],
                          "created_at": "2026-11-25T12:00:00Z", "confirmed": false, "heldout_takes": [String](), "package": ["manifest": manifest, "files": manifest["files"]!]]]
            $0.files["/models/mod_1/ggml-model.bin"] = weights
        }
        await data.train.refresh()
        let model = try #require(data.train.models.first)
        #expect(model.baseWER == 0.112 && model.adapterWER == 0.061 && model.bytes == 50_000)
        data.train.choose(model)
        // The server hears the confirmation before Fennec notes it.
        try await wait(data.stuck) { data.train.isImported(model) && server.with { $0.modelsConfirmed } == ["mod_1"] && (try? data.store.collectedModel("mod_1"))??.confirmed == true }
        let own = try #require(data.app.models.catalog.first { $0.isOwn })
        #expect(own.name == "physio-v1" && !data.app.models.enabled.contains(own.id))
        let collected = try #require(try data.store.collectedModel("mod_1"))
        #expect(collected.imported && collected.confirmed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: data.root.appendingPathComponent("models").path).filter { $0.hasPrefix(".server-") }.isEmpty)
    }

    @Test @MainActor func aSecondSessionsModelWithATakenNameImportsUnderTheNextFreeOne() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        // An earlier session's "physio-v1" is in Models already, with other files.
        let earlier = data.root.appendingPathComponent("earlier.fennecmodel"), old = Data(repeating: 9, count: 100)
        try FileManager.default.createDirectory(at: earlier, withIntermediateDirectories: true)
        try old.write(to: earlier.appendingPathComponent("ggml-model.bin"))
        try JSONSerialization.data(withJSONObject: ["format": 1, "name": "physio-v1", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "created_at": "2026-11-01T00:00:00Z", "trained_on": ["ses_0"],
                                                    "files": [["path": "ggml-model.bin", "bytes": old.count, "sha256": SHA256.hash(data: old).map { String(format: "%02x", $0) }.joined()]]])
            .write(to: earlier.appendingPathComponent("manifest.json"))
        _ = try await data.app.models.add(earlier)
        let weights = Data((0..<5_000).map { UInt8($0 % 11) }), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        let manifest: [String: Any] = ["format": 1, "name": "physio-v1", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": weights.count, "sha256": sha]],
                                       "trained_on": ["ses_1"], "created_at": "2026-11-25T12:00:00Z"]
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with {
            $0.session = FakeServer.session(sent: 1, arrived: 1, models: 1)
            $0.models = [["id": "mod_1", "run_id": "run_1", "name": "physio-v1", "base": "whisper-large-v3-turbo", "heldout_wer": ["base": 0.1, "adapter": 0.05],
                          "created_at": "2026-11-25T12:00:00Z", "confirmed": false, "heldout_takes": [String](), "package": ["manifest": manifest, "files": manifest["files"]!]]]
            $0.files["/models/mod_1/ggml-model.bin"] = weights
        }
        await data.train.refresh()
        data.train.choose(try #require(data.train.models.first))
        try await wait(data.stuck) { server.with { $0.modelsConfirmed } == ["mod_1"] }
        #expect(Set(data.app.models.packages.map(\.0.name)) == ["physio-v1", "physio-v1 (2)"])
    }

    @Test @MainActor func aModelOfTheVoiceIsComparedOnTheSessionsHeldOutDictations() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        // Two dictations the cloud model in use heard before the model was trained: one held out, one trained on.
        let held = try data.dictation([("A", "send a report")], final: "send the report")
        let trained = try data.dictation([("A", "call me back")], final: "call me back")
        let weights = Data((0..<5_000).map { UInt8($0 % 7) }), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        let manifest: [String: Any] = ["format": 1, "name": "physio-v1", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": weights.count, "sha256": sha]],
                                       "trained_on": ["ses_1"], "heldout_wer": 0.061, "created_at": "2099-01-01T00:00:00Z"]
        func model(_ heldout: [String]?) -> [String: Any] {
            var item: [String: Any] = ["id": "mod_1", "run_id": "run_1", "name": "physio-v1", "base": "whisper-large-v3-turbo", "heldout_wer": ["base": 0.112, "adapter": 0.061],
                                       "created_at": "2099-01-01T00:00:00Z", "confirmed": false, "package": ["manifest": manifest, "files": manifest["files"]!]]
            item["heldout_takes"] = heldout
            return item
        }
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        data.app.quiet = 0
        var heard: [String] = []
        data.app.inferenceOverride = { _, audio, _ in heard.append(audio.lastPathComponent); return Inference(text: "send the report", latency: 0.3) }
        // A server that doesn't know them yet: the model is imported, tried on nothing, and not confirmed.
        server.with {
            $0.session = FakeServer.session(sent: 2, arrived: 2, models: 1)
            $0.models = [model(nil)]
            $0.files["/models/mod_1/ggml-model.bin"] = weights
        }
        await data.train.refresh()
        let listed = try #require(data.train.models.first)
        #expect(listed.heldoutTakes == nil)
        data.train.choose(listed)
        try await wait(data.stuck) { data.train.isImported(listed) }
        try await Task.sleep(for: .milliseconds(100))
        let own = try #require(data.app.models.catalog.first { $0.isOwn })
        #expect(try data.store.heldoutTakes().isEmpty && heard.isEmpty && server.with { $0.modelsConfirmed }.isEmpty)
        #expect(try data.store.modelCatalogID("mod_1") == own.id)

        // A later refresh brings them: they are noted first, then the model is confirmed, and it hears the held-out
        // dictation still in Fennec, once, on its audio. One no longer in Fennec is never noted.
        server.with { $0.models = [model([held.id, "gone"])] }
        await data.train.refresh()
        #expect(data.train.models.first?.heldoutTakes == [held.id, "gone"])
        #expect(try data.store.heldoutTakes() == [own.id: [held.id]] && server.with { $0.modelsConfirmed } == ["mod_1"])
        try await wait { data.app.comparing == nil && heard.count == 1 }
        #expect(try data.store.hasResult(held.id, model: own.id, succeeded: true) && !data.store.hasResult(trained.id, model: own.id, succeeded: false))
        await data.train.refresh()
        try await Task.sleep(for: .milliseconds(50))
        #expect(heard.count == 1)
        // Models compares it with the cloud model on that dictation, though it predates the model.
        let since = data.app.models.own.mapValues(\.created_at)
        let fair = try data.store.scores(models: ["A", own.id], since: since)
        #expect(fair["A"]?.count == 1 && fair[own.id]?.count == 1 && fair[own.id]?.wer == 0 && fair["A"]?.wer == 1.0 / 3)
    }

    @Test @MainActor func heldOutTakesThatArriveDuringADownloadAreNotedBeforeItIsConfirmed() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let held = try data.dictation([("A", "send a report")], final: "send the report")
        let weights = Data((0..<5_000).map { UInt8($0 % 5) }), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        let manifest: [String: Any] = ["format": 1, "name": "physio-v2", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": weights.count, "sha256": sha]],
                                       "trained_on": ["ses_1"], "heldout_wer": 0.061, "created_at": "2099-01-01T00:00:00Z"]
        var item: [String: Any] = ["id": "mod_2", "run_id": "run_2", "name": "physio-v2", "base": "whisper-large-v3-turbo", "heldout_wer": ["base": 0.112, "adapter": 0.061],
                                   "created_at": "2099-01-01T00:00:00Z", "confirmed": false, "package": ["manifest": manifest, "files": manifest["files"]!]]
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        data.app.quiet = 0
        data.app.inferenceOverride = { _, _, _ in Inference(text: "send the report", latency: 0.3) }
        server.with { $0.session = FakeServer.session(sent: 1, arrived: 1, models: 1); $0.models = [item]; $0.files["/models/mod_2/ggml-model.bin"] = weights }
        await data.train.refresh()
        let listed = try #require(data.train.models.first)
        // The list Fennec had said unknown; by the time the download is in, the server knows them.
        item["heldout_takes"] = [held.id]
        server.with { $0.models = [item] }
        data.train.choose(listed)
        try await wait(data.stuck) { server.with { $0.modelsConfirmed } == ["mod_2"] }
        let own = try #require(data.app.models.catalog.first { $0.isOwn })
        #expect(try data.store.heldoutTakes() == [own.id: [held.id]])
        try await wait { (try? data.store.hasResult(held.id, model: own.id, succeeded: true)) == true }
    }

    @Test @MainActor func aModelWithNoListIsComparedOnTheDictationsTheTrainersRuleHeldOut() async throws {
        _ = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let held = try data.dictation([("A", "note number one")], final: "Note number 1: send the report to Ana.")
        let trained = try data.dictation([("A", "please book")], final: "Please book the physio for Thursday at 10 am.")
        // A model imported from the command line, made after both: no server ever listed its held-out takes.
        let weights = Data((0..<4_000).map { UInt8($0 % 3) }), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        let package = data.root.appendingPathComponent("cli.fennecmodel")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try weights.write(to: package.appendingPathComponent("ggml-model.bin"))
        try JSONSerialization.data(withJSONObject: ["format": 1, "name": "cli-v1", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp",
                                                    "files": [["path": "ggml-model.bin", "bytes": weights.count, "sha256": sha]], "trained_on": ["export"],
                                                    "created_at": "2099-01-01T00:00:00+00:00"]).write(to: package.appendingPathComponent("manifest.json"))
        let own = try await data.app.models.add(package)
        data.app.quiet = 0
        data.app.inferenceOverride = { _, _, _ in Inference(text: "note number one send the report to ana", latency: 0.2) }
        data.app.compareHeldout()
        try await wait { (try? data.store.hasResult(held.id, model: own.id, succeeded: true)) == true && data.app.comparing == nil }
        #expect(try !data.store.hasResult(trained.id, model: own.id, succeeded: false))
        let fair = try data.store.scores(models: ["A", own.id], since: data.app.models.own.mapValues(\.created_at))
        #expect(fair[own.id]?.count == 1 && fair[own.id]?.heldout == 1 && fair["A"]?.count == 1)
    }

    @Test @MainActor func modelsAnEarlierBuildCollectedFromASessionThatIsOverAreComparedByTheRule() async throws {
        _ = FakeServer.reset()
        // A store an earlier build left: two models collected from sessions that are over, before Fennec kept their catalog
        // ID or whether a list came; s1's fixes were all confirmed, s2 still has one the server wasn't told of.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        sql(root, """
            CREATE TABLE server_models (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, name TEXT NOT NULL,
                state TEXT NOT NULL CHECK(state IN ('imported','declined')), confirmed INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE server_changes (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, recording_id TEXT NOT NULL, kind TEXT NOT NULL,
                base_text_version TEXT NOT NULL, text TEXT, at TEXT NOT NULL,
                state TEXT NOT NULL CHECK(state IN ('applied','conflict','kept','gone')), confirmed INTEGER NOT NULL DEFAULT 0);
            INSERT INTO server_models VALUES ('mod_1', 's1', 'voice-v1', 'imported', 1), ('mod_2', 's2', 'voice-v2', 'imported', 1);
            INSERT INTO server_changes VALUES ('c1', 's1', 'r1', 'use', 'v', NULL, 'x', 'applied', 1), ('c2', 's2', 'r2', 'text', 'v', NULL, 'x', 'applied', 0);
            """)
        let data = try TrainFixture(folder: root); defer { data.cleanup() }
        #expect(sql(root, "SELECT heldout FROM server_models ORDER BY id") == ["ended", "lost"])
        let held = try data.dictation([("A", "note number one")], final: "Note number 1: send the report to Ana.")
        sql(root, "UPDATE recordings SET created_at = '2026-10-01T00:00:00Z'; UPDATE finals SET created_at = '2026-10-02T00:00:00Z';")
        var own: [Model] = []
        for (name, byte) in [("voice-v1", UInt8(1)), ("voice-v2", UInt8(2))] {
            let weights = Data(repeating: byte, count: 3_000), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
            let package = root.appendingPathComponent("\(name).fennecmodel")
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            try weights.write(to: package.appendingPathComponent("ggml-model.bin"))
            try JSONSerialization.data(withJSONObject: ["format": 1, "name": name, "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp",
                                                        "files": [["path": "ggml-model.bin", "bytes": weights.count, "sha256": sha]], "trained_on": ["fennec-server-s"],
                                                        "created_at": "2026-10-15T00:00:00+00:00"]).write(to: package.appendingPathComponent("manifest.json"))
            own.append(try await data.app.models.add(package))
        }
        data.app.quiet = 0
        data.app.inferenceOverride = { _, _, _ in Inference(text: "note number one send the report to ana", latency: 0.2) }
        // At launch each gets its catalog ID back by name; the ended one is compared by the rule, the lost one never.
        data.train.start()
        try await wait { (try? data.store.hasResult(held.id, model: own[0].id, succeeded: true)) == true && data.app.comparing == nil }
        #expect(try data.store.modelCatalogID("mod_1") == own[0].id && data.store.modelCatalogID("mod_2") == own[1].id)
        #expect(try !data.store.hasResult(held.id, model: own[1].id, succeeded: false))
        #expect(try data.store.heldoutTakes(since: data.app.models.own.mapValues(\.created_at)) == [own[0].id: [held.id]])
    }

    @Test @MainActor func aSessionAboutToExpireWithSomethingUncollectedIsAProblem() async throws {
        let now = Date()
        func session(_ hours: Double, changes: Int = 1, state: String = "open") -> ServerSession {
            ServerSession(id: "s", state: state, createdAt: "", expiresAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(hours * 3_600)),
                          takes: .init(sent: 1, arrived: 1, toReview: 0, approved: 1, leftOut: 0, leftToLookAt: 0), changesUnconfirmed: changes)
        }
        #expect(session(23).expiresSoon(now: now))
        #expect(!session(25).expiresSoon(now: now))
        #expect(!session(2, changes: 0).expiresSoon(now: now))
        #expect(!session(2, state: "deleting").expiresSoon(now: now))

        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with { $0.session = FakeServer.session(sent: 1, arrived: 1, expires: now.addingTimeInterval(3_600), changes: 2) }
        await data.train.refresh()
        #expect(data.app.serverExpiring != nil && Need.all(data.app, microphone: .authorized).contains(.session))
        server.with { $0.session = FakeServer.session(sent: 1, arrived: 1, expires: now.addingTimeInterval(3_600)) }
        await data.train.refresh()
        #expect(data.app.serverExpiring == nil)
        // The server deleted it: its card is a past one, Expired once its deadline passed.
        server.with { $0.session = nil }
        await data.train.refresh()
        #expect(data.train.known == nil && data.train.cards.first?.ending == "ended")
    }

    @Test @MainActor func theFieldsAreCheckedAndConnectSavesThem() async throws {
        _ = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        data.defaults.removeObject(forKey: DefaultsKey.serverURL); data.keys = [:]
        data.relaunch()
        #expect(data.train.client == nil)
        data.train.debounce = .zero
        data.train.address = "http://192.168.1.20:3211"; data.train.key = "fk_test"
        #expect(data.train.checkState == .failed("Use an https:// address, or a server on this Mac."))
        data.train.address = "http://127.0.0.1:3211"; data.train.key = "fk_wrong"
        try await wait { data.train.checkState == .failed("Your server didn’t accept this key.") }
        #expect(data.keys.isEmpty)
        data.train.key = "fk_test"
        try await wait { data.train.checkState == .accepted(modal: true) }
        // Accepted, but only Connect saves.
        #expect(data.keys.isEmpty && data.train.client == nil)
        data.train.connect()
        #expect(data.keys["fennec-server"] == "fk_test" && data.defaults.string(forKey: DefaultsKey.serverURL) == "http://127.0.0.1:3211")
        #expect(data.train.client != nil)
    }

    @Test @MainActor func theSavedKeyIsNeverSentToAnotherAddress() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        data.train.debounce = .zero
        #expect(data.train.key == "fk_test")
        // Another spelling of the same origin keeps the key.
        data.train.address = "http://127.0.0.1:3211/"
        try await wait { data.train.checkState == .accepted(modal: true) }
        #expect(data.train.key == "fk_test")
        // Another host clears it, and nothing is sent there.
        data.train.address = "http://localhost:3211"
        try await Task.sleep(for: .milliseconds(200))
        #expect(data.train.key.isEmpty)
        #expect(data.train.checkState == nil)
        #expect(server.with { $0.hosts }.allSatisfy { !$0.hasPrefix("localhost") })
        // A key typed for the new address is the speaker's to send.
        data.train.key = "fk_test"
        try await wait { data.train.checkState == .accepted(modal: true) }
        data.train.connect()
        #expect(data.defaults.string(forKey: DefaultsKey.serverURL) == "http://localhost:3211")
        // The read Connect started ends here, not in the next test.
        await data.train.refresh()
    }

    @Test @MainActor func aKeyCheckedButNotSavedIsNeverSentToAnotherAddress() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        data.defaults.removeObject(forKey: DefaultsKey.serverURL); data.keys = [:]
        data.relaunch()
        data.train.debounce = .zero
        data.train.address = "http://127.0.0.1:3211"; data.train.key = "fk_test"
        try await wait { data.train.checkState == .accepted(modal: true) }
        // Not connected yet: another address still clears the key that went to this one.
        data.train.address = "http://localhost:3211"
        try await Task.sleep(for: .milliseconds(200))
        #expect(data.train.key.isEmpty && data.train.checkState == nil)
        #expect(server.with { $0.hosts }.allSatisfy { !$0.hasPrefix("localhost") })
    }

    @Test @MainActor func disconnectForgetsTheServerAndConnectingAgainCarriesOnWithTheSession() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with { $0.session = FakeServer.session(sent: 1, arrived: 1, expires: Date().addingTimeInterval(3_600), changes: 2) }
        await data.train.refresh()
        #expect(data.train.session != nil && data.app.serverExpiring != nil)
        data.train.progress = ["mod_1": 0.5]
        data.train.disconnect()
        #expect(data.train.progress.isEmpty)
        #expect(data.train.client == nil && data.keys["fennec-server"]?.isEmpty != false && data.defaults.string(forKey: DefaultsKey.serverURL) == nil)
        #expect(data.app.serverExpiring == nil && !Need.all(data.app, microphone: .authorized).contains(.session))
        // Nothing is asked of the server any more.
        let calls = server.with { $0.hosts.count }
        await data.train.refresh()
        #expect(server.with { $0.hosts.count } == calls)
        // The session is still Fennec's: connecting again reads it.
        #expect(data.defaults.string(forKey: DefaultsKey.serverSession) == "ses_1")
        data.train.debounce = .zero
        data.train.address = "http://127.0.0.1:3211"; data.train.key = "fk_test"
        try await wait { data.train.checkState == .accepted(modal: true) }
        data.train.connect()
        try await wait { data.train.session?.id == "ses_1" }
    }

    @Test @MainActor func theAddressStartsAtThisMacAndAKeyAloneSaysWhatIsMissing() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        data.defaults.removeObject(forKey: DefaultsKey.serverURL)
        data.relaunch()
        #expect(data.train.address == "http://127.0.0.1:3211")
        // With no address, a key says so rather than leaving Continue off without a word.
        data.train.address = ""
        data.train.key = "fk_typed"
        #expect(data.train.checkState == .failed("Enter your server’s address."))
    }

    @Test @MainActor func redirectsNeverTakeTheKeyOrARecordingElsewhere() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let plain = URLSession(configuration: FakeServer.configuration)
        // An API call carrying the key refuses a redirect.
        server.with { $0.redirects["/api/v1/session"] = "http://127.0.0.1:3999/api/v1/session" }
        await #expect(throws: ServerError.self) { _ = try await client().currentSession() }
        #expect(server.with { $0.hosts }.allSatisfy { !$0.hasSuffix(":3999") })
        // So does an upload.
        let take = try data.dictation([("a", "one")], final: "One take.")
        let built = try SessionManifest.build(try data.store.sessionTakes(), root: data.root, clientID: "c1")
        server.with { $0.redirects = [:] }
        _ = try await client().open(manifest: built.body)
        server.with { $0.redirects["/audio/\(take.id)"] = "https://fennec.example.com/audio/\(take.id)" }
        await #expect(throws: ServerError.self) { try await client().upload(built.uploads[0], file: try data.store.url(for: built.uploads[0].path), uploads: plain) }
        #expect(server.with { $0.hosts }.allSatisfy { !$0.hasPrefix("fennec.example.com") } && server.with { $0.stored }.isEmpty)
        // A download follows a redirect only to an address the rule allows.
        let folder = data.root.appendingPathComponent("redirected")
        let weights = Data(repeating: 7, count: 1_000), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        server.with { $0.files["/models/m1/a.bin"] = weights; $0.redirects["/models/m0/a.bin"] = "http://192.168.1.20:3900/models/m1/a.bin" }
        let away = ServerFile(path: "a.bin", bytes: 1_000, sha256: sha, url: URL(string: "http://127.0.0.1:3900/models/m0/a.bin")!)
        await #expect(throws: (any Error).self) { try await RangeDownload.fetch([away], into: folder, session: FakeServer.configuration) { _ in } }
        #expect(server.with { $0.hosts }.allSatisfy { !$0.hasPrefix("192.168.1.20") })
        server.with { $0.redirects["/models/m0/a.bin"] = "http://localhost:3900/models/m1/a.bin" }
        try await RangeDownload.fetch([away], into: folder, session: FakeServer.configuration) { _ in }
        #expect(try Data(contentsOf: folder.appendingPathComponent("a.bin")) == weights)
    }

    @Test func aDownloadLargerThanItsManifestStopsBeforeItIsWritten() async throws {
        let server = FakeServer.reset()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        server.with { $0.files["/models/m1/big.bin"] = Data(repeating: 1, count: 200_000) }
        let file = ServerFile(path: "big.bin", bytes: 1_000, sha256: String(repeating: "0", count: 64), url: URL(string: "http://127.0.0.1:3900/models/m1/big.bin")!)
        do {
            try await RangeDownload.fetch([file], into: folder, session: FakeServer.configuration) { _ in }
            Issue.record("An oversized file was accepted.")
        } catch {
            #expect(error.localizedDescription == "A file of the model is larger than its manifest says. It was not downloaded.")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("big.bin").path)[.size] as? NSNumber)?.int64Value ?? 0
        #expect(size <= 1_000)
    }

    @Test func onlyTheBytesStillToComeNeedDiskSpace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 700).write(to: folder.appendingPathComponent("partial.bin"))
        try Data(count: 300).write(to: folder.appendingPathComponent("done.bin"))
        try Data(count: 900).write(to: folder.appendingPathComponent("restart.bin"))
        let files = [("partial.bin", 1_000), ("done.bin", 300), ("restart.bin", 500), ("missing.bin", 2_000)]
            .map { ModelPackage.File(path: $0.0, bytes: Int64($0.1), sha256: "") }
        // 300 still to come, none, the whole of one that restarts, and all of one not begun.
        #expect(RangeDownload.remaining(files, in: folder) == 300 + 0 + 500 + 2_000)
    }

    @Test @MainActor func aDictationDeletedWhileTheManifestIsMadeIsWithdrawn() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let kept = try data.dictation([("a", "one")], final: "One.")
        let deleted = try data.dictation([("a", "two")], final: "Two.")
        let built = try SessionManifest.build(try data.store.sessionTakes(), root: data.root, clientID: "c1")
        // Deleted after its audio was hashed, before its upload was saved.
        try data.store.deleteConfirmed([deleted.id])
        try data.store.prepareSession(built.uploads)
        #expect(try data.store.sessionUploads().uploads.map(\.id) == [kept.id])
        try data.store.adoptSession("ses_1")
        #expect(try data.store.withdrawals() == [deleted.id])
    }

    @Test func anOlderDatabaseGainsTheServerTablesAndKeepsEveryDictation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var id = ""
        do {
            let data = DataFixture(root: root, store: try Store(root: root))
            id = try data.dictation([("a", "send it")], final: "Send it.").id
        }
        // The database as the release before Fennec server wrote it.
        sql(root, "ALTER TABLE finals DROP COLUMN text_version; DROP TABLE reviewed_versions; DROP TABLE server_takes; DROP TABLE server_changes; DROP TABLE server_models")
        let store = try Store(root: root)
        let final = sql(root, "SELECT id FROM finals WHERE recording_id = '\(id)'")
        #expect(try store.recordings().map(\.finalText) == ["Send it."] && store.transcripts(id).count == 1)
        #expect(try store.textVersions(id) == final.compactMap(\.self))
        #expect(sql(root, "SELECT COUNT(*) FROM server_changes") == ["0"])
    }

    @Test @MainActor func reviewedMarksTheFinalThatResultsInFennec() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let store = data.store
        func reviewed(_ id: String) throws -> Bool { try store.sessionTakes().first { $0.id == id }?.reviewed == true }
        // Approved as sent: the version sent.
        let asSent = try data.dictation([("a", "call mia")], final: "Call Mia.")
        #expect(try store.apply(ServerChange(id: "r1", takeId: asSent.id, baseTextVersion: store.textVersions(asSent.id)[0], kind: "reviewed"), session: "ses_1"))
        #expect(try reviewed(asSent.id))
        // Approved after a fix Fennec applied: the final made from it.
        let fixed = try data.dictation([("a", "send it")], final: "Send it.")
        let sent = try store.textVersions(fixed.id)[0]
        #expect(try store.apply(ServerChange(id: "t2", takeId: fixed.id, baseTextVersion: sent, kind: "text", text: "Send it now."), session: "ses_1"))
        #expect(try store.apply(ServerChange(id: "r2", takeId: fixed.id, baseTextVersion: sent, kind: "reviewed", textChangeId: "t2"), session: "ses_1"))
        #expect(try reviewed(fixed.id))
        // Approved after a fix that replaced a text edited in Fennec: the web's fix is the final reviewed.
        let open = try data.dictation([("a", "ring dad")], final: "Ring Dad.")
        let first = try store.textVersions(open.id)[0]
        try store.editFinal(recordingID: open.id, text: "Ring Dad back.")
        #expect(try store.apply(ServerChange(id: "t4", takeId: open.id, baseTextVersion: first, kind: "text", text: "Ring Dad tonight."), session: "ses_1"))
        #expect(try store.apply(ServerChange(id: "r4", takeId: open.id, baseTextVersion: first, kind: "reviewed", textChangeId: "t4"), session: "ses_1"))
        #expect(try reviewed(open.id) && data.recording(open.id).finalText == "Ring Dad tonight.")
    }

    @Test @MainActor func aWebEditClearsToCheckOnlyOnceApproved() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let store = data.store
        let take = try data.dictation([("a", "I will be there around eight tonight"), ("b", "I will be there around eight tonight")], final: "Sorry I can't make it tonight at all")
        let sent = try store.textVersions(take.id)[0]
        #expect(try store.apply(ServerChange(id: "t1", takeId: take.id, baseTextVersion: sent, kind: "text", text: "I will be there around eight tonight."), session: "ses_1"))
        #expect(try data.recording(take.id).toCheck == .rewrote)
        #expect(try store.apply(ServerChange(id: "r1", takeId: take.id, baseTextVersion: sent, kind: "reviewed", textChangeId: "t1"), session: "ses_1"))
        #expect(try data.recording(take.id).toCheck == nil)
    }

    @Test @MainActor func anEmptyTextChangeIsRefusedNotAConflict() throws {
        let data = try TrainFixture(); defer { data.cleanup() }
        let take = try data.dictation([("a", "call mia")], final: "Call Mia.")
        #expect(try !data.store.apply(ServerChange(id: "t1", takeId: take.id, baseTextVersion: data.store.textVersions(take.id)[0], kind: "text", text: " "), session: "ses_1"))
        #expect(try data.recording(take.id).finalText == "Call Mia." && data.store.unconfirmedChanges(session: "ses_1").isEmpty)
    }

    @Test @MainActor func everyFixIsConfirmedAppliedAndARepeatedChangeIsAnsweredTheSame() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let take = try data.dictation([("a", "call mia")], final: "Call Mia.")
        let other = try data.dictation([("a", "send it")], final: "Send it.")
        let sent = try data.store.textVersions(other.id)[0]
        try data.store.editFinal(recordingID: other.id, text: "Send it now.")
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with {
            $0.session = FakeServer.session(sent: 2, arrived: 2, changes: 2)
            $0.changes = [
                ["id": "c_text", "take_id": take.id, "base_text_version": try! data.store.textVersions(take.id)[0], "kind": "text", "text": "Call Mira.", "at": "2026-11-25T10:01:00Z"],
                ["id": "c_over", "take_id": other.id, "base_text_version": sent, "kind": "text", "text": "Send it later.", "at": "2026-11-25T10:02:00Z"]
            ]
        }
        await data.train.refresh()
        #expect(data.train.session?.takes.leftToLookAt == 3)
        #expect(server.with { $0.answers } == ["c_text": ["id": "c_text", "outcome": "applied"], "c_over": ["id": "c_over", "outcome": "applied"]])
        #expect(try data.recording(other.id).finalText == "Send it later.")
        // Both confirmations were lost: the server sends both again, Fennec saves nothing new and answers the same.
        server.with { $0.confirmed = []; $0.answers = [:] }
        await data.train.refresh()
        #expect(try data.store.textVersions(take.id).count == 2 && data.store.textVersions(other.id).count == 3)
        #expect(server.with { $0.answers["c_text"]?["outcome"] } == "applied" && server.with { $0.answers["c_over"]?["outcome"] } == "applied")
    }

    @Test @MainActor func aLostReplyToOpeningIsRecognisedByItsClientID() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        for i in 0..<3 { _ = try data.dictation([("a", "take \(i)")], final: "Take \(i).") }
        data.app.refreshHistory()
        server.with { $0.loseOpen = true }
        data.train.startSession()
        try await wait { data.train.trouble != nil && !data.train.preparing }
        let client = try #require(data.defaults.string(forKey: DefaultsKey.serverClient))
        #expect(server.with { $0.session?["client_id"] as? String } == client && data.defaults.string(forKey: DefaultsKey.serverSession) == nil)
        // Fennec quits; at the next launch it finds its own session and sends to it.
        data.relaunch()
        await data.train.refresh()
        try await wait { data.train.arrived == 3 }
        #expect(server.with { $0.arrived.count } == 3 && data.defaults.string(forKey: DefaultsKey.serverSession) == "ses_1")
        #expect(server.with { $0.requests.filter { $0 == "POST /api/v1/session" }.count } == 1)

        // Try again after a lost reply also carries on, with the same client ID.
        let again = FakeServer.reset()
        let fresh = try TrainFixture(); defer { fresh.cleanup() }
        _ = try fresh.dictation([("a", "one")], final: "One.")
        fresh.app.refreshHistory()
        again.with { $0.loseOpen = true }
        fresh.train.startSession()
        try await wait { fresh.train.trouble != nil && !fresh.train.preparing }
        fresh.train.tryAgain()
        try await wait { fresh.train.arrived == 1 }
        #expect(again.with { $0.requests.filter { $0 == "POST /api/v1/session" }.count } == 1 && fresh.defaults.string(forKey: DefaultsKey.serverSession) == "ses_1")

        // Someone else's session is not taken for Fennec's.
        let other = FakeServer.reset()
        let third = try TrainFixture(); defer { third.cleanup() }
        _ = try third.dictation([("a", "two")], final: "Two.")
        third.app.refreshHistory()
        other.with { $0.session = FakeServer.session(sent: 1, client: "someone-else") }
        // Shown as started elsewhere, never collected; Start stays off.
        await third.train.refresh()
        #expect(third.train.elsewhere?.id == "ses_1" && third.train.known == nil)
        third.train.startSession()
        #expect(third.train.cards.isEmpty && !third.train.active)
    }

    @Test @MainActor func aSentDictationDeletedInFennecIsWithdrawn() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let takes = try (0..<3).map { i in try data.dictation([("a", "take \(i)")], final: "Take \(i).") }
        data.app.refreshHistory()
        // The server is down after opening, so nothing arrives.
        server.with { $0.puts = 0 }
        data.train.startSession()
        try await wait { data.train.trouble != nil && data.train.total == 3 }
        data.train.pause()
        try data.store.deleteConfirmed([takes[0].id])
        server.with { $0.offline = false; $0.puts = nil }
        data.train.resume()
        try await wait { data.train.arrived == 2 && data.train.total == 2 }
        #expect(server.with { $0.withdrawn } == [takes[0].id] && data.train.trouble == nil)
        #expect(try data.store.withdrawals().isEmpty)
        // Once training fixed the takes, the server can't drop one: no error, and Fennec stops asking.
        server.with { $0.frozen = true }
        try data.store.deleteConfirmed([takes[1].id])
        await data.train.refresh(fresh: true)
        #expect(data.train.trouble == nil && server.with { $0.withdrawn } == [takes[0].id])
        #expect(try data.store.withdrawals().isEmpty)
    }

    @Test @MainActor func aSessionGoneMidSendBecomesAPastCardAndFennecCleansUpOnlyItsOwnState() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let take = try data.dictation([("a", "call mia")], final: "Call Mia.")
        let other = try data.dictation([("a", "send it")], final: "Send it.")
        data.app.refreshHistory()
        server.with { $0.puts = 1 }
        data.train.startSession()
        try await wait { data.train.trouble != nil && data.train.total == 2 }
        data.train.pause()
        // A fix applied, and a model's download stopped part-way.
        let sent = try data.store.textVersions(other.id)[0]
        _ = try data.store.apply(ServerChange(id: "c1", takeId: other.id, baseTextVersion: sent, kind: "text", text: "Send it later."), session: "ses_1")
        let partial = data.root.appendingPathComponent("models/.server-mod_1")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: partial.appendingPathComponent("ggml-model.bin"))
        // The session went on the server.
        server.with { $0.session = nil; $0.offline = false; $0.puts = nil }
        await data.train.refresh()
        #expect(data.train.known == nil && !data.train.active && data.train.trouble == nil && !data.train.sending)
        #expect(try data.store.sessionUploads().uploads.isEmpty && data.defaults.string(forKey: DefaultsKey.serverClient) == nil)
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        // Every dictation stays, and the card is a past one with what was sent and the fix.
        #expect(try data.recording(take.id).finalText == "Call Mia." && data.recording(other.id).finalText == "Send it later.")
        let card = try #require(data.train.cards.first)
        #expect(card.ending == "ended" && card.arrived < card.total && card.total == 2 && card.fixes == 1)
        // Deleting a dictation later doesn't change it.
        try data.store.deleteConfirmed([other.id])
        data.train.loadCards()
        #expect(data.train.cards.first?.fixes == 1)
    }

    @Test @MainActor func aSessionBeingDeletedIsOverAndNeverTakenForFennecs() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        var deleting = FakeServer.session(sent: 3, arrived: 3); deleting["state"] = "deleting"
        // An earlier session still being deleted (its last record waits for its upload links): not Fennec's to collect.
        server.with { $0.session = deleting }
        await data.train.refresh()
        #expect(data.train.session == nil && data.train.elsewhere == nil && data.defaults.string(forKey: DefaultsKey.serverSession) == nil)
        // Fennec's own session, finished; the server starts deleting it at once: Finished, not Ended.
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with { $0.session = FakeServer.session(sent: 1, arrived: 1); $0.deleteOnFinish = true }
        await data.train.refresh()
        #expect(data.train.session?.id == "ses_1")
        data.train.finish()
        try await wait { data.train.known == nil }
        #expect(server.with { $0.finished } && data.train.trouble == nil)
        #expect(data.train.cards.first?.ending == "finished" && data.train.cards.first?.uncollected == false)
    }

    @Test @MainActor func finishNeverDeclinesTheSpeakersModelsAndDeleteNowEndsTheCard() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        func model(_ id: String) -> [String: Any] {
            let manifest: [String: Any] = ["format": 1, "name": id, "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": 10, "sha256": String(repeating: "0", count: 64)]],
                                           "trained_on": ["ses_1"], "created_at": "2026-11-25T12:00:00Z"]
            return ["id": id, "run_id": "r", "name": id, "base": "whisper-large-v3-turbo", "heldout_wer": ["base": 0.1, "adapter": 0.05], "created_at": "2026-11-25T12:00:00Z",
                    "confirmed": false, "heldout_takes": NSNull(), "package": ["manifest": manifest, "files": manifest["files"]!]]
        }
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with { $0.session = FakeServer.session(sent: 1, arrived: 1, models: 2); $0.models = [model("mod_kept"), model("mod_left")]; $0.offline = false }
        await data.train.refresh()
        // The speaker downloads one and stops it: it stays theirs.
        let kept = try #require(data.train.models.first { $0.id == "mod_kept" })
        data.train.choose(kept); data.train.cancelDownload(kept)
        #expect(data.train.lost.map(\.id) == ["mod_left"])
        data.train.finish()
        try await wait { server.with { $0.finished } }
        #expect(server.with { $0.modelsConfirmed } == ["mod_left"])
        // A relaunch remembers the choice, and a stopped download doesn't continue by itself.
        data.relaunch(); await data.train.refresh()
        #expect(data.train.wanted == ["mod_kept": true] && data.train.lost.isEmpty)
        // Delete now: the server deletes it, and the card is a past one, Deleted.
        data.train.deleteNow()
        try await wait { data.train.known == nil }
        #expect(server.with { $0.session } == nil && data.train.cards.first?.ending == "deleted")
        // On a session the server no longer has, Finish sends nothing.
        server.with { $0.finished = false; $0.requests = [] }
        data.train.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!server.with { $0.finished })
    }

    @Test @MainActor func aStartThatNeverOpenedCarriesOnOrIsLetGo() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        _ = try data.dictation([("a", "one")], final: "One.")
        data.app.refreshHistory()
        // Fennec quit while the start was being prepared: its client ID is kept and nothing reached the server.
        data.defaults.set("pending-start", forKey: DefaultsKey.serverClient)
        try data.store.startSession("pending-start", server: "http://127.0.0.1:3211", started: "2026-11-27T10:00:00Z")
        data.relaunch()
        #expect(data.train.active && data.train.cards.first?.id == "pending-start")
        // The next read finds no session and carries the send on.
        await data.train.refresh()
        try await wait { data.train.known == "ses_1" && data.train.arrived == 1 }
        #expect(data.train.cards.first?.id == "ses_1")

        // A start that can't open is let go with Cancel: its card goes, and Start is free again.
        let other = FakeServer.reset()
        let fresh = try TrainFixture(); defer { fresh.cleanup() }
        _ = try fresh.dictation([("a", "two")], final: "Two.")
        fresh.app.refreshHistory()
        other.with { $0.offline = true }
        fresh.train.startSession()
        try await wait { fresh.train.trouble != nil && !fresh.train.preparing }
        fresh.train.cancelStart()
        #expect(!fresh.train.active && fresh.train.cards.isEmpty && fresh.defaults.string(forKey: DefaultsKey.serverClient) == nil)
        _ = server
    }

    @Test func syntheticDictationsAreRecordedAsTheAppRecordsThem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(root: root)
        let counts = try TestDictations.fill(store, items: TestDictations.items(perKind: 1))
        #expect(counts.count == TestDictations.Kind.allCases.count && counts.values.allSatisfy { $0 == 1 })
        let all = try store.recordings()
        #expect(all.count == 10 && all.filter { $0.toCheck == .failed }.count == 1 && all.filter { $0.use == .leftOut }.count == 1)
        // Sent: agreed, second look, wrong final, Bulgarian, training speech, and To check as rewritten and as recovered;
        // the recovered recording has no processed audio until it is sent.
        let takes = try store.sessionTakes()
        #expect(takes.count == 7 && takes.filter { $0.toCheck == .rewrote }.count == 1)
        let recovered = try #require(takes.first { $0.toCheck == .recovered })
        #expect(recovered.audio == nil && recovered.text.isEmpty)
        for take in takes where take.audio != nil {
            let info = try WAVInfo.read(store.url(for: take.audio!))
            #expect(info.sampleRate == 16_000 && info.duration > 1 && (take.transcriptions.count == 3 || take.text.hasPrefix("A gentle")))
        }
        #expect(takes.contains { $0.text.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) } })
    }

    @Test @MainActor func aModelImportedBeforeFennecNotedItIsNotDownloadedAgain() async throws {
        let server = FakeServer.reset()
        let data = try TrainFixture(); defer { data.cleanup() }
        let weights = Data((0..<10_000).map { UInt8($0 % 7) }), sha = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
        let manifest: [String: Any] = ["format": 1, "name": "physio-v1", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [["path": "ggml-model.bin", "bytes": weights.count, "sha256": sha]],
                                       "trained_on": ["ses_1"], "heldout_wer": 0.061, "created_at": "2026-11-25T12:00:00Z"]
        // Fennec imported the package and quit before it noted so.
        let package = data.root.appendingPathComponent("incoming.fennecmodel")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try weights.write(to: package.appendingPathComponent("ggml-model.bin"))
        try JSONSerialization.data(withJSONObject: manifest).write(to: package.appendingPathComponent("manifest.json"))
        _ = try await data.app.models.add(package)
        data.defaults.set("ses_1", forKey: DefaultsKey.serverSession)
        server.with {
            $0.session = FakeServer.session(sent: 1, arrived: 1, models: 1)
            $0.models = [["id": "mod_1", "run_id": "run_1", "name": "physio-v1", "base": "whisper-large-v3-turbo", "heldout_wer": ["base": 0.112, "adapter": 0.061],
                          "created_at": "2026-11-25T12:00:00Z", "confirmed": false, "heldout_takes": [String](), "package": ["manifest": manifest, "files": manifest["files"]!]]]
        }
        await data.train.refresh()
        // The server can't be reached when Fennec notes it: it isn't marked confirmed, and the next refresh confirms it.
        server.with { $0.offline = true }
        data.train.choose(try #require(data.train.models.first))
        try await wait(data.stuck) { (try? data.store.collectedModel("mod_1"))?.imported == true }
        try await Task.sleep(for: .milliseconds(200))
        #expect(try data.store.collectedModel("mod_1").map { $0.imported && !$0.confirmed } == true)
        server.with { $0.offline = false }
        await data.train.refresh()
        try await wait(data.stuck) { server.with { $0.modelsConfirmed } == ["mod_1"] }
        #expect(try data.store.collectedModel("mod_1")?.confirmed == true && data.train.modelErrors.isEmpty)
        #expect(server.with { $0.requests }.allSatisfy { !$0.contains("/download") } && data.app.models.packages.count == 1)
    }

}

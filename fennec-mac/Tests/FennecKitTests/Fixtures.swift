import Foundation
import SQLite3
import Testing
@testable import Fennec
@testable import FennecKit

/// A store in a temporary folder, and the dictations tests build in it.
class DataFixture {
    let root: URL
    let store: Store
    init(root: URL, store: Store) { self.root = root; self.store = store }
    convenience init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)")) throws {
        self.init(root: root, store: try Store(root: root))
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
    /// A recording begun, its audio not yet written.
    func begin() throws -> Recording { try store.beginRecording(microphone: Microphone(uid: "mic", name: "Mic"), targetName: "Editor", targetBundleID: "editor") }
    /// A dictation, or with `parent` a say-it-again clip of it as builds before Design 2.0 recorded them.
    func take(parent: String? = nil) throws -> (Recording, Int64) {
        let take = try store.beginRecording(microphone: Microphone(uid: "same-uid", name: "Mic"), targetName: "Editor", targetBundleID: "editor")
        if let parent { sql(root, "UPDATE recordings SET parent_recording_id = '\(parent)' WHERE id = '\(take.id)'") }
        let raw = try store.url(for: take.path), writer = try WAVWriter(destination: raw, sampleRate: 16_000)
        try writer.append([Float](repeating: 0.2, count: 3200)); try store.finishRecording(take.id, info: writer.finish())
        let path = take.path.replacingOccurrences(of: ".wav", with: ".processed.wav")
        let result = try AudioProcessor.process(raw: raw, destination: store.url(for: path))
        return (take, try store.addProcessed(recordingID: take.id, path: path, result: result))
    }
    func transcript(_ take: Recording, _ processed: Int64, model: String, text: String?, error: String? = nil) throws -> Int64 {
        try store.addTranscript(recordingID: take.id, processedID: processed, model: model, text: text, error: error, startedAt: "2026-10-16T00:00:00Z", latency: 2, cost: 0.1, raw: "{\"text\":\"retained\"}")
    }
    func approve(_ take: Recording, _ input: Int64, text: String) throws {
        let guess = try store.addConsolidation(recordingID: take.id, inputs: [input], method: "consensus", version: "consolidation-v1", result: Inference(text: text, latency: 1), error: nil)
        _ = try store.approve(recordingID: take.id, consolidationID: guess, text: text)
    }
    /// A dictation the given models heard, approved with `final` from a guess of the first one's text.
    func dictation(_ heard: [(String, String)], final: String, guess: String? = nil) throws -> Recording {
        let (take, processed) = try take()
        let ids = try heard.map { try transcript(take, processed, model: $0.0, text: $0.1) }
        let consolidation = try store.addConsolidation(recordingID: take.id, inputs: ids, method: "openai", version: "consolidation-v2", result: Inference(text: guess ?? heard[0].1, latency: 0.5), error: nil)
        _ = try store.approve(recordingID: take.id, consolidationID: consolidation, text: final)
        return try store.recordings().first { $0.id == take.id }!
    }
    func recording(_ id: String) throws -> Recording { try store.recordings().first { $0.id == id }! }
    /// A guess-again or say-it-again request as builds before Design 2.0 logged it.
    func addCorrection(_ id: String, _ event: Correction) throws {
        let json = String(data: try JSONEncoder().encode(event), encoding: .utf8)!.replacingOccurrences(of: "'", with: "''")
        sql(root, "INSERT INTO corrections (recording_id, event, created_at) VALUES ('\(id)', '\(json)', '2026-10-16T00:00:00Z')")
    }
}

/// Runs SQL on a store's database beside the open store, for states the app's own calls can't make (old rows and
/// schemas, dates), and returns the first column of each row it selects.
@discardableResult func sql(_ root: URL, _ statements: String) -> [String?] {
    var db: OpaquePointer?, rows: [String?] = []
    #expect(sqlite3_open(root.appendingPathComponent("fennec.db").path, &db) == SQLITE_OK)
    let status = withUnsafeMutablePointer(to: &rows) {
        sqlite3_exec(db, statements, { rows, _, values, _ in rows!.assumingMemoryBound(to: [String?].self).pointee.append(values![0].map { String(cString: $0) }); return 0 }, $0, nil)
    }
    #expect(status == SQLITE_OK, "\(String(cString: sqlite3_errmsg(db)))")
    sqlite3_close(db)
    return rows
}

/// Fennec on a temporary store with its own preferences: the given cloud models, ready, and `local` ones on this Mac,
/// heard through a fake microphone.
@MainActor class AppFixture: DataFixture {
    nonisolated let suite = "fennec-test-\(UUID().uuidString)"
    let defaults: UserDefaults
    let app: Dictation
    init(cloud: [String], local: [String] = [], capture: FakeCapture = FakeCapture()) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("fennec-test-\(UUID().uuidString)"), store = try Store(root: root)
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(false, forKey: DefaultsKey.soundCues)
        let entries = cloud.map { Model(id: $0, name: $0.capitalized, kind: "cloud", provider: "test-fennec", model: $0, pricePerMinute: 0.004) } + local.map { Model(id: $0, name: $0.capitalized, kind: "local") }
        let models = try Models(root: root, entries: entries, defaults: defaults, prepareAtLaunch: false)
        for id in cloud { models.states[id] = "Ready" }
        app = try Dictation(store: store, models: models, defaults: defaults, recorder: capture)
        super.init(root: root, store: store)
    }
    override func cleanup() { UserDefaults.standard.removePersistentDomain(forName: suite); super.cleanup() }
    func model(_ id: String) -> Model { app.models.catalog.first { $0.id == id }! }
}

/// A microphone that hears a fifth of a second at `amplitude`, or is refused when not `allowed`.
@MainActor final class FakeCapture: AudioCapture {
    private var writer: WAVWriter?
    var amplitude: Float = 0.2
    var allowed = true
    func requestAccess() async -> Bool { allowed }
    func microphone() throws -> Microphone { Microphone(uid: "test-capture", name: "Synthetic microphone") }
    func start(destination: URL, inputUID: String, onLevel: @escaping @Sendable (CaptureLevel) -> Void, onError: @escaping @Sendable (String) -> Void) throws {
        let writer = try WAVWriter(destination: destination, sampleRate: 16000)
        try writer.append([Float](repeating: amplitude, count: 3200)); self.writer = writer
        onLevel(CaptureLevel(db: -14, elapsed: 0.2))
    }
    func stop() throws -> WAVInfo? { let writer = self.writer; self.writer = nil; return try writer?.finish() }
}

/// Waits up to 30 seconds for `predicate`: a busy CI runner is far slower than a Mac at a desk. A timeout names the
/// line that waited and `state`, what the test saw then.
@MainActor func wait(_ state: @autoclosure () -> String = "", file: String = #fileID, line: Int = #line, _ predicate: () async -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(30)
    while ContinuousClock.now < end { if await predicate() { return }; try await Task.sleep(for: .milliseconds(10)) }
    if await predicate() { return }
    throw FennecError("Timed out waiting at \(file):\(line). \(state())")
}

let phrases = [
    TestPhrase(id: "p1", category: "prose", text: "Send the red report tomorrow.", spokenHint: nil),
    TestPhrase(id: "p2", category: "names", text: "Call Mia about Friday please.", spokenHint: nil),
    TestPhrase(id: "p3", category: "question", text: "What time does it close?", spokenHint: nil)
]
/// The one benchmark model the fixture catalog has; it is never ready, so it stays out of evaluation.
let benchmark = "openrouter:mai-transcribe-2"

/// Setup, the voice test, training speech and Tune with fake models that hear the three `phrases`.
@MainActor final class SetupFixture: AppFixture {
    // What each fake model hears per phrase. Best and Twin make the same mistake;
    // Diverse gets that word right but misses another; Bad is far worse; Flaky fails.
    static let heard: [String: [String: String]] = [
        "best": ["p1": "Send the bread report tomorrow.", "p2": "Call Mia about Friday please.", "p3": "What time does it close?"],
        "twin": ["p1": "Send the bread report tomorrow.", "p2": "Call Mia about Friday please.", "p3": "What time does it close?"],
        "diverse": ["p1": "Send the red report tomorrow.", "p2": "Call Mira about Friday please.", "p3": "What time does it close?"],
        "bad": ["p1": "Sent a bed rapport today.", "p2": "Cool me a boat Friday.", "p3": "What thyme dust it clothes?"]
    ]
    private(set) var voiceTest: VoiceTest!
    var attempts: [String: Int] = [:]
    /// Requests wait while held, each of `passes` letting one go on; failing models throw.
    var held = false
    var passes = 0
    var failing: Set<String> = ["flaky"]
    /// Models whose requests can't reach OpenRouter (a network error, not a model failure).
    var offline: Set<String> = []
    /// Models whose requests OpenRouter refuses for want of credit (HTTP 402).
    var noCredit: Set<String> = []
    /// "model phrase" pairs whose requests wait while listed, as a slow model does.
    var slow: Set<String> = []
    /// Every request, as "model phrase", in the order sent.
    var sent: [String] = []
    init() throws {
        try super.init(cloud: ["best", "twin", "diverse", "bad", "flaky", benchmark])
        app.models.states[benchmark] = "Needs key"
        // Twin is another version of best: they share a family.
        app.models.catalog[1].family = "best"
        voiceTest = try VoiceTest(dictation: app, defaults: defaults, recorder: FakeCapture(), phrases: phrases)
        // A request can outlive its test: it finds the fixture gone and stops, and never holds it over a wait.
        app.inferenceOverride = { [weak self] model, audio, _ in
            guard let phrase = try self?.asked(model, audio) else { throw CancellationError() }
            while self?.held == true, self?.passes == 0 { try await Task.sleep(for: .milliseconds(10)) }
            try self?.refuse(model)
            while self?.slow.contains("\(model.id) \(phrase.id)") == true { try await Task.sleep(for: .milliseconds(10)) }
            return Inference(text: Self.heard[model.id]![phrase.id]!, latency: ["best": 0.1, "twin": 0.2, "diverse": 0.3][model.id] ?? 0.5, cost: 0.001)
        }
    }
    /// Notes a request and says which phrase its take is of.
    private func asked(_ model: Model, _ audio: URL) throws -> TestPhrase {
        attempts[model.id, default: 0] += 1
        let take = String(audio.lastPathComponent.prefix { $0 != "." })
        let reference = try store.recordings(includeTestSets: true).first { $0.id == take }?.finalText
        guard let phrase = phrases.first(where: { $0.text == reference }) else { throw FennecError("Unknown test take") }
        sent.append("\(model.id) \(phrase.id)")
        return phrase
    }
    /// A held request let go takes its pass; a model that is offline, out of credit or failing throws.
    private func refuse(_ model: Model) throws {
        if held { passes -= 1 }
        if offline.contains(model.id) { throw URLError(.notConnectedToInternet) }
        if noCredit.contains(model.id) { throw ProviderStatus(code: 402) }
        guard !failing.contains(model.id) else { throw FennecError("Provider unavailable") }
    }
    /// The models' deadline passes when `expired` is set, not by the clock: on a busy runner a second can pass before a
    /// model that answers at once is heard.
    var expired = false
    func deadlineByHand() {
        app.openRouter = OpenRouterLimit(sleep: { @MainActor [weak self] _ in while self?.expired == false { try await Task.sleep(for: .milliseconds(10)) } })
    }
    /// Keeps the next take and lets the deadline pass once the models that answer have: `answers` results in the set.
    func keepPastDeadline(answers: Int) async throws {
        func results() -> Int? { try? store.testResults(set: voiceTest.setID!).reduce(0) { $0 + $1.results.count } }
        expired = false
        try await recordAndKeep()
        try await wait { results() == answers }
        expired = true
        try await wait { results() == answers + 1 }
    }
    func recordAndKeep() async throws {
        voiceTest.record()
        try await wait { voiceTest.take == .recording }
        voiceTest.stop()
        guard case .review = voiceTest.take else { throw FennecError("The take was not ready for review.") }
        voiceTest.keep()
    }
}

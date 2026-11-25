import Foundation
import SQLite3

extension Store {
    /// Per take, the models that answered or failed on its latest processed audio; with `succeeded`, only an answer counts.
    public func resulted(_ ids: [String], succeeded: Bool) throws -> [String: Set<String>] {
        try latestResults(ids).mapValues { Set($0.filter { !succeeded || $0.status == .ok }.map(\.model)) }
    }
    /// Whether `model` answered or failed on the take's latest processed audio; with `succeeded`, only an answer counts.
    public func hasResult(_ id: String, model: String, succeeded: Bool) throws -> Bool { try resulted([id], succeeded: succeeded)[id]?.contains(model) == true }
    /// Per take, each model's results on its latest processed audio, newest first; the text only of an answer.
    private func latestResults(_ ids: [String]) throws -> [String: [(model: String, text: String?, latency: Double, status: Transcript.Status?)]] {
        Dictionary(grouping: try query("""
            SELECT t.recording_id, t.model_id, CASE WHEN t.status = 'ok' THEN t.text END, t.latency, t.status FROM transcriptions t
            JOIN (SELECT recording_id, MAX(id) AS id FROM processed_audio WHERE recording_id IN (SELECT value FROM json_each(?)) GROUP BY recording_id) p
            ON t.recording_id = p.recording_id AND t.processed_audio_id = p.id ORDER BY t.id DESC
            """, [try Self.each(ids)]) { (take: Self.string($0, 0), result: (model: Self.string($0, 1), text: Self.optionalString($0, 2), latency: sqlite3_column_double($0, 3), status: Transcript.Status(rawValue: Self.string($0, 4)))) },
                   by: \.take).mapValues { $0.map(\.result) }
    }

    public func testSets() throws -> [TestSet] {
        let count = try recordings().filter(\.scores).count
        return [TestSet(id: TestSet.dictationsID, count: count)] + (try query("""
            SELECT s.id, COUNT(r.id) FROM accuracy_sets s
            LEFT JOIN accuracy_items a ON a.set_id = s.id
            LEFT JOIN recordings r ON r.id = a.recording_id AND r.status = 'approved'
            GROUP BY s.id ORDER BY s.name, s.id
            """) { TestSet(id: Self.string($0, 0), count: Int(sqlite3_column_int64($0, 1))) })
    }

    public func testRecordings(sets: Set<String>) throws -> [Recording] {
        let memberships = Dictionary(uniqueKeysWithValues: try query("SELECT recording_id, set_id FROM accuracy_items") { (Self.string($0, 0), Self.string($0, 1)) })
        return try recordings(includeTestSets: true).filter {
            guard let set = memberships[$0.id] else { return $0.scores && sets.contains(TestSet.dictationsID) }
            return $0.status == .approved && $0.finalText != nil && sets.contains(set)
        }
    }

    // A test set recorded in Fennec, such as Setup's voice test. Each take is
    // registered as it starts, so it is never a dictation.
    // Its source ID is `<phrase ID>/<recording ID>`.
    public func createRecordedSet(name: String, phrases: [TestPhrase]) throws -> String {
        let id = UUID().uuidString
        let manifest: [String: Any] = ["format": 1, "kind": "fennec-recorded-test-set", "id": id, "name": name, "created_at": now(),
                                       "phrases": try JSONSerialization.jsonObject(with: JSONEncoder().encode(phrases))]
        try run("INSERT INTO accuracy_sets VALUES (?, ?, ?)", [.text(id), .text(name),
                .text(String(decoding: try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]), as: UTF8.self))])
        return id
    }

    public func beginTestTake(set: String, phrase: TestPhrase, microphone: Microphone) throws -> Recording {
        guard let name = try query("SELECT name FROM accuracy_sets WHERE id = ?", [.text(set)], row: { Self.string($0, 0) }).first else { throw FennecError("The test set no longer exists.") }
        return try transaction {
            let take = try beginRecording(microphone: microphone, targetName: name, targetBundleID: "")
            try run("INSERT INTO accuracy_items VALUES (?, ?, ?, ?, ?)",
                    [.text(take.id), .text(set), .text("\(phrase.id)/\(take.id)"), .text(phrase.text), .text(phrase.category)])
            try run("UPDATE recordings SET use = 'left_out' WHERE id = ?", [.text(take.id)])
            return take
        }
    }

    /// The phrases a set recorded in Fennec was created with, or nil for a set made before they were stored.
    public func recordedSetPhrases(_ set: String) throws -> [TestPhrase]? {
        guard let manifest = try query("SELECT manifest FROM accuracy_sets WHERE id = ?", [.text(set)], row: { Self.string($0, 0) }).first,
              let object = try JSONSerialization.jsonObject(with: Data(manifest.utf8)) as? [String: Any],
              object["kind"] as? String == "fennec-recorded-test-set", let phrases = object["phrases"] else { return nil }
        return try TestPhrase.read(JSONSerialization.data(withJSONObject: phrases))
    }

    /// One kept take per phrase: an earlier kept take of the same phrase is
    /// marked rejected (cancelled). Its audio and results are kept.
    public func keepTestTake(_ id: String) throws {
        guard let (set, phrase) = try query("""
            SELECT a.set_id, \(Self.phrase) FROM accuracy_items a JOIN recordings r ON r.id = a.recording_id
            WHERE a.recording_id = ? AND instr(a.source_id, '/') > 0 AND r.finished_at IS NOT NULL
            """, [.text(id)], row: { (Self.string($0, 0), Self.string($0, 1)) }).first else { throw FennecError("Only a finished test take can be kept.") }
        try transaction {
            try run("""
                UPDATE recordings SET status = 'cancelled' WHERE status = 'approved' AND id != ?
                AND id IN (SELECT recording_id FROM accuracy_items a WHERE a.set_id = ? AND \(Self.phrase) = ?)
                """, [.text(id), .text(set), .text(phrase)])
            try run("UPDATE recordings SET status = 'approved' WHERE id = ?", [.text(id)])
        }
    }

    /// Undo of Keep: the take is set aside again (cancelled), its audio and results kept, until it is kept again.
    public func unkeepTestTake(_ id: String) throws {
        try run("UPDATE recordings SET status = 'cancelled' WHERE id = ? AND id IN (SELECT recording_id FROM accuracy_items WHERE instr(source_id, '/') > 0)", [.text(id)])
    }

    /// What every request on a set's takes has cost, as the providers billed it.
    public func cost(set: String) throws -> Double {
        try query("SELECT COALESCE(SUM(t.cost), 0) FROM transcriptions t JOIN accuracy_items a ON a.recording_id = t.recording_id WHERE a.set_id = ?", [.text(set)]) { sqlite3_column_double($0, 0) }.first ?? 0
    }

    /// Phrase ID → kept take for a test set recorded in Fennec.
    public func keptTestTakes(set: String) throws -> [String: String] {
        Dictionary(try query("""
            SELECT \(Self.phrase), a.recording_id FROM accuracy_items a JOIN recordings r ON r.id = a.recording_id
            WHERE a.set_id = ? AND instr(a.source_id, '/') > 0 AND r.status = 'approved'
            """, [.text(set)]) { (Self.string($0, 0), Self.string($0, 1)) }) { $1 }
    }
    private static let phrase = "substr(a.source_id, 1, instr(a.source_id, '/') - 1)"

    /// Every model's latest result on each take's latest processed audio. A later
    /// failure does not hide an earlier success.
    public func testResults(set: String) throws -> [TestResults.Take] { try testResults(testRecordings(sets: [set])) }
    public func testResults(_ takes: [Recording]) throws -> [TestResults.Take] {
        let latest = try latestResults(takes.map(\.id))
        return takes.map { take in
            var results: [String: TestResults.Result] = [:]
            for (model, text, latency, status) in latest[take.id] ?? [] {
                if results[model] == nil || (text != nil && results[model]?.text == nil) { results[model] = .init(text: text, latency: latency, unreachable: status == .unreachable, timedOut: status == .timeout) }
            }
            return TestResults.Take(id: take.id, reference: take.finalText!, results: results)
        }
    }

    /// The guess shown in review, scored like a model.
    public static let guess = "LLM guess"
    /// Words wrong per model on `sets` (spec › Scoring), each take against its reference. Fair: only takes where every
    /// model succeeded, and for a model with a `since` (the speaker's own, its `created_at`) only takes recorded after
    /// it. `Store.guess`, the guess shown in review, is scored on that same set without narrowing it; its `totals` are
    /// when it reached the speaker: the slowest of the transcripts it was made from, plus the LLM. Not fair: each model on every take it heard
    /// after its `since`.
    public func scores(models: [String], fair: Bool = true, sets: Set<String> = [TestSet.dictationsID], since: [String: String] = [:]) throws -> [String: Score] {
        let takes = try testRecordings(sets: sets), ids = takes.map(\.id)
        let heard = models.filter { $0 != Self.guess }
        var scores = Dictionary(uniqueKeysWithValues: models.map { ($0, Score()) })
        // The guess shown in review on each take, and its own inputs, whose slowest answer came before the LLM's.
        var shown: [String: (text: String, latency: Double, inputs: [Int64])] = [:]
        for (id, text, latency, inputs) in try query("""
            SELECT f.recording_id, c.text, c.latency, c.input_transcription_ids FROM finals f JOIN consolidations c ON c.id = f.consolidation_id
            WHERE f.recording_id IN (SELECT value FROM json_each(?)) AND c.status = 'ok' ORDER BY f.id DESC
            """, [try Self.each(ids)], row: { (Self.string($0, 0), Self.string($0, 1), sqlite3_column_double($0, 2), Self.string($0, 3)) }) where shown[id] == nil {
            shown[id] = (text, latency, (try? JSONDecoder().decode([Int64].self, from: Data(inputs.utf8))) ?? [])
        }
        let inputLatency = Dictionary(try query("SELECT id, latency FROM transcriptions WHERE id IN (SELECT value FROM json_each(?))", [try Self.each(shown.values.flatMap(\.inputs))]) {
            (sqlite3_column_int64($0, 0), sqlite3_column_double($0, 1))
        }) { $1 }
        let latest = try latestResults(ids)
        for take in takes {
            var results: [String: (text: String, latency: Double)] = [:]
            for case let (model, text?, latency, _) in latest[take.id] ?? [] where results[model] == nil { results[model] = (text, latency) }
            // When the guess reached the speaker: its own inputs' slowest answer, then the LLM.
            var reached: Double?
            if let shown = shown[take.id] {
                results[Self.guess] = (shown.text, shown.latency)
                reached = shown.latency + (shown.inputs.compactMap { inputLatency[$0] }.max() ?? 0)
            }
            func after(_ model: String) -> Bool { take.createdAt >= since[model] ?? "" }
            if fair, !heard.allSatisfy({ results[$0] != nil && after($0) }) { continue }
            for model in models where after(model) {
                if let result = results[model] { scores[model]?.add(reference: take.finalText!, hypothesis: result.text, latency: result.latency) }
            }
            if fair, let reached, models.contains(Self.guess) { scores[Self.guess]?.totals.append(reached) }
        }
        return scores
    }

    /// What combining with `method` costs per minute of dictation, as the provider billed it over the recordings it
    /// combined; nil before any.
    public func combiningCost(method: String) throws -> Double? {
        try query("""
            SELECT SUM(c.cost) * 60 / SUM(r.duration) FROM consolidations c JOIN recordings r ON r.id = c.recording_id
            WHERE c.method = ? AND c.status = 'ok' AND r.duration > 0
            """, [.text(method)]) {
            sqlite3_column_type($0, 0) == SQLITE_NULL ? nil : sqlite3_column_double($0, 0)
        }.first ?? nil
    }

    /// Words you had to fix (spec › Scoring): the guess shown in review against the final text over the approved
    /// dictations of the last `days` (not Left out, not to check), and the best single model on the same dictations:
    /// the one with the fewest words wrong among those that succeeded on every one of them.
    public func wordsFixed(days: Int = 30) throws -> (fixed: Score, best: (model: String, score: Score)?) {
        let cutoff = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(days) * 86_400))
        var fixed = Score(), models: [String: Score]?
        let takes = try testRecordings(sets: [TestSet.dictationsID]).filter { $0.createdAt >= cutoff }
        let latest = try latestResults(takes.map(\.id))
        for take in takes {
            guard let guess = take.guess, let final = take.finalText else { continue }
            fixed.add(reference: final, hypothesis: guess, latency: 0)
            var heard: [String: Score] = [:]
            for case let (model, text?, latency, _) in latest[take.id] ?? [] where heard[model] == nil && (models == nil || models?[model] != nil) {
                var score = models?[model] ?? Score(); score.add(reference: final, hypothesis: text, latency: latency); heard[model] = score
            }
            models = heard
        }
        let best = models?.min { ($0.value.wer ?? .infinity, $0.key) < ($1.value.wer ?? .infinity, $1.key) }
        return (fixed, best.map { ($0.key, $0.value) })
    }
}

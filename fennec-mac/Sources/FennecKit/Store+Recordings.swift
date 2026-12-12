import Foundation
import SQLite3

extension Store {
    /// `language`: the dictation language, or a voice test take's set's; training speech is English.
    public func beginRecording(microphone: Microphone, targetName: String, targetBundleID: String, language: String = Language.english) throws -> Recording {
        let id = UUID().uuidString
        let date = String(now().prefix(10))
        let path = "recordings/\(date)/\(id).wav"
        try FileManager.default.createDirectory(at: try url(for: "recordings/\(date)"), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try run("INSERT OR IGNORE INTO devices VALUES (?, ?, ?, ?)",
                [.text(microphone.uid), .text(microphone.name), .text(microphone.manufacturer), .text(microphone.transport)])
        try run("""
            INSERT INTO recordings (id, path, created_at, device_uid, target_name, target_bundle_id, status, language)
            VALUES (?, ?, ?, ?, ?, ?, 'unreviewed', ?)
            """, [.text(id), .text(path), .text(now()), .text(microphone.uid), .text(targetName), .text(targetBundleID), .text(language)])
        return try recordings(where: "r.id = ?", [.text(id)])[0]
    }

    public func finishRecording(_ id: String, info: WAVInfo, status: Recording.Status = .unreviewed, error: String? = nil) throws {
        try run("""
            UPDATE recordings SET sample_rate = ?, duration = ?, peak = ?, rms = ?, clipped = ?,
                warnings = ?, status = ?, finished_at = ?, error = ? WHERE id = ?
            """, [.number(Double(info.sampleRate)), .number(info.duration), .number(info.peakDB), .number(info.rmsDB),
                  .integer(info.clipped ? 1 : 0), .text(info.rmsDB < -40 ? "[\"very_quiet\"]" : "[]"),
                  .text(status.rawValue), .text(now()), error.map(Value.text) ?? .null, .text(id)])
    }

    /// The recording takes the language it was heard as.
    public func setLanguage(_ id: String, _ language: String) throws {
        try run("UPDATE recordings SET language = ? WHERE id = ?", [.text(language), .text(id)])
    }

    public func markCancelled(_ id: String) throws {
        try run("UPDATE recordings SET status = 'cancelled' WHERE id = ? AND status != 'approved'", [.text(id)])
    }

    /// `noModelAnswered` puts a dictation in To check: it has no text yet. A take of a test set is never to check.
    public func markFailed(_ id: String, error: String, noModelAnswered: Bool = false) throws {
        try run("UPDATE recordings SET error = ? WHERE id = ?", [.text(error), .text(id)])
        if noModelAnswered {
            try run("""
                UPDATE recordings SET to_check = 'failed' WHERE id = ? AND status != 'approved' AND parent_recording_id IS NULL
                AND \(Self.notTestTake)
                """, [.text(id)])
        }
    }

    public func recordings(includeClips: Bool = false, includeTestSets: Bool = false) throws -> [Recording] {
        try recordings(where: """
            \(includeClips ? "1" : "r.parent_recording_id IS NULL")
              AND \(includeTestSets ? "1" : "NOT EXISTS (SELECT 1 FROM accuracy_items a WHERE a.recording_id = r.id)")
            """)
    }
    private func recordings(where filter: String, _ values: [Value] = []) throws -> [Recording] {
        try query("""
            SELECT r.id, r.path, r.created_at, d.name, r.target_name, r.status, r.duration,
                COALESCE((\(Self.newestFinal("text", of: "r.id"))),
                         (SELECT reference FROM accuracy_items a WHERE a.recording_id = r.id)), r.error,
                (\(Self.newestFinal("outcome", of: "r.id"))), r.parent_recording_id, r.use, r.target_bundle_id = ?,
                r.to_check, (SELECT c.text FROM finals f JOIN consolidations c ON c.id = f.consolidation_id WHERE f.recording_id = r.id ORDER BY f.id DESC LIMIT 1), r.language
            FROM recordings r JOIN devices d ON d.uid = r.device_uid
            WHERE \(filter)
            ORDER BY r.created_at DESC, r.rowid DESC
            """, [.text(Self.trainingSpeech)] + values) { row in
            Recording(id: Self.string(row, 0), path: Self.string(row, 1), createdAt: Self.string(row, 2),
                      microphone: Self.string(row, 3), targetName: Self.string(row, 4), status: Recording.Status(rawValue: Self.string(row, 5)) ?? .unreviewed,
                      duration: sqlite3_column_double(row, 6), finalText: Self.optionalString(row, 7), error: Self.optionalString(row, 8), outcome: Self.optionalString(row, 9), parentID: Self.optionalString(row, 10),
                      use: Use(rawValue: Self.string(row, 11)) ?? .leftOut, toCheck: Self.optionalString(row, 13).flatMap(CheckReason.init),
                      guess: Self.optionalString(row, 14), isTrainingSpeech: sqlite3_column_int(row, 12) != 0, language: Self.string(row, 15))
        }
    }

    public func addProcessed(recordingID: String, path: String, result: ProcessedAudio) throws -> Int64 {
        _ = try url(for: path)
        try run("INSERT INTO processed_audio (recording_id, path, params, duration, created_at) VALUES (?, ?, ?, ?, ?)",
                [.text(recordingID), .text(path), .text(ProcessedAudio.params), .number(result.duration), .text(now())])
        return sqlite3_last_insert_rowid(db)
    }

    public func latestProcessed(_ id: String) throws -> (id: Int64, path: String, duration: Double)? {
        try query("SELECT id, path, duration FROM processed_audio WHERE recording_id = ? ORDER BY id DESC LIMIT 1", [.text(id)]) {
            (sqlite3_column_int64($0, 0), Self.string($0, 1), sqlite3_column_double($0, 2))
        }.first
    }

    /// `unreachable`: the failure was the network or OpenRouter, not the model; its status is `unreachable`, not `error`.
    /// Its ID is above every answer's and every rerun's cutoff (`tunes.answers_after`), so a deleted dictation's IDs are
    /// never given again to an answer a tune run again would then miss.
    /// `timedOut`: the voice test stopped waiting for the model; its status is `timeout`. `language`: what the recording
    /// was being heard as when the model was asked, a code or Mixed.
    public func addTranscript(recordingID: String, processedID: Int64, model: String, text: String?, error: String?, startedAt: String, latency: Double, cost: Double = 0, raw: String? = nil, params: String = "{\"locale\":\"en-US\"}", unreachable: Bool = false, timedOut: Bool = false, language: String = Language.english) throws -> Int64 {
        guard (text != nil) != (error != nil) else { throw FennecError("A transcription needs text or an error.") }
        try run("""
            INSERT INTO transcriptions (id, recording_id, processed_audio_id, model_id, params, status, text, error, started_at, latency, cost, raw_response, language)
            SELECT MAX((SELECT COALESCE(MAX(id), 0) FROM transcriptions), (SELECT COALESCE(MAX(answers_after), 0) FROM tunes)) + 1,
            ?, id, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? FROM processed_audio WHERE id = ? AND recording_id = ?
            """, [.text(recordingID), .text(model), .text(params), .text((error == nil ? Transcript.Status.ok : unreachable ? .unreachable : timedOut ? .timeout : .error).rawValue), text.map(Value.text) ?? .null,
                  error.map(Value.text) ?? .null, .text(startedAt), .number(latency), .number(cost), raw.map(Value.text) ?? .null, .text(language), .integer(processedID), .text(recordingID)])
        guard sqlite3_changes(db) == 1 else { throw FennecError("The transcript does not match its recording.") }
        return sqlite3_last_insert_rowid(db)
    }

    /// The answers asked in the language the recording was last heard as, newest first; answers asked in another stay stored.
    public func transcripts(_ id: String) throws -> [Transcript] {
        try query("""
            SELECT t.id, t.model_id, t.text, t.error, t.latency, t.cost FROM transcriptions t JOIN recordings r ON r.id = t.recording_id AND r.language = t.language
            WHERE t.recording_id = ? ORDER BY t.id DESC
            """, [.text(id)]) {
            Transcript(id: sqlite3_column_int64($0, 0), model: Self.string($0, 1), text: Self.optionalString($0, 2),
                       error: Self.optionalString($0, 3), latency: sqlite3_column_double($0, 4), cost: sqlite3_column_double($0, 5))
        }
    }
    /// Each model's newest result, a success before a later failure, in the order the models first ran.
    public func latestTranscripts(_ id: String) throws -> [Transcript] {
        var latest: [String: Transcript] = [:], order: [String] = []
        for transcript in try transcripts(id) {
            if latest[transcript.model] == nil { order.append(transcript.model) }
            if latest[transcript.model] == nil || (latest[transcript.model]?.text == nil && transcript.text != nil) { latest[transcript.model] = transcript }
        }
        return order.reversed().compactMap { latest[$0] }
    }

    public func addConsensus(recordingID: String, transcriptID: Int64, text: String) throws -> Int64 {
        try run("""
            INSERT INTO consolidations (recording_id, method, input_transcription_ids, status, text, latency)
            SELECT ?, 'consensus', ?, 'ok', ?, 0 FROM transcriptions WHERE id = ? AND recording_id = ? AND status = 'ok'
            """, [.text(recordingID), .text("[\(transcriptID)]"), .text(text), .integer(transcriptID), .text(recordingID)])
        guard sqlite3_changes(db) == 1 else { throw FennecError("The suggestion does not match its transcript.") }
        return sqlite3_last_insert_rowid(db)
    }

    // Save the corrected text before touching the clipboard or dismissing review.
    // The safe initial outcome is 'copied'; successful delivery can promote it.
    /// `marks` are the guess's marked words with their outcomes; each must match a word of the guess.
    public func approve(recordingID: String, consolidationID: Int64, text: String, marks: [Mark] = []) throws -> Int64 {
        if !marks.isEmpty {
            let guess = try query("SELECT text FROM consolidations WHERE id = ?", [.integer(consolidationID)]) { Self.string($0, 0) }.first.map { $0 as NSString }
            guard let guess, marks.allSatisfy({ $0.location >= 0 && $0.length > 0 && NSMaxRange($0.range) <= guess.length && guess.substring(with: $0.range) == $0.word }) else {
                throw FennecError("The marked words do not match the suggestion.")
            }
        }
        let edits = String(data: try JSONEncoder().encode(marks), encoding: .utf8)!
        return try transaction {
            try run("""
                INSERT INTO finals (recording_id, text, consolidation_id, outcome, created_at, edits)
                SELECT ?, ?, id, 'copied', ?, ? FROM consolidations WHERE id = ? AND recording_id = ? AND status = 'ok'
                """, [.text(recordingID), .text(text), .text(now()), .text(edits), .integer(consolidationID), .text(recordingID)])
            guard sqlite3_changes(db) == 1 else { throw FennecError("The corrected text does not match its dictation.") }
            let id = sqlite3_last_insert_rowid(db)
            // A reviewed recording has text, so a recovered or failed flag is answered; the guess's inputs may flag a rewrite.
            let inputs = try query("SELECT input_transcription_ids FROM consolidations WHERE id = ?", [.integer(consolidationID)]) { Self.string($0, 0) }.first
            let ids = Set(inputs.flatMap { try? JSONDecoder().decode([Int64].self, from: Data($0.utf8)) } ?? [])
            let heard = try transcripts(recordingID).filter { ids.contains($0.id) }.compactMap(\.text)
            let flag: Value = CheckReason.rewrote(final: text, heard: heard) ? .text(CheckReason.rewrote.rawValue) : .null
            try run("UPDATE recordings SET status = 'approved', to_check = ? WHERE id = ?", [flag, .text(recordingID)])
            return id
        }
    }

    public func markPasted(finalID: Int64) throws {
        try run("UPDATE finals SET outcome = 'pasted' WHERE id = ?", [.integer(finalID)])
    }

    // Editing in Dictations adds a final like the newest one (its marks too) with the new text; earlier finals are kept.
    // The speaker's own text answers "Is this what you said?".
    public func editFinal(recordingID: String, text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FennecError("The final text can’t be empty.") }
        try transaction {
            try run("INSERT INTO finals (recording_id, text, consolidation_id, outcome, created_at, edits) "
                    + Self.newestFinal("recording_id, ?, consolidation_id, outcome, ?, edits"), [.text(text), .text(now()), .text(recordingID)])
            guard sqlite3_changes(db) == 1 else { throw FennecError("Only a dictation with final text can be edited.") }
            try run("UPDATE recordings SET to_check = NULL WHERE id = ? AND to_check = 'rewrote'", [.text(recordingID)])
        }
    }

    /// The marked words of the newest final and what the speaker did with each. A final from before Design 2.0 holds
    /// guess-again and say-it-again requests instead (they stay in `corrections`), so it has none.
    public func marks(_ id: String) throws -> [Mark] {
        let edits = try query(Self.newestFinal("edits"), [.text(id)]) { Self.string($0, 0) }.first
        return edits.flatMap { try? JSONDecoder().decode([Mark].self, from: Data($0.utf8)) } ?? []
    }

    /// The target bundle ID of Record training speech takes.
    public static let trainingSpeech = "fennec.training-speech"

    /// Keeps a finished training-speech take: the sentence read becomes its final text, recorded as a
    /// `training-sentence` consolidation with no inputs so the final keeps its provenance, and the take is approved.
    /// A take set aside (discarded, removed or undone) can be kept again.
    public func keepTrainingTake(_ id: String, text: String) throws {
        guard try !query("SELECT id FROM recordings WHERE id = ? AND target_bundle_id = ? AND finished_at IS NOT NULL AND status IN ('unreviewed', 'cancelled')",
                         [.text(id), .text(Self.trainingSpeech)], row: { Self.string($0, 0) }).isEmpty else { throw FennecError("Only a finished training-speech take can be kept.") }
        try transaction {
            try run("INSERT INTO consolidations (recording_id, method, input_transcription_ids, status, text, latency) VALUES (?, 'training-sentence', '[]', 'ok', ?, 0)",
                    [.text(id), .text(text)])
            try run("INSERT INTO finals (recording_id, text, consolidation_id, outcome, created_at) VALUES (?, ?, ?, 'copied', ?)",
                    [.text(id), .text(text), .integer(sqlite3_last_insert_rowid(db)), .text(now())])
            try run("UPDATE recordings SET status = 'approved' WHERE id = ?", [.text(id)])
        }
    }

    /// Undo of Keep, Remove and Replace: the take is set aside (cancelled) with its audio, and the sentence's final and
    /// consolidation go, so it no longer counts as kept or for training.
    public func unkeepTrainingTake(_ id: String) throws {
        try transaction {
            try run("DELETE FROM finals WHERE recording_id = ? AND consolidation_id IN (SELECT id FROM consolidations WHERE method = 'training-sentence')", [.text(id)])
            try run("DELETE FROM consolidations WHERE recording_id = ? AND method = 'training-sentence'", [.text(id)])
            try run("UPDATE recordings SET status = 'cancelled' WHERE id = ? AND target_bundle_id = ?", [.text(id), .text(Self.trainingSpeech)])
        }
    }

    /// Sets the use of one dictation or several. Test-set takes stay Left out.
    public func setUse(_ ids: some Collection<String>, _ use: Use) throws {
        try transaction {
            for id in ids { try run("UPDATE recordings SET use = ? WHERE id = ? AND \(Self.notTestTake)", [.text(use.rawValue), .text(id)]) }
        }
    }

    /// Answers "Is this what you said?": Yes, it's right keeps the use; Leave it out sets it. Only the use and the flag change.
    public func answerCheck(_ id: String, use: Use? = nil) throws {
        try run("UPDATE recordings SET to_check = NULL, use = COALESCE(?, use) WHERE id = ? AND to_check = 'rewrote'", [use.map { .text($0.rawValue) } ?? .null, .text(id)])
    }

    /// `withContext`: sent by Try again with context; its raw response, which may echo the screen's text, isn't kept.
    public func addConsolidation(recordingID: String, inputs: [Int64], method: String, version: String?, result: Inference?, error: String?, withContext: Bool = false) throws -> Int64 {
        guard !inputs.isEmpty, Set(inputs).count == inputs.count, (result != nil) != (error != nil) else { throw FennecError("A guess needs at least one transcript.") }
        // Any answer of the recording: a guess heard again is stored before the recording takes its language.
        let valid = Set(try query("SELECT id FROM transcriptions WHERE recording_id = ? AND status = 'ok' AND text IS NOT NULL", [.text(recordingID)]) { sqlite3_column_int64($0, 0) })
        guard inputs.allSatisfy(valid.contains) else { throw FennecError("The guess’s inputs do not match its recording.") }
        let ids = String(data: try JSONEncoder().encode(inputs), encoding: .utf8)!
        try run("INSERT INTO consolidations (recording_id, method, prompt_version, input_transcription_ids, status, text, error, latency, cost, raw_response, with_context) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [.text(recordingID), .text(method), version.map(Value.text) ?? .null, .text(ids), .text((error == nil ? Transcript.Status.ok : .error).rawValue), result.map { .text($0.text) } ?? .null, error.map(Value.text) ?? .null, .number(result?.latency ?? 0), .number(result?.cost ?? 0), withContext ? .null : result?.raw.map(Value.text) ?? .null, .integer(withContext ? 1 : 0)])
        return sqlite3_last_insert_rowid(db)
    }
    public func corrections(_ id: String) throws -> [Correction] {
        let events = try query("SELECT event FROM corrections WHERE recording_id = ? ORDER BY id", [.text(id)]) { Self.string($0, 0) }.map { try JSONDecoder().decode(Correction.self, from: Data($0.utf8)) }
        var requests: [Correction] = []
        for var event in events {
            if let index = requests.firstIndex(where: { $0.id == event.id }) {
                if requests[index].error == "Cancelled", event.picked == nil { event.error = "Cancelled" }
                requests[index] = event
            } else { requests.append(event) }
        }
        return requests
    }
    public func knownModels() throws -> [String: String] {
        let rows = try query("SELECT t.model_id, t.params FROM transcriptions t JOIN (SELECT MAX(id) AS id FROM transcriptions GROUP BY model_id) latest ON latest.id = t.id") { (Self.string($0, 0), Self.string($0, 1)) }
        return Dictionary(uniqueKeysWithValues: rows.map { id, params in
            let object = (try? JSONSerialization.jsonObject(with: Data(params.utf8))) as? [String: Any]
            return (id, object?["name"] as? String ?? id)
        })
    }
}

public struct Correction: Codable, Identifiable, Sendable {
    public var id: String = UUID().uuidString
    public var kind: String
    public var text: String
    public var selection: String
    public var location: Int
    public var length: Int
    public var clipID: String?
    public var promptVersion: String
    public var alternatives: [String]
    public var picked: String?
    public var latency: Double
    public var cost: Double
    public var raw: String?
    public var error: String?
}

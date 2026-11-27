import Foundation
import SQLite3

/// A fix from the web that Fennec didn't apply, because its own text changed after it was sent (R17).
public struct ServerConflict: Sendable, Equatable, Identifiable {
    /// The change's ID.
    public let id: String
    public let recordingID: String
    public let webText: String
}

/// What Fennec keeps of a session with Fennec server (spec › Train your own model): the session's uploads and how far
/// they got, the changes from the web and what became of each, the models it collected, and the text versions approved
/// on the web, so a later session can send them as reviewed.
extension Store {
    /// The text version of a dictation with no final text yet (a recovered recording).
    public static let noText = "none"
    /// A final's text version: the server change it was made from, or its own ID.
    static let version = "COALESCE(f.text_version, CAST(f.id AS TEXT))"

    /// Every text version of a dictation, newest first.
    public func textVersions(_ id: String) throws -> [String] {
        try query("SELECT \(Self.version) FROM finals f WHERE f.recording_id = ? ORDER BY f.id DESC", [.text(id)]) { Self.string($0, 0) }
    }

    /// What a session sends: approved dictations For training (training speech too) and those To check because the text
    /// was rewritten or the recording recovered; never one no model answered. Each with its newest final's text and
    /// version, whether that version was approved on the web before, and each model's newest answer.
    public func sessionTakes() throws -> [SessionTake] {
        let reviewed = Set(try query("SELECT recording_id || ' ' || text_version FROM reviewed_versions") { Self.string($0, 0) })
        return try recordings().filter { $0.trains || $0.toCheck == .rewrote || $0.toCheck == .recovered }.reversed().map { take in
            let version = try textVersions(take.id).first ?? Self.noText
            let processed = try latestProcessed(take.id)
            return SessionTake(id: take.id, createdAt: take.createdAt, text: take.finalText ?? "", textVersion: version, toCheck: take.toCheck,
                               reviewed: reviewed.contains("\(take.id) \(version)"),
                               transcriptions: try latestTranscripts(take.id).compactMap { t in t.text.map { SessionTake.Heard(model: t.model, text: $0) } },
                               audio: processed?.path, duration: processed?.duration ?? take.duration)
        }
    }

    // MARK: Sending

    /// The uploads of a session about to open, replacing any earlier session's; they belong to no session until `adopt`.
    /// A dictation deleted while the manifest was made is in it, so it is saved as withdrawn, to withdraw once the session opens.
    public func prepareSession(_ uploads: [SessionUpload]) throws {
        try transaction {
            try run("DELETE FROM server_takes")
            for take in uploads {
                let gone = try query("SELECT 1 FROM recordings WHERE id = ?", [.text(take.id)], row: { _ in () }).isEmpty
                try run("INSERT INTO server_takes (recording_id, path, bytes, sha256, withdrawn) VALUES (?, ?, ?, ?, ?)",
                        [.text(take.id), .text(take.path), .integer(take.bytes), .text(take.sha256), .integer(gone ? 1 : 0)])
            }
        }
    }
    /// The server opened the session for the uploads prepared.
    public func adoptSession(_ id: String) throws { try run("UPDATE server_takes SET session_id = ? WHERE session_id IS NULL", [.text(id)]) }
    /// The session the uploads belong to (nil while it is being opened), and each upload of a dictation still in Fennec.
    public func sessionUploads() throws -> (session: String?, uploads: [SessionUpload]) {
        let rows = try query("SELECT recording_id, path, bytes, sha256, arrived, session_id, withdrawn FROM server_takes ORDER BY rowid") {
            (SessionUpload(id: Self.string($0, 0), path: Self.string($0, 1), bytes: sqlite3_column_int64($0, 2), sha256: Self.string($0, 3), arrived: sqlite3_column_int($0, 4) != 0),
             Self.optionalString($0, 5), sqlite3_column_int($0, 6) != 0)
        }
        return (rows.first?.1, rows.filter { !$0.2 }.map(\.0))
    }
    public func markArrived(_ id: String) throws { try run("UPDATE server_takes SET arrived = 1 WHERE recording_id = ? AND withdrawn = 0", [.text(id)]) }
    /// Takes of an opened session deleted in Fennec since, to withdraw from the server.
    public func withdrawals() throws -> [String] {
        try query("SELECT recording_id FROM server_takes WHERE withdrawn = 1 AND session_id IS NOT NULL ORDER BY rowid") { Self.string($0, 0) }
    }
    /// The server knows the take is gone, or can no longer drop it.
    public func markWithdrawn(_ id: String) throws { try run("DELETE FROM server_takes WHERE recording_id = ? AND withdrawn = 1", [.text(id)]) }
    /// The session is over: its uploads are forgotten. What was saved from it stays.
    /// The session is over. Its imported models still without a held-out list never get one: when the session was
    /// finished (`collected`: the server deletes it only once Fennec has every fix) Fennec may work them out by the
    /// trainer's rule; otherwise a fix it never saw may have changed what they trained on, so they get none.
    public func forgetSession(collected: Bool) throws {
        try transaction {
            try run("DELETE FROM server_takes")
            try run("UPDATE server_models SET heldout = ? WHERE heldout IS NULL AND state = 'imported'", [.text(collected ? "ended" : "lost")])
        }
    }

    // MARK: Changes

    /// Applies a change from the web, once, and says whether it is saved and so may be confirmed (R16). A `text` change
    /// becomes a new final only while the newest final is still the version it was made from; otherwise it is kept as
    /// a conflict for the speaker to choose, and nothing is overwritten (R17). A `use` change sets the use, a `reviewed`
    /// change remembers the version approved on the web, and either answers To check. A change already applied, or for a
    /// dictation deleted since, is saved as it is. A kind this build doesn't know is not saved.
    public func apply(_ change: ServerChange, session: String) throws -> Bool {
        if let state = try query("SELECT state FROM server_changes WHERE id = ?", [.text(change.id)], row: { Self.string($0, 0) }).first, state != "conflict" { return true }
        func record(_ state: String, text: String? = nil) throws {
            try run("""
                INSERT INTO server_changes (id, session_id, recording_id, kind, base_text_version, text, at, state) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET state = excluded.state, text = excluded.text
                """, [.text(change.id), .text(session), .text(change.takeId), .text(change.kind), .text(change.baseTextVersion), text.map(Value.text) ?? .null, .text(change.at), .text(state)])
        }
        let exists = try !query("SELECT 1 FROM recordings WHERE id = ? AND parent_recording_id IS NULL AND \(Self.notTestTake)", [.text(change.takeId)], row: { _ in () }).isEmpty
        guard exists else { try record("gone"); return true }
        let answered = "to_check = CASE WHEN to_check IN ('rewrote', 'recovered') THEN NULL ELSE to_check END"
        switch change.kind {
        case "text":
            guard let text = change.text else { return false }
            let versions = try textVersions(change.takeId)
            if versions.contains(change.id) { try record("applied"); return true }
            // The server never sends an empty text; one is never saved over the speaker's, nor confirmed.
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if (versions.first ?? Self.noText) == change.baseTextVersion {
                try transaction { try addFinal(change.takeId, text: text, version: change.id); try record("applied") }
                return true
            }
            try transaction {
                // A newer fix replaces an older one still waiting.
                try run("DELETE FROM server_changes WHERE recording_id = ? AND kind = 'text' AND state = 'conflict' AND id != ?", [.text(change.takeId), .text(change.id)])
                try record("conflict", text: text)
            }
            return false
        case "use":
            guard let use = change.use, [Use.training.rawValue, Use.leftOut.rawValue].contains(use) else { return false }
            try transaction {
                try run("UPDATE recordings SET use = ?, \(answered) WHERE id = ?", [.text(use), .text(change.takeId)])
                try record("applied")
            }
            return true
        case "reviewed":
            // Approved on the web: the version sent, or the final made from the text change approved. A text change Fennec
            // declined never becomes a final, so nothing is reviewed; one still to choose is reviewed once it is taken.
            let version = change.textChangeId ?? change.baseTextVersion
            try transaction {
                try run("INSERT OR IGNORE INTO reviewed_versions VALUES (?, ?)", [.text(change.takeId), .text(version)])
                try run("UPDATE recordings SET \(answered) WHERE id = ?", [.text(change.takeId)])
                try record("applied")
            }
            return true
        default: return false
        }
    }
    /// A new final with `text`, like the newest one (its guess and marks), versioned by `version` when it comes from the
    /// server. A recovered recording with no final gets a `web` guess of its own and is reviewed.
    private func addFinal(_ id: String, text: String, version: String?) throws {
        let value: Value = version.map(Value.text) ?? .null
        try run("INSERT INTO finals (recording_id, text, consolidation_id, outcome, created_at, edits, text_version) "
                + Self.newestFinal("recording_id, ?, consolidation_id, outcome, ?, edits, ?"), [.text(text), .text(now()), value, .text(id)])
        guard sqlite3_changes(db) == 0 else { return }
        try run("INSERT INTO consolidations (recording_id, method, input_transcription_ids, status, text, latency) VALUES (?, 'web', '[]', 'ok', ?, 0)", [.text(id), .text(text)])
        try run("INSERT INTO finals (recording_id, text, consolidation_id, outcome, created_at, text_version) VALUES (?, ?, ?, 'copied', ?, ?)",
                [.text(id), .text(text), .integer(sqlite3_last_insert_rowid(db)), .text(now()), value])
        try run("UPDATE recordings SET status = 'approved' WHERE id = ?", [.text(id)])
    }
    /// Saved changes of a session the server hasn't heard are confirmed yet.
    public func unconfirmedChanges(session: String) throws -> [String] {
        try query("SELECT id FROM server_changes WHERE session_id = ? AND state != 'conflict' AND confirmed = 0 ORDER BY rowid", [.text(session)]) { Self.string($0, 0) }
    }
    /// What to tell the server of saved changes: applied, or, where the speaker kept Fennec's text, declined with the
    /// dictation's text and version as they are now. Changes Fennec no longer has (their dictation deleted) are left out.
    public func answers(_ ids: [String]) throws -> [ChangeAnswer] {
        try ids.compactMap { id in
            guard let (state, recording) = try query("SELECT state, recording_id FROM server_changes WHERE id = ? AND state != 'conflict'", [.text(id)], row: { (Self.string($0, 0), Self.string($0, 1)) }).first else { return nil }
            guard state == "kept" else { return ChangeAnswer(id: id) }
            let text = try query("SELECT text FROM finals WHERE recording_id = ? ORDER BY id DESC LIMIT 1", [.text(recording)]) { Self.string($0, 0) }.first ?? ""
            return ChangeAnswer(id: id, kept: .init(text: text, version: try textVersions(recording).first ?? Self.noText))
        }
    }
    public func markConfirmed(_ ids: [String]) throws {
        try run("UPDATE server_changes SET confirmed = 1 WHERE id IN (SELECT value FROM json_each(?))", [try Self.each(ids)])
    }
    /// Fixes saved in Fennec from a session.
    public func savedChanges(session: String) throws -> Int {
        Int(try query("SELECT COUNT(*) FROM server_changes WHERE session_id = ? AND state = 'applied'", [.text(session)]) { sqlite3_column_int64($0, 0) }.first ?? 0)
    }
    /// Fixes waiting for the speaker to choose, oldest dictation first.
    public func conflicts() throws -> [ServerConflict] {
        try query("""
            SELECT c.id, c.recording_id, c.text FROM server_changes c JOIN recordings r ON r.id = c.recording_id
            WHERE c.state = 'conflict' ORDER BY r.created_at, c.rowid
            """) { ServerConflict(id: Self.string($0, 0), recordingID: Self.string($0, 1), webText: Self.string($0, 2)) }
    }
    /// The speaker's choice in a conflict: keep Fennec's text (nil), take the web's, or save one edited by hand. The
    /// web's text becomes a final versioned by its change; an edited one is the speaker's own. Either way the change is
    /// answered and confirmed next: taken, or declined with Fennec's text.
    public func resolve(_ conflict: ServerConflict, text: String?) throws {
        if let text { guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FennecError("The text can’t be empty.") } }
        try transaction {
            guard try !query("SELECT 1 FROM server_changes WHERE id = ? AND state = 'conflict'", [.text(conflict.id)], row: { _ in () }).isEmpty else { return }
            if let text { try addFinal(conflict.recordingID, text: text, version: text == conflict.webText ? conflict.id : nil) }
            try run("UPDATE server_changes SET state = ?, text = NULL WHERE id = ?", [.text(text == conflict.webText ? "applied" : "kept"), .text(conflict.id)])
        }
    }

    // MARK: Models

    /// A model of the session that Fennec imported or the speaker declined, and whether the server knows.
    public func collectedModel(_ id: String) throws -> (imported: Bool, confirmed: Bool, name: String)? {
        try query("SELECT state, confirmed, name FROM server_models WHERE id = ?", [.text(id)]) { (Self.string($0, 0) == "imported", sqlite3_column_int($0, 1) != 0, Self.string($0, 2)) }.first
    }
    /// `catalogID`: the imported model's catalog ID (`imported:<folder>`).
    public func recordModel(_ id: String, session: String, name: String, imported: Bool, catalogID: String? = nil) throws {
        try run("INSERT OR REPLACE INTO server_models (id, session_id, name, state, catalog_id) VALUES (?, ?, ?, ?, ?)",
                [.text(id), .text(session), .text(name), .text(imported ? "imported" : "declined"), catalogID.map { .text($0) } ?? .null])
    }
    /// The server's held-out list for its model, imported as `catalogID`: noted, the dictations still in Fennec, and the
    /// model marked as listed even when none is left, so the trainer's rule never stands in for it. Answers how many were new.
    @discardableResult public func noteHeldoutList(_ id: String, catalogID: String, recordings: [String]) throws -> Int {
        try transaction {
            try run("UPDATE server_models SET heldout = 'listed' WHERE id = ?", [.text(id)])
            return try addHeldout(model: catalogID, recordings: recordings)
        }
    }
    /// Models imported before Fennec kept their catalog ID, whose session is over: the one package of the name each was
    /// imported under (Import refuses a name already in Models, so there is at most one), `packages` by name.
    public func recoverCatalogIDs(_ packages: [String: String]) throws {
        for (id, name) in try query("SELECT id, name FROM server_models WHERE state = 'imported' AND catalog_id IS NULL", row: { (Self.string($0, 0), Self.string($0, 1)) }) {
            if let catalogID = packages[name] { try setModelCatalogID(id, catalogID) }
        }
    }
    /// Notes what a model imported before Fennec kept that was imported as.
    public func setModelCatalogID(_ id: String, _ catalogID: String) throws {
        try run("UPDATE server_models SET catalog_id = ? WHERE id = ? AND state = 'imported'", [.text(catalogID), .text(id)])
    }
    /// The catalog ID a server's model was imported as; nil when declined, or imported before Fennec noted it.
    public func modelCatalogID(_ id: String) throws -> String? {
        try query("SELECT catalog_id FROM server_models WHERE id = ? AND state = 'imported'", [.text(id)]) { Self.optionalString($0, 0) }.first ?? nil
    }
    public func markModelConfirmed(_ id: String) throws { try run("UPDATE server_models SET confirmed = 1 WHERE id = ?", [.text(id)]) }
    /// The names of the models imported from a session.
    public func importedModels(session: String) throws -> [String] {
        try query("SELECT name FROM server_models WHERE session_id = ? AND state = 'imported' ORDER BY rowid", [.text(session)]) { Self.string($0, 0) }
    }
}

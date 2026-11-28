import Foundation
import SQLite3

/// A session's card (spec › Training): its ID, server, when it started and ended, how it ended, and its counts.
public struct ServerSessionCard: Sendable, Equatable, Identifiable {
    public let id: String
    public let server: String
    public let started: String
    public let ended: String?
    /// `finished`, `deleted`, `expired`, `ended` or `elsewhere`; nil while it is active.
    public let ending: String?
    public let arrived: Int, total: Int, fixes: Int
    /// The catalog IDs of the models imported from it, whenever their import ended.
    public let models: [String]
    /// The server still had fixes or models for Fennec when it was last seen.
    public let uncollected: Bool
    /// The server's `expires_at`, when Fennec last read the session, and its state then (`finished`, or `deleting` once
    /// Fennec asked for that), so how it ended is known after a relaunch too.
    public let expires: String?, seen: String?, state: String?
    /// The deadline, from `expires_at`.
    public var expiry: Date? { expires.flatMap(ISO8601DateFormatter.server) }
}

/// What Fennec keeps of a session with Fennec server (spec › Training, Sessions with Fennec server): the session's
/// uploads and how far they got, the changes from the web and what became of each, the models it collected or is
/// downloading, its card, and the text versions approved on the web, so a later session can send them as reviewed.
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
    /// becomes a new final, also when the dictation was edited in Fennec after it was sent: the web's fix wins and the
    /// text before it stays as an earlier final (R17); that one is counted as `replaced`. A `use` change sets the use, a
    /// `reviewed` change remembers the version approved on the web, and either answers To check. A change already
    /// applied, or for a dictation deleted since, is saved as it is. A kind this build doesn't know is not saved.
    public func apply(_ change: ServerChange, session: String) throws -> Bool {
        if try !query("SELECT 1 FROM server_changes WHERE id = ?", [.text(change.id)], row: { _ in () }).isEmpty { return true }
        func record(_ state: String, replaced: Bool = false) throws {
            try run("INSERT INTO server_changes (id, session_id, recording_id, kind, base_text_version, at, state, replaced) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    [.text(change.id), .text(session), .text(change.takeId), .text(change.kind), .text(change.baseTextVersion), .text(change.at), .text(state), .integer(replaced ? 1 : 0)])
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
            let replaced = (versions.first ?? Self.noText) != change.baseTextVersion
            try transaction { try addFinal(change.takeId, text: text, version: change.id); try record("applied", replaced: replaced) }
            return true
        case "use":
            guard let use = change.use, [Use.training.rawValue, Use.leftOut.rawValue].contains(use) else { return false }
            try transaction {
                try run("UPDATE recordings SET use = ?, \(answered) WHERE id = ?", [.text(use), .text(change.takeId)])
                try record("applied")
            }
            return true
        case "reviewed":
            // Approved on the web: the version sent, or the final made from the text change approved.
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
        try query("SELECT id FROM server_changes WHERE session_id = ? AND confirmed = 0 ORDER BY rowid", [.text(session)]) { Self.string($0, 0) }
    }
    /// What to tell the server of saved changes: applied, or, where an earlier build's speaker kept Fennec's text, declined
    /// with the dictation's text and version as they are now. Changes Fennec no longer has (their dictation deleted) are left out.
    public func answers(_ ids: [String]) throws -> [ChangeAnswer] {
        try ids.compactMap { id in
            guard let (state, recording) = try query("SELECT state, recording_id FROM server_changes WHERE id = ?", [.text(id)], row: { (Self.string($0, 0), Self.string($0, 1)) }).first else { return nil }
            guard state == "kept" else { return ChangeAnswer(id: id) }
            let text = try query("SELECT text FROM finals WHERE recording_id = ? ORDER BY id DESC LIMIT 1", [.text(recording)]) { Self.string($0, 0) }.first ?? ""
            return ChangeAnswer(id: id, kept: .init(text: text, version: try textVersions(recording).first ?? Self.noText))
        }
    }
    public func markConfirmed(_ ids: [String]) throws {
        try run("UPDATE server_changes SET confirmed = 1 WHERE id IN (SELECT value FROM json_each(?))", [try Self.each(ids)])
    }
    /// Fixes saved in Fennec from a session, and how many of them replaced a text edited in Fennec after it was sent.
    public func savedChanges(session: String) throws -> (fixes: Int, replaced: Int) {
        try query("SELECT COUNT(*), COALESCE(SUM(replaced), 0) FROM server_changes WHERE session_id = ? AND state = 'applied' AND kind = 'text'", [.text(session)]) {
            (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1)))
        }.first ?? (0, 0)
    }
    /// At launch, an earlier build's questions about which text is right, as a fix arriving now would be: the web's text
    /// becomes a final, the text before it staying as an earlier one. One of the session being sent stays unconfirmed, so
    /// the next pull confirms it applied; one of a session that is over is marked told. A `kept` the server wasn't told
    /// of stays, and is still declined. Without such questions, nothing.
    func migrateConflicts() throws {
        let open = try query("SELECT id, recording_id, text, session_id IN (SELECT session_id FROM server_takes WHERE session_id IS NOT NULL) FROM server_changes WHERE state = 'conflict'") {
            (Self.string($0, 0), Self.string($0, 1), Self.string($0, 2), sqlite3_column_int($0, 3) != 0)
        }
        guard !open.isEmpty else { return }
        try transaction {
            for (id, recording, text, live) in open {
                if try !query("SELECT 1 FROM recordings WHERE id = ?", [.text(recording)], row: { _ in () }).isEmpty { try addFinal(recording, text: text, version: id) }
                try run("UPDATE server_changes SET state = 'applied', text = NULL, confirmed = ?, replaced = 1 WHERE id = ?", [.integer(live ? 0 : 1), .text(id)])
            }
        }
    }

    // MARK: Cards

    /// A session's card from the moment Start is pressed: under the send's `client_id` until the server opens it.
    public func startSession(_ id: String, server: String, started: String? = nil) throws {
        try run("INSERT OR IGNORE INTO server_sessions (id, server, started) VALUES (?, ?, ?)", [.text(id), .text(server), .text(started ?? now())])
    }
    /// A start the server never opened (it already had another session): its card goes.
    public func dropSession(_ id: String) throws { try run("DELETE FROM server_sessions WHERE id = ? AND ended IS NULL", [.text(id)]) }
    /// The server opened the session `clientID` started, as `id`.
    public func openedSession(_ clientID: String, as id: String) throws {
        guard clientID != id else { return }
        try run("UPDATE server_sessions SET id = ? WHERE id = ? AND ended IS NULL", [.text(id), .text(clientID)])
    }
    /// What the server said last of the active session, kept for its card while Fennec can't reach it and across
    /// launches: the takes, whether something wasn't collected, its deadline and state, and when it was read (now).
    public func sawSession(_ id: String, arrived: Int, total: Int, uncollected: Bool, expires: String? = nil, state: String? = nil) throws {
        try run("UPDATE server_sessions SET arrived = ?, total = ?, uncollected = ?, expires = COALESCE(?, expires), state = COALESCE(?, state), seen = ? WHERE id = ? AND ended IS NULL",
                [.integer(Int64(arrived)), .integer(Int64(total)), .integer(uncollected ? 1 : 0), expires.map(Value.text) ?? .null, state.map(Value.text) ?? .null, .text(now()), .text(id)])
    }
    /// Fennec finished the session (`finished`) or asked for it to be deleted (`deleting`).
    public func setSessionState(_ id: String, _ state: String) throws {
        try run("UPDATE server_sessions SET state = ? WHERE id = ? AND ended IS NULL", [.text(state), .text(id)])
    }
    /// The session is over: how it ended, with its fixes counted now, so deleting a dictation later doesn't change its card.
    public func endSession(_ id: String, ending: String, ended: String? = nil) throws {
        try run("UPDATE server_sessions SET ended = ?, ending = ?, fixes = ? WHERE id = ? AND ended IS NULL",
                [.text(ended ?? now()), .text(ending), .integer(Int64(try savedChanges(session: id).fixes)), .text(id)])
        try run("DELETE FROM server_downloads WHERE session_id = ?", [.text(id)])
    }
    /// Every session's card, the active one first, then newest first, with the models imported from it (also one whose
    /// import ended after the session did).
    public func sessionCards() throws -> [ServerSessionCard] {
        try query("""
            SELECT s.id, server, started, ended, ending, arrived, total, fixes, uncollected, expires, seen, s.state,
                (SELECT json_group_array(catalog_id) FROM server_models m WHERE m.session_id = s.id AND m.state = 'imported' AND m.catalog_id IS NOT NULL)
            FROM server_sessions s ORDER BY ended IS NOT NULL, started DESC
            """) {
            ServerSessionCard(id: Self.string($0, 0), server: Self.string($0, 1), started: Self.string($0, 2), ended: Self.optionalString($0, 3), ending: Self.optionalString($0, 4),
                              arrived: Int(sqlite3_column_int64($0, 5)), total: Int(sqlite3_column_int64($0, 6)), fixes: Int(sqlite3_column_int64($0, 7)),
                              models: (try? JSONDecoder().decode([String].self, from: Data(Self.string($0, 12).utf8))) ?? [], uncollected: sqlite3_column_int($0, 8) != 0,
                              expires: Self.optionalString($0, 9), seen: Self.optionalString($0, 10), state: Self.optionalString($0, 11))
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
    /// The speaker chose to download the model: it is theirs, its download continues at launch and Finish never declines it.
    public func wantModel(_ id: String, session: String) throws {
        try run("INSERT INTO server_downloads (model_id, session_id) VALUES (?, ?) ON CONFLICT(model_id) DO UPDATE SET stopped = 0", [.text(id), .text(session)])
    }
    /// Cancel: the download stops, keeping what arrived, and doesn't continue by itself; the model stays the speaker's.
    public func stopModel(_ id: String) throws { try run("UPDATE server_downloads SET stopped = 1 WHERE model_id = ?", [.text(id)]) }
    /// Each listed model Fennec imported or declined: whether imported, and its catalog ID.
    public func collectedModels(_ ids: [String]) throws -> [String: (imported: Bool, catalogID: String?)] {
        Dictionary(uniqueKeysWithValues: try query("SELECT id, state, catalog_id FROM server_models WHERE id IN (SELECT value FROM json_each(?))", [try Self.each(ids)]) {
            (Self.string($0, 0), (Self.string($0, 1) == "imported", Self.optionalString($0, 2)))
        })
    }
    /// The models the speaker chose to download and Fennec hasn't imported yet, and whether each was stopped.
    public func wantedModels(session: String) throws -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: try query("SELECT model_id, stopped FROM server_downloads WHERE session_id = ? AND model_id NOT IN (SELECT id FROM server_models WHERE state = 'imported')", [.text(session)]) {
            (Self.string($0, 0), sqlite3_column_int($0, 1) != 0)
        })
    }
    public func markModelConfirmed(_ id: String) throws { try run("UPDATE server_models SET confirmed = 1 WHERE id = ?", [.text(id)]) }
}

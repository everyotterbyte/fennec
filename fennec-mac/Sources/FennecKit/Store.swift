import Darwin
import Foundation
import SQLite3

public struct FennecError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct Microphone: Sendable {
    public let uid: String
    public let name: String
    public let manufacturer: String
    public let transport: String
    public init(uid: String, name: String, manufacturer: String = "", transport: String = "") {
        self.uid = uid; self.name = name; self.manufacturer = manufacturer; self.transport = transport
    }
}

public struct Recording: Identifiable, Sendable {
    public let id: String
    public let path: String
    public let createdAt: String
    public let microphone: String
    public let targetName: String
    public let status: Status
    /// `recordings.status`, which the schema limits to these four.
    public enum Status: String, Sendable { case unreviewed, approved, cancelled, recovered }
    public let duration: Double
    public let finalText: String?
    public let error: String?
    public let outcome: String?
    public let parentID: String?
    public var use = Use.training
    /// Why the dictation is to check; nil once answered. A flagged dictation is held out of training and scoring.
    public var toCheck: CheckReason?
    /// The guess shown in review for the newest final; for training speech, the sentence read.
    public var guess: String?
    /// A take from Record training speech: For-training speech whose final text is the sentence read, never scored.
    public var isTrainingSpeech = false
    /// What it was last heard as: an ISO 639-1 code, or Mixed (spec › Languages).
    public var language = Language.english
    /// An approved dictation (pasted or copied) or training speech: the speaker's final text is its reference.
    public var isApproved: Bool { status == .approved && finalText != nil && parentID == nil }
    /// Trained on: approved, For training, not to check and heard as English; one not heard as English waits for training
    /// in other languages, treated as Left out everywhere.
    public var trains: Bool { isApproved && use == .training && toCheck == nil && language == Language.english }
    /// Sent to a Fennec server: trained on, or To check because the text was rewritten or the recording recovered.
    public var sends: Bool { trains || (language == Language.english && (toCheck == .rewrote || toCheck == .recovered)) }
    /// Scores the models: trained on and not training speech.
    public var scores: Bool { trains && !isTrainingSpeech }
    public var displayStatus: String { finalText != nil ? (isTrainingSpeech ? "Kept" : outcome == "pasted" ? "Pasted" : "Copied") : status == .recovered ? "Recovered" : status == .cancelled ? "Cancelled" : error != nil ? "Failed" : "Unreviewed" }
    /// What a recording without text kept.
    public var keptLine: String {
        switch displayStatus {
        case "Recovered": "Recovered recording, not yet transcribed"
        case "Failed": "No model answered. The recording is kept."
        case "Cancelled": "Cancelled. The recording is kept."
        default: "Not reviewed yet. The recording is kept."
        }
    }
    /// The words the speaker changed in the guess shown in review.
    public var wordsFixed: Int? {
        guard isApproved, !isTrainingSpeech, let guess, let finalText else { return nil }
        return Words.distance(Words.tokens(guess, normalized: true).map(\.text), Words.tokens(finalText, normalized: true).map(\.text))
    }
}

/// What a dictation is used for, named the same everywhere (spec › Dictations). The retired `scoring` (Not for
/// training) and any other stored value read as Left out: never trained on, exported or scored.
public enum Use: String, Sendable, CaseIterable {
    case training, leftOut = "left_out"
    public var name: String { self == .training ? "For training" : "Left out" }
    /// As Dictations names it for a dictation heard as `language`: For training reads For training later until training
    /// hears that language (spec › Languages).
    public func name(heardAs language: String) -> String { self == .training && language != Language.english ? "For training later" : name }
}

/// Why a dictation is to check (spec › To check): the models agree on something other than the pasted text, or a
/// recording has no text yet, recovered after a crash or failed because no model answered.
public enum CheckReason: String, Sendable, CaseIterable {
    case rewrote, recovered, failed
    /// The models agree when every two of them are within this share of words of each other (of the longer one),
    public static let agreement = 0.25
    /// and share almost nothing with the pasted text when each has at least this share of words wrong against it,
    /// counted as Scoring counts them: against the pasted text's words.
    public static let difference = 0.75
    /// Shorter texts are never flagged: "OK" against "okay" is not a rewrite. The pasted text and every model must have this many.
    public static let minimumWords = 4

    /// Whether at least two models agree with each other and share almost nothing with the pasted text. Heavy
    /// corrections, where the models disagree or share words with the text, never flag a dictation.
    public static func rewrote(final: String, heard: [String]) -> Bool {
        let text = Words.tokens(final, normalized: true).map(\.text), models = heard.map { Words.tokens($0, normalized: true).map(\.text) }
        guard models.count >= 2, text.count >= minimumWords, models.allSatisfy({ $0.count >= minimumWords }) else { return false }
        for (i, a) in models.enumerated() {
            for b in models[(i + 1)...] where Double(Words.distance(a, b)) / Double(max(a.count, b.count)) > agreement { return false }
        }
        return models.allSatisfy { Double(Words.distance(text, $0)) / Double(text.count) >= difference }
    }
}

public struct Transcript: Identifiable, Sendable {
    public let id: Int64
    public let model: String
    public let text: String?
    public let error: String?
    public let latency: Double
    public let cost: Double
    /// `transcriptions.status`; a guess's (`consolidations.status`) is `ok` or `error`.
    public enum Status: String, Sendable { case ok, error, unreachable, timeout }
    public init(id: Int64, model: String, text: String?, error: String?, latency: Double, cost: Double) {
        self.id = id; self.model = model; self.text = text; self.error = error; self.latency = latency; self.cost = cost
    }
}

// The connection belongs to its caller. The app uses it only on the main actor;
// audio callbacks never touch SQLite or wait for the UI.
public final class Store {
    public let root: URL
    public private(set) var recoveryErrors: [String] = []
    private(set) var db: OpaquePointer?
    private var lockDescriptor: Int32 = -1
    /// Each text's trainer slice by its UTF-8 bytes (the trainer hashes bytes: NFC and NFD differ), nil when the rule
    /// can't be trusted on it; worked out off the main actor (`TrainerSlice.of`).
    var slices: [Data: TrainerSlice?] = [:]
    /// The held-out dictations last resolved, until anything is written or a slice is added.
    var heldoutCache: (key: String, held: [String: Set<String>], unsliced: Set<Data>)?
    /// Every change this connection made: any write invalidates what was resolved from the data.
    var changes: Int64 { sqlite3_total_changes64(db) }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fennec", isDirectory: true)
    }

    public init(root: URL = Store.defaultRoot) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let path = root.appendingPathComponent("fennec.db").path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let error = FennecError("Could not open Fennec’s database.")
            sqlite3_close(db); db = nil
            throw error
        }
        do {
            lockDescriptor = open(root.appendingPathComponent(".fennec.lock").path, O_CREAT | O_RDWR, 0o600)
            guard lockDescriptor >= 0, flock(lockDescriptor, LOCK_EX | LOCK_NB) == 0 else {
                throw FennecError("Fennec’s data is already open in another process. Quit that copy before opening this one.")
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            sqlite3_busy_timeout(db, 5_000)
            try run("PRAGMA foreign_keys = ON")
            try run("PRAGMA journal_mode = WAL")
            try run("PRAGMA synchronous = FULL")
            try schema()
            try recoverDeletions()
        } catch {
            sqlite3_close(db); db = nil
            if lockDescriptor >= 0 { close(lockDescriptor); lockDescriptor = -1 }
            throw error
        }
    }

    deinit {
        sqlite3_close(db)
        if lockDescriptor >= 0 { close(lockDescriptor) }
    }

    private func schema() throws {
        let sql = """
        CREATE TABLE IF NOT EXISTS devices (
            uid TEXT PRIMARY KEY, name TEXT NOT NULL, manufacturer TEXT NOT NULL, transport TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS recordings (
            id TEXT PRIMARY KEY, path TEXT UNIQUE NOT NULL, created_at TEXT NOT NULL,
            device_uid TEXT NOT NULL REFERENCES devices(uid), sample_rate REAL,
            duration REAL NOT NULL DEFAULT 0, peak REAL, rms REAL, clipped INTEGER,
            warnings TEXT NOT NULL DEFAULT '[]', target_name TEXT NOT NULL, target_bundle_id TEXT NOT NULL,
            status TEXT NOT NULL CHECK(status IN ('unreviewed','approved','cancelled','recovered')),
            finished_at TEXT, error TEXT
        );
        CREATE TABLE IF NOT EXISTS processed_audio (
            id INTEGER PRIMARY KEY, recording_id TEXT NOT NULL REFERENCES recordings(id),
            path TEXT UNIQUE NOT NULL, params TEXT NOT NULL, duration REAL NOT NULL, created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS transcriptions (
            id INTEGER PRIMARY KEY, recording_id TEXT NOT NULL REFERENCES recordings(id),
            processed_audio_id INTEGER NOT NULL REFERENCES processed_audio(id), model_id TEXT NOT NULL,
            params TEXT NOT NULL, status TEXT NOT NULL, text TEXT, error TEXT, started_at TEXT NOT NULL,
            latency REAL NOT NULL, cost REAL NOT NULL DEFAULT 0, raw_response TEXT
        );
        CREATE TABLE IF NOT EXISTS consolidations (
            id INTEGER PRIMARY KEY, recording_id TEXT NOT NULL REFERENCES recordings(id), method TEXT NOT NULL,
            prompt_version TEXT, input_transcription_ids TEXT NOT NULL, status TEXT NOT NULL,
            text TEXT, error TEXT, latency REAL NOT NULL, cost REAL NOT NULL DEFAULT 0, raw_response TEXT
        );
        CREATE TABLE IF NOT EXISTS finals (
            id INTEGER PRIMARY KEY, recording_id TEXT NOT NULL REFERENCES recordings(id), text TEXT NOT NULL,
            consolidation_id INTEGER NOT NULL REFERENCES consolidations(id),
            outcome TEXT NOT NULL CHECK(outcome IN ('pasted','copied')),
            edits TEXT NOT NULL DEFAULT '[]', created_at TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS corrections (
            id INTEGER PRIMARY KEY, recording_id TEXT NOT NULL REFERENCES recordings(id),
            event TEXT NOT NULL, created_at TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS finals_recording ON finals(recording_id, id);
        CREATE INDEX IF NOT EXISTS transcripts_recording ON transcriptions(recording_id, id);
        CREATE TABLE IF NOT EXISTS accuracy_sets (
            id TEXT PRIMARY KEY, name TEXT NOT NULL, manifest TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS accuracy_items (
            recording_id TEXT PRIMARY KEY REFERENCES recordings(id),
            set_id TEXT NOT NULL REFERENCES accuracy_sets(id), source_id TEXT NOT NULL,
            reference TEXT NOT NULL, category TEXT NOT NULL, UNIQUE(set_id, source_id)
        );
        CREATE TABLE IF NOT EXISTS reviewed_versions (
            recording_id TEXT NOT NULL, text_version TEXT NOT NULL, PRIMARY KEY (recording_id, text_version)
        );
        CREATE TABLE IF NOT EXISTS server_takes (
            recording_id TEXT PRIMARY KEY, session_id TEXT, path TEXT NOT NULL, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL,
            arrived INTEGER NOT NULL DEFAULT 0, withdrawn INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS server_changes (
            id TEXT PRIMARY KEY, session_id TEXT NOT NULL, recording_id TEXT NOT NULL, kind TEXT NOT NULL,
            base_text_version TEXT NOT NULL, text TEXT, at TEXT NOT NULL,
            state TEXT NOT NULL CHECK(state IN ('applied','conflict','kept','gone')), confirmed INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS server_models (
            id TEXT PRIMARY KEY, session_id TEXT NOT NULL, name TEXT NOT NULL,
            state TEXT NOT NULL CHECK(state IN ('imported','declined')), confirmed INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS server_downloads (
            model_id TEXT PRIMARY KEY, session_id TEXT NOT NULL, stopped INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS server_sessions (
            id TEXT PRIMARY KEY, server TEXT NOT NULL, started TEXT NOT NULL, ended TEXT,
            ending TEXT CHECK(ending IN ('finished','deleted','expired','ended','elsewhere')),
            arrived INTEGER NOT NULL DEFAULT 0, total INTEGER NOT NULL DEFAULT 0, fixes INTEGER NOT NULL DEFAULT 0,
            uncollected INTEGER NOT NULL DEFAULT 0, expires TEXT, seen TEXT, state TEXT
        );
        CREATE TABLE IF NOT EXISTS heldout_takes (
            model_id TEXT NOT NULL, recording_id TEXT NOT NULL, PRIMARY KEY (model_id, recording_id)
        );
        CREATE TABLE IF NOT EXISTS tunes (
            id TEXT PRIMARY KEY, language TEXT NOT NULL, languages TEXT NOT NULL DEFAULT '[]',
            source TEXT NOT NULL CHECK(source IN ('dictations','voice_test')), set_id TEXT, new_takes INTEGER NOT NULL DEFAULT 0,
            started_at TEXT NOT NULL, finished_at TEXT, models TEXT NOT NULL DEFAULT '[]', compared INTEGER NOT NULL DEFAULT 0,
            in_use TEXT NOT NULL DEFAULT '[]', standing TEXT, prices TEXT NOT NULL DEFAULT '{}', from_count INTEGER NOT NULL DEFAULT 0, used_at TEXT
        );
        CREATE TABLE IF NOT EXISTS tune_items (
            tune_id TEXT NOT NULL REFERENCES tunes(id), recording_id TEXT NOT NULL, at TEXT NOT NULL, PRIMARY KEY (tune_id, recording_id)
        );
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError() }
        let columns = try query("PRAGMA table_info(recordings)") { Self.string($0, 1) }
        if !columns.contains("parent_recording_id") {
            try run("ALTER TABLE recordings ADD COLUMN parent_recording_id TEXT REFERENCES recordings(id)")
        }
        if !columns.contains("use") { try migrateUse(earlier: columns.contains("for_training")) }
        // What each recording was heard as; every earlier one was English.
        if !columns.contains("language") { try run("ALTER TABLE recordings ADD COLUMN language TEXT NOT NULL DEFAULT 'en'") }
        // What each answer was asked as, so a recording reads only the answers asked in its language; every earlier one was English.
        if try !query("PRAGMA table_info(transcriptions)", row: { Self.string($0, 1) }).contains("language") {
            try run("ALTER TABLE transcriptions ADD COLUMN language TEXT NOT NULL DEFAULT 'en'")
        }
        // A final made from a fix on the server is versioned by that change's ID; every other final by its own ID.
        if try !query("PRAGMA table_info(finals)", row: { Self.string($0, 1) }).contains("text_version") {
            try run("ALTER TABLE finals ADD COLUMN text_version TEXT")
        }
        // A web fix applied over a text edited in Fennec after it was sent, for the session card's count.
        if try !query("PRAGMA table_info(server_changes)", row: { Self.string($0, 1) }).contains("replaced") {
            try run("ALTER TABLE server_changes ADD COLUMN replaced INTEGER NOT NULL DEFAULT 0")
        }
        // Earlier builds' questions about which text is right, before the held-out states below read them; with none
        // left, nothing.
        try migrateConflicts()
        // What a server's model was imported as, and whether its held-out list came: `listed` (even empty), `ended` (its
        // session finished, every fix collected, without one) or `lost` (it ended otherwise); NULL while waiting.
        let serverModels = try query("PRAGMA table_info(server_models)", row: { Self.string($0, 1) })
        if !serverModels.contains("catalog_id") { try run("ALTER TABLE server_models ADD COLUMN catalog_id TEXT") }
        if !serverModels.contains("heldout") {
            try transaction {
                try run("ALTER TABLE server_models ADD COLUMN heldout TEXT CHECK(heldout IN ('listed','ended','lost'))")
                // Models collected by an earlier build from a session that is over (not the one being sent) never get a list:
                // `ended` when no fix of that session is left unresolved (each confirmed, none still to choose), else `lost`.
                try run("""
                    UPDATE server_models SET heldout = CASE WHEN EXISTS (SELECT 1 FROM server_changes c WHERE c.session_id = server_models.session_id
                        AND (c.confirmed = 0 OR c.state = 'conflict')) THEN 'lost' ELSE 'ended' END
                    WHERE state = 'imported' AND session_id NOT IN (SELECT session_id FROM server_takes WHERE session_id IS NOT NULL)
                    """)
            }
        }
        // Run again: the tune it runs again, and the newest answer when it started; only answers after it count.
        let tuneColumns = try query("PRAGMA table_info(tunes)", row: { Self.string($0, 1) })
        if !tuneColumns.contains("rerun_of") { try run("ALTER TABLE tunes ADD COLUMN rerun_of TEXT") }
        if !tuneColumns.contains("answers_after") { try run("ALTER TABLE tunes ADD COLUMN answers_after INTEGER") }
        // A guess Try again with context made; its context itself is never stored.
        if try !query("PRAGMA table_info(consolidations)", row: { Self.string($0, 1) }).contains("with_context") {
            try run("ALTER TABLE consolidations ADD COLUMN with_context INTEGER NOT NULL DEFAULT 0")
        }
        // A sent take deleted in Fennec stays until the server is told.
        if try !query("PRAGMA table_info(server_takes)", row: { Self.string($0, 1) }).contains("withdrawn") {
            try run("ALTER TABLE server_takes ADD COLUMN withdrawn INTEGER NOT NULL DEFAULT 0")
        }
    }

    /// Adds each recording's use and To check flag. The earlier for-training flag maps yes to For training and no to
    /// `scoring`, which reads as Left out; test-set takes are Left out; recovered recordings never reviewed and dictations no model answered
    /// are to check. Nothing is deleted, and the earlier column stays.
    private func migrateUse(earlier: Bool) throws {
        try transaction {
            try run("ALTER TABLE recordings ADD COLUMN use TEXT NOT NULL DEFAULT 'training' CHECK(use IN ('training','scoring','left_out'))")
            try run("ALTER TABLE recordings ADD COLUMN to_check TEXT CHECK(to_check IN ('rewrote','recovered','failed'))")
            if earlier { try run("UPDATE recordings SET use = 'scoring' WHERE for_training = 0") }
            try run("UPDATE recordings SET use = 'left_out' WHERE id IN (SELECT recording_id FROM accuracy_items)")
            let dictation = """
                parent_recording_id IS NULL AND target_bundle_id != ? AND \(Self.notTestTake)
                AND NOT EXISTS (SELECT 1 FROM finals f WHERE f.recording_id = recordings.id)
                """
            try run("UPDATE recordings SET to_check = 'recovered' WHERE status = 'recovered' AND \(dictation)", [.text(Self.trainingSpeech)])
            try run("""
                UPDATE recordings SET to_check = 'failed' WHERE status != 'recovered' AND error IS NOT NULL AND \(dictation)
                AND EXISTS (SELECT 1 FROM transcriptions t WHERE t.recording_id = recordings.id)
                AND NOT EXISTS (SELECT 1 FROM transcriptions t WHERE t.recording_id = recordings.id AND t.status = 'ok')
                """, [.text(Self.trainingSpeech)])
        }
    }

    enum Value { case text(String), number(Double), integer(Int64), null }

    @discardableResult
    func query<T>(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> T) throws -> [T] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw databaseError() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let text):
                result = sqlite3_bind_text(statement, index, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case .number(let number): result = sqlite3_bind_double(statement, index, number)
            case .integer(let integer): result = sqlite3_bind_int64(statement, index, integer)
            case .null: result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw databaseError() }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(row(statement))
            case SQLITE_DONE: return rows
            default: throw databaseError()
            }
        }
    }

    func run(_ sql: String, _ values: [Value] = []) throws { try query(sql, values) { _ in () } }
    /// `work` in one write transaction, rolled back if it throws.
    func transaction<T>(_ work: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE")
        do { let result = try work(); try run("COMMIT"); return result } catch { try? run("ROLLBACK"); throw error }
    }
    /// A JSON array of `values`, for `IN (SELECT value FROM json_each(?))`.
    static func each(_ values: some Encodable) throws -> Value { .text(String(decoding: try JSONEncoder().encode(values), as: UTF8.self)) }
    static let notTestTake = "id NOT IN (SELECT recording_id FROM accuracy_items)"
    /// `select` from the recording's newest final, `f`; `recording` is `?` or a column.
    static func newestFinal(_ select: String, of recording: String = "?") -> String {
        "SELECT \(select) FROM finals f WHERE f.recording_id = \(recording) ORDER BY f.id DESC LIMIT 1"
    }
    private func databaseError() -> FennecError {
        FennecError("Fennec could not save its data: \(String(cString: sqlite3_errmsg(db)))")
    }
    static func string(_ row: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(row, column).map { String(cString: $0) } ?? ""
    }
    static func optionalString(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_type(row, column) == SQLITE_NULL ? nil : string(row, column)
    }
    func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    // Paths are relative to Application Support, including after backup/restore.
    public func url(for path: String) throws -> URL {
        let url = root.appendingPathComponent(path).standardizedFileURL
        guard !path.hasPrefix("/"), url.path.hasPrefix(root.standardizedFileURL.path + "/"),
              url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else {
            throw FennecError("The recording path is outside Fennec’s data folder.")
        }
        // Foundation does not resolve parent symlinks when the leaf file has
        // not been created yet. Reject links in every relative path component.
        var componentURL = root
        for component in path.split(separator: "/") {
            componentURL.appendPathComponent(String(component))
            if (try? componentURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw FennecError("A recording path contains a symbolic link. The files were kept.")
            }
        }
        return url
    }

    @discardableResult
    public func recover() throws -> Int {
        recoveryErrors = []
        // A training-speech take is only kept after it stops, so an unfinished one is recovered as cancelled, never as a dictation.
        let unfinished = try query("SELECT id, path, CASE WHEN target_bundle_id = ? THEN 'cancelled' ELSE status END FROM recordings WHERE finished_at IS NULL",
                                   [.text(Self.trainingSpeech)]) { (Self.string($0, 0), Self.string($0, 1), Self.string($0, 2)) }
        var count = 0
        for (id, path, status) in unfinished {
            do {
                let final = try url(for: path)
                let temporary = final.appendingPathExtension("tmp")
                if FileManager.default.fileExists(atPath: temporary.path) {
                    try WAVWriter.recover(temporary: temporary, destination: final)
                }
                if FileManager.default.fileExists(atPath: final.path) {
                    let info = try WAVInfo.read(final)
                    try finishRecording(id, info: info, status: status == Recording.Status.cancelled.rawValue ? .cancelled : .recovered)
                    // A recovered dictation was never reviewed, so it is to check; a test take is not.
                    try run("""
                        UPDATE recordings SET to_check = 'recovered' WHERE id = ? AND status = 'recovered' AND parent_recording_id IS NULL
                        AND \(Self.notTestTake)
                        """, [.text(id)])
                    count += 1
                }
            } catch {
                recoveryErrors.append(error.localizedDescription)
                try markFailed(id, error: "Recovery needs attention: \(error.localizedDescription)")
            }
        }
        return count
    }
}

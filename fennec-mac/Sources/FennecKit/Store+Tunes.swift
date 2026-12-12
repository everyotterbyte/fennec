import Foundation
import SQLite3

/// A tune (spec › Tuning): one language or mix, one source, the models it compared, what it compared them on and, once
/// finished, its Results and recommendation, stored so its card never changes.
public struct TuneRecord: Identifiable, Sendable, Equatable {
    public enum Source: String, Sendable { case dictations, voiceTest = "voice_test" }
    public let id: String
    /// A code, or `Language.mixed` with `languages`, the mix's.
    public let language: String
    public let languages: [String]
    public let source: Source
    /// A voice test's set, and whether it recorded new takes.
    public let set: String?
    public let newTakes: Bool
    public let startedAt: String
    public let finishedAt: String?
    /// The models chosen to compare.
    public let models: [String]
    /// How many dictations or phrases it compared: its items while unfinished, the count it finished with after.
    public let compared: Int
    /// Once finished: the cloud models in use for its language or mix then, and its Results; `standing.top` is the recommendation.
    public let inUse: [String]
    public let standing: VoiceRanking.Standing?
    /// Each model's price per minute as its Results showed it; a token-priced model has none.
    public let prices: [String: Double]
    /// Compare more dictations started at this many compared: the top 4 has to settle again on new ones.
    public let from: Int
    public let usedAt: String?
    /// Run again: the tune this runs again on the same dictations or takes, and the newest answer when it started. Only
    /// answers after it count, so every model is asked again.
    public let rerunOf: String?
    public let answersAfter: Int64?
    public var finished: Bool { finishedAt != nil }
    /// Add and Remove, against the models in use when it finished.
    public var added: [String] { standing.map { $0.top.filter { !inUse.contains($0) } } ?? [] }
    public var removed: [String] { standing.map { top in inUse.filter { !top.top.contains($0) } } ?? [] }
}

extension Store {
    /// A new, unfinished tune.
    public func createTune(language: String, languages: [String] = [], source: TuneRecord.Source, set: String? = nil, newTakes: Bool = false, models: [String]) throws -> String {
        let id = UUID().uuidString
        try run("INSERT INTO tunes (id, language, languages, source, set_id, new_takes, started_at, models) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                [.text(id), .text(language), try Self.each(languages), .text(source.rawValue), set.map(Value.text) ?? .null, .integer(newTakes ? 1 : 0), .text(now()), try Self.each(models)])
        return id
    }
    /// Run again: a new, unfinished tune of the same language or mix, source and set, on `models`, counting only answers
    /// from now on.
    public func rerunTune(_ id: String, models: [String]) throws -> String {
        guard let tune = try tune(id) else { throw FennecError("That tune is gone.") }
        let new = UUID().uuidString
        try run("""
            INSERT INTO tunes (id, language, languages, source, set_id, started_at, models, rerun_of, answers_after)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, (SELECT COALESCE(MAX(id), 0) FROM transcriptions))
            """, [.text(new), .text(tune.language), try Self.each(tune.languages), .text(tune.source.rawValue), tune.set.map(Value.text) ?? .null, .text(now()), try Self.each(models), .text(id)])
        return new
    }
    /// The models a tune compares, while unfinished.
    public func setTuneModels(_ id: String, _ models: [String]) throws {
        try run("UPDATE tunes SET models = ? WHERE id = ? AND finished_at IS NULL", [try Self.each(models), .text(id)])
    }
    /// A dictation or take the tune compared; Undo of a kept take takes it back.
    public func addTuneItem(_ id: String, recording: String) throws {
        try run("INSERT OR IGNORE INTO tune_items VALUES (?, ?, ?)", [.text(id), .text(recording), .text(now())])
    }
    public func removeTuneItem(_ id: String, recording: String) throws {
        try run("DELETE FROM tune_items WHERE tune_id = ? AND recording_id = ?", [.text(id), .text(recording)])
    }
    /// A voice test's items are its kept takes every model has answered: those no longer kept leave, new ones join. A
    /// finished tune's never change.
    public func setTuneItems(_ id: String, recordings: [String]) throws {
        guard try tune(id)?.finished == false else { return }
        try transaction {
            try run("DELETE FROM tune_items WHERE tune_id = ? AND recording_id NOT IN (SELECT value FROM json_each(?))", [.text(id), try Self.each(recordings)])
            for recording in recordings { try addTuneItem(id, recording: recording) }
        }
    }
    /// What a tune compared, in the order compared.
    public func tuneItems(_ id: String) throws -> [String] {
        try query("SELECT recording_id FROM tune_items WHERE tune_id = ? ORDER BY at, rowid", [.text(id)]) { Self.string($0, 0) }
    }
    /// Finishing stores its count, the models in use and its Results; finishing again (after Compare more) replaces them.
    public func finishTune(_ id: String, standing: VoiceRanking.Standing, inUse: [String], prices: [String: Double]) throws {
        let json = String(decoding: try JSONEncoder().encode(standing), as: UTF8.self)
        try run("""
            UPDATE tunes SET finished_at = ?, compared = (SELECT COUNT(*) FROM tune_items WHERE tune_id = ?), in_use = ?, standing = ?, prices = ? WHERE id = ?
            """, [.text(now()), .text(id), try Self.each(inUse), .text(json), try Self.each(prices), .text(id)])
    }
    /// Compare more dictations or Record more phrases: the same tune goes on, from `from` compared.
    public func unfinishTune(_ id: String, from: Int = 0) throws { try run("UPDATE tunes SET finished_at = NULL, from_count = ? WHERE id = ?", [.integer(Int64(from)), .text(id)]) }
    /// Use these models took its recommendation.
    public func useTune(_ id: String) throws { try run("UPDATE tunes SET used_at = ? WHERE id = ?", [.text(now()), .text(id)]) }
    /// End before 10 compared: the tune goes, and the answers stay as scores.
    public func removeTune(_ id: String) throws {
        try transaction {
            try run("DELETE FROM tune_items WHERE tune_id = ?", [.text(id)])
            try run("DELETE FROM tunes WHERE id = ?", [.text(id)])
        }
    }
    /// Every tune, the unfinished first, then newest first.
    public func tunes() throws -> [TuneRecord] {
        try query("""
            SELECT t.id, t.language, t.languages, t.source, t.set_id, t.new_takes, t.started_at, t.finished_at, t.models,
            CASE WHEN t.finished_at IS NULL THEN (SELECT COUNT(*) FROM tune_items i WHERE i.tune_id = t.id) ELSE t.compared END,
            t.in_use, t.standing, t.used_at, t.prices, t.from_count, t.rerun_of, t.answers_after FROM tunes t ORDER BY t.finished_at IS NOT NULL, t.started_at DESC, t.rowid DESC
            """) { row in
            func list(_ column: Int32) -> [String] { (try? JSONDecoder().decode([String].self, from: Data(Self.string(row, column).utf8))) ?? [] }
            return TuneRecord(id: Self.string(row, 0), language: Self.string(row, 1), languages: list(2), source: TuneRecord.Source(rawValue: Self.string(row, 3)) ?? .dictations,
                              set: Self.optionalString(row, 4), newTakes: sqlite3_column_int64(row, 5) != 0, startedAt: Self.string(row, 6), finishedAt: Self.optionalString(row, 7),
                              models: list(8), compared: Int(sqlite3_column_int64(row, 9)), inUse: list(10),
                              standing: Self.optionalString(row, 11).flatMap { try? JSONDecoder().decode(VoiceRanking.Standing.self, from: Data($0.utf8)) },
                              prices: (try? JSONDecoder().decode([String: Double].self, from: Data(Self.string(row, 13).utf8))) ?? [:],
                              from: Int(sqlite3_column_int64(row, 14)), usedAt: Self.optionalString(row, 12), rerunOf: Self.optionalString(row, 15),
                              answersAfter: sqlite3_column_type(row, 16) == SQLITE_NULL ? nil : sqlite3_column_int64(row, 16))
        }
    }
    public func tune(_ id: String) throws -> TuneRecord? { try tunes().first { $0.id == id } }
}

import Foundation

extension Store {
    public func processedPaths(_ id: String) throws -> [String] {
        try query("SELECT path FROM processed_audio WHERE recording_id = ?", [.text(id)]) { Self.string($0, 0) }
    }
    public func export(to destination: URL, selected: Set<String> = []) throws {
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw FennecError("Choose a new export folder. Existing exports are never overwritten.") }
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".fennec-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage.appendingPathComponent("audio"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        let all = try recordings(includeClips: true)
        func audio(_ take: Recording, processed: Bool) throws -> String? {
            let path = processed ? try latestProcessed(take.id)?.path : take.path
            guard let path else { return nil }
            let name = "audio/\(take.id)\(processed ? ".processed" : "").wav"
            try FileManager.default.copyItem(at: url(for: path), to: stage.appendingPathComponent(name))
            return name
        }
        func transcripts(_ id: String) throws -> [[String: Any]] {
            return try self.transcripts(id).filter { $0.text != nil && $0.error == nil }.map { ["model": $0.model, "text": $0.text!] }
        }
        var dictations: [[String: Any]] = []
        for take in all where take.trains && (selected.isEmpty || selected.contains(take.id)) {
            let device = try query("SELECT d.uid, d.name FROM devices d JOIN recordings r ON r.device_uid = d.uid WHERE r.id = ?", [.text(take.id)]) { ["uid": Self.string($0, 0), "name": Self.string($0, 1)] }.first!
            let corrections = try corrections(take.id)
            var clips: [[String: Any]] = []
            for clip in all where clip.parentID == take.id {
                guard FileManager.default.fileExists(atPath: try url(for: clip.path).path) else { continue }
                let event = corrections.last { $0.clipID == clip.id }
                var item: [String: Any] = ["audio": try audio(clip, processed: false)!, "selection": event?.selection ?? "", "inserted": event?.picked ?? "", "transcriptions": try transcripts(clip.id)]
                if let path = try audio(clip, processed: true) { item["processed_audio"] = path }
                clips.append(item)
            }
            var item: [String: Any] = ["id": take.id, "created_at": take.createdAt, "audio": try audio(take, processed: false)!, "final_text": take.finalText!, "device": device, "transcriptions": try transcripts(take.id), "respeaks": clips]
            if let path = try audio(take, processed: true) { item["processed_audio"] = path }
            dictations.append(item)
        }
        let manifest: [String: Any] = ["format": 1, "exported_at": now(), "dictations": dictations]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        try FileManager.default.moveItem(at: stage, to: destination)
    }

    // The caller presents an irreversible-deletion confirmation with Cancel default.
    public func deleteConfirmed(_ ids: Set<String>) throws {
        let all = try recordings(includeClips: true, includeTestSets: true)
        let takes = all.filter { ids.contains($0.id) || ($0.parentID.map(ids.contains) ?? false) }
        guard !takes.isEmpty else { return }
        let stage = root.appendingPathComponent(".deletion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        var paths: [String] = []
        for take in takes { paths += [take.path, take.path + ".tmp"] + (try processedPaths(take.id)) }
        let existing = try paths.filter { FileManager.default.fileExists(atPath: try url(for: $0).path) }
        let journal = Deletion(ids: takes.map(\.id), paths: existing)
        try JSONEncoder().encode(journal).write(to: stage.appendingPathComponent("journal.json"), options: .atomic)
        do {
            for (index, path) in existing.enumerated() { try FileManager.default.moveItem(at: url(for: path), to: stage.appendingPathComponent(String(index))) }
            try transaction {
                for table in ["finals", "corrections", "consolidations", "transcriptions", "processed_audio", "reviewed_versions", "server_changes", "heldout_takes", "accuracy_items", "tune_items"] {
                    for take in takes { try run("DELETE FROM \(table) WHERE recording_id = ?", [.text(take.id)]) }
                }
                // A take sent to a server is withdrawn there next (`Store.withdrawals`).
                for take in takes { try run("UPDATE server_takes SET withdrawn = 1 WHERE recording_id = ?", [.text(take.id)]) }
                for take in takes where take.parentID != nil { try run("DELETE FROM recordings WHERE id = ?", [.text(take.id)]) }
                for take in takes where take.parentID == nil { try run("DELETE FROM recordings WHERE id = ?", [.text(take.id)]) }
            }
            try FileManager.default.removeItem(at: stage)
        } catch {
            try recoverDeletions()
            throw error
        }
    }
    private struct Deletion: Codable { let ids: [String]; let paths: [String] }
    func recoverDeletions() throws {
        for directory in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) where directory.lastPathComponent.hasPrefix(".deletion-") {
            guard (try directory.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw FennecError("A pending deletion contains an unsafe link.") }
            let journalURL = directory.appendingPathComponent("journal.json")
            guard FileManager.default.fileExists(atPath: journalURL.path) else { continue }
            let journal = try JSONDecoder().decode(Deletion.self, from: Data(contentsOf: journalURL))
            var retained = false
            for id in journal.ids {
                if try !query("SELECT id FROM recordings WHERE id = ?", [.text(id)], row: { Self.string($0, 0) }).isEmpty { retained = true; break }
            }
            if retained {
                for (index, path) in journal.paths.enumerated() {
                    let source = directory.appendingPathComponent(String(index))
                    if FileManager.default.fileExists(atPath: source.path) { try FileManager.default.moveItem(at: source, to: url(for: path)) }
                }
            }
            try FileManager.default.removeItem(at: directory)
        }
    }
}

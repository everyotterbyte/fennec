import Foundation

public struct TestSet: Identifiable, Sendable {
    public let id: String
    public let count: Int
    /// The language its takes are in: its manifest's `language`, or English for one without (and for the dictations).
    public var language = Language.english
    public static let dictationsID = "dictations"
    /// What Models and Home score on while no dictation scores (spec › Models › New install): Setup's voice test, the first
    /// English recorded set with takes; never another language's.
    public static func newInstall(_ sets: [TestSet]) -> TestSet? { sets.first { $0.id != dictationsID && $0.language == Language.english && $0.count > 0 } }
}

/// A bundled phrase, from the voice test or the training sentences.
/// `text` is the reference; the optional hint is never scored.
public struct TestPhrase: Codable, Sendable, Equatable {
    public let id: String
    public let category: String
    public let text: String
    public let spokenHint: String?
    enum CodingKeys: String, CodingKey { case id, category, text, spokenHint = "spoken_hint" }
    public static func read(_ data: Data) throws -> [TestPhrase] {
        let phrases = try JSONDecoder().decode([TestPhrase].self, from: data)
        guard !phrases.isEmpty, Set(phrases.map(\.id)).count == phrases.count, !phrases.contains(where: { $0.id.contains("/") }),
              phrases.allSatisfy({ [$0.id, $0.category, $0.text].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains("\0") } }) else {
            throw FennecError("The test phrases are invalid.")
        }
        return phrases
    }
    /// Another language's phrases as the combining LLM wrote them (spec › Languages › Phrases): a JSON array of phrases like
    /// English's set (`example`), perhaps fenced. Each row is checked on its own, and one that fails is skipped: a text with
    /// words to score, distinct from the others' as scored, in one of English's categories but Harvard, with no control
    /// characters and none of it too long. The first 50 such, numbered as English's are by category; nil when fewer than 20.
    public static func written(_ answer: String, example: [TestPhrase]) -> [TestPhrase]? {
        guard let start = answer.firstIndex(of: "["), let end = answer.lastIndex(of: "]"), start < end,
              let rows = try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8)) as? [Any] else { return nil }
        let prefixes = Dictionary(example.filter { $0.category != "harvard" }.map { ($0.category, String($0.id.prefix(1))) }) { first, _ in first }
        func clean(_ value: Any?, limit: Int) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= limit,
                  text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return text
        }
        var phrases: [TestPhrase] = [], seen = Set<String>(), counts: [String: Int] = [:]
        for case let row as [String: Any] in rows where phrases.count < 50 {
            guard let text = clean(row["text"], limit: 200), let category = row["category"] as? String, let prefix = prefixes[category] else { continue }
            // A hint, when there is one, is text like the phrase's.
            let hint = row["spoken_hint"] ?? NSNull()
            guard let given = hint is NSNull ? "" : hint as? String else { continue }
            let spoken = clean(given, limit: 300)
            let words = Words.tokens(text, normalized: true).map(\.text).joined(separator: " ")
            guard given.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || spoken != nil, !words.isEmpty, seen.insert(words).inserted else { continue }
            counts[prefix, default: 0] += 1
            phrases.append(TestPhrase(id: prefix + String(format: "%02d", counts[prefix]!), category: category, text: text, spokenHint: spoken))
        }
        return phrases.count >= 20 ? phrases : nil
    }
}

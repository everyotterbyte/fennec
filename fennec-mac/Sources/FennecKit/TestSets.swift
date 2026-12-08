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
    /// English's set (`example`), perhaps fenced. The first 50 distinct, non-empty ones, numbered as English's are by
    /// category; nil when fewer than 20 are left.
    public static func written(_ answer: String, example: [TestPhrase]) -> [TestPhrase]? {
        struct Written: Decodable { let category: String?, text: String?, spoken_hint: String? }
        guard let start = answer.firstIndex(of: "["), let end = answer.lastIndex(of: "]"), start < end,
              let all = try? JSONDecoder().decode([Written].self, from: Data(answer[start...end].utf8)) else { return nil }
        func clean(_ text: String?) -> String { (text ?? "").replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let prefixes = Dictionary(example.map { ($0.category, String($0.id.prefix(1))) }) { first, _ in first }
        var phrases: [TestPhrase] = [], seen = Set<String>(), counts: [String: Int] = [:]
        for item in all where phrases.count < 50 {
            let text = clean(item.text), category = clean(item.category).isEmpty ? "prose" : clean(item.category), hint = clean(item.spoken_hint)
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            let prefix = prefixes[category] ?? "x"
            counts[prefix, default: 0] += 1
            phrases.append(TestPhrase(id: prefix + String(format: "%02d", counts[prefix]!), category: category, text: text, spokenHint: hint.isEmpty ? nil : hint))
        }
        return phrases.count >= 20 ? phrases : nil
    }
}

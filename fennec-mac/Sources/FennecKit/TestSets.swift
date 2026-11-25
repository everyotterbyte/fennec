import Foundation

public struct TestSet: Identifiable, Sendable {
    public let id: String
    public let count: Int
    public static let dictationsID = "dictations"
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
}

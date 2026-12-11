import Foundation

public enum Combiner {
    /// The combining LLMs: the `combining` setting's value, the name, its lab, its OpenRouter and maker's model IDs, and
    /// the dollars per million input and output tokens when the provider doesn't say what it billed.
    public static let models = [
        (id: "openai", name: "GPT-6 Luna", lab: "OpenAI", slug: "openai/gpt-6-luna", direct: "gpt-6-luna", inputPrice: 0.1, outputPrice: 0.5),
        (id: "anthropic", name: "Claude Haiku 5.5", lab: "Anthropic", slug: "anthropic/claude-haiku-5.5", direct: "claude-haiku-5-5", inputPrice: 0.1, outputPrice: 0.5)
    ]
    /// Where a combining model runs: with its maker when that provider's own key
    /// is saved, otherwise through OpenRouter.
    public static func route(method: String, directKey: String?) -> String {
        guard directKey?.isEmpty == false, let model = models.first(where: { $0.id == method }) else { return "OpenRouter" }
        return model.lab
    }
    /// `withContext`: the input carries screen text, so OpenRouter routes only to providers that neither collect nor
    /// retain prompts, and fails when none serves the model.
    public static func run(method: String, instructions: String, input: String, key: String?, directKey: String? = nil, withContext: Bool = false, http: HTTP = HTTP()) async throws -> Inference {
        let start = Date()
        guard let model = models.first(where: { $0.id == method }) else { throw FennecError("Unknown combining model.") }
        let inputPrice = model.inputPrice, outputPrice = model.outputPrice
        let raw: Data, text: String, cost: Double
        if let directKey, !directKey.isEmpty, method == "openai" {
            let json: [String: Any]
            (raw, json) = try await http.json("https://api.openai.com/v1/responses", headers: ["Authorization": "Bearer \(directKey)"], body: ["model": model.direct, "instructions": instructions, "input": input, "reasoning": ["effort": "low"], "store": false])
            guard json["status"] as? String != "incomplete" else { throw FennecError("The combining reply was incomplete.") }
            text = (json["output"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "message" }.flatMap { $0["content"] as? [[String: Any]] ?? [] }
                .filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined()
            let usage = json["usage"] as? [String: Any] ?? [:]
            cost = ((usage["input_tokens"] as? Double ?? 0) * inputPrice + (usage["output_tokens"] as? Double ?? 0) * outputPrice) / 1_000_000
        } else if let directKey, !directKey.isEmpty {
            let json: [String: Any]
            (raw, json) = try await http.json("https://api.anthropic.com/v1/messages", headers: ["x-api-key": directKey, "anthropic-version": "2026-10-21"], body: ["model": model.direct, "max_tokens": 8192, "thinking": ["type": "disabled"], "system": instructions, "messages": [["role": "user", "content": input]]])
            guard json["stop_reason"] as? String != "max_tokens" else { throw FennecError("The combining reply was incomplete.") }
            guard json["stop_reason"] as? String != "refusal" else { throw FennecError("The combining model declined this request.") }
            text = (json["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
            let usage = json["usage"] as? [String: Any] ?? [:]
            cost = ((usage["input_tokens"] as? Double ?? 0) * inputPrice + (usage["output_tokens"] as? Double ?? 0) * outputPrice) / 1_000_000
        } else {
            guard let key, !key.isEmpty else { throw FennecError("Cloud combining needs an OpenRouter API key.") }
            // Luna thinks a little; Haiku thinks not at all, which costs it no accuracy on dictations and keeps it fast.
            let reasoning: [String: Any] = method == "openai" ? ["effort": "low"] : ["enabled": false]
            var body: [String: Any] = ["model": model.slug, "max_tokens": 8192, "reasoning": reasoning, "messages": [["role": "system", "content": instructions], ["role": "user", "content": input]]]
            if withContext { body["provider"] = ["data_collection": "deny", "zdr": true] }
            let json: [String: Any]
            (raw, json) = try await http.json("https://openrouter.ai/api/v1/chat/completions", headers: ["Authorization": "Bearer \(key)"], body: body)
            let choice = (json["choices"] as? [[String: Any]])?.first
            guard choice?["finish_reason"] as? String != "length" else { throw FennecError("The combining reply was incomplete.") }
            text = (choice?["message"] as? [String: Any])?["content"] as? String ?? ""
            let usage = json["usage"] as? [String: Any] ?? [:]
            cost = usage["cost"] as? Double ?? ((usage["prompt_tokens"] as? Double ?? 0) * inputPrice + (usage["completion_tokens"] as? Double ?? 0) * outputPrice) / 1_000_000
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FennecError("The combining model returned no words.") }
        return Inference(text: text.trimmingCharacters(in: .whitespacesAndNewlines), latency: Date().timeIntervalSince(start), cost: cost, raw: String(data: raw, encoding: .utf8))
    }
}

/// A word of the guess worth a look (spec › Combining › Marks), stored with the final text with what the speaker did with it.
public struct Mark: Codable, Sendable, Equatable {
    /// Unsure: the models split with no clear majority. LLM: no model has the word; the LLM judged it from the sentence.
    public enum Kind: String, Codable, Sendable { case unsure, llm }
    /// Kept (Keep, or Tab while it was selected), picked (another reading) or never selected before Paste.
    public enum Outcome: String, Codable, Sendable { case kept, picked, notLookedAt = "not looked at" }
    public struct Reading: Codable, Sendable, Equatable {
        public var text: String
        /// The model IDs behind it, or the combining LLM's name.
        public var sources: [String]
        public init(text: String, sources: [String]) { self.text = text; self.sources = sources }
    }
    public var kind: Kind
    public var word: String
    /// Where the word is in the guess, in UTF-16 units, without the punctuation around it.
    public var location: Int, length: Int
    /// What has the word: the models, or the LLM.
    public var sources: [String]
    /// The other readings offered, most models first, at most nine (⌘1–⌘9).
    public var readings: [Reading]
    public var outcome: Outcome
    public var picked: Reading?
    public var range: NSRange { NSRange(location: location, length: length) }

    /// The guess's marks against the transcripts that answered (model ID and text). A word, or a place between two words
    /// where models add one, is disputed unless more than half of them agree with the guess there; with no LLM (consensus),
    /// unless all of them do. Neighbouring disputed words make one mark over the phrase, an added word marks the two words
    /// around it ("do consent" against "do not consent"), and a mark whose word a model left out takes in the word before it
    /// ("do not" against "do"), so every reading is a whole phrase that reads right when picked. A mark is LLM where no model
    /// has the guess's phrase, judged by `llm`, and unsure otherwise. One transcript marks nothing.
    public static func marks(guess: String, transcripts: [(model: String, text: String)], llm: String?) -> [Mark] {
        let words = Words.tokens(guess, normalized: true), n = words.count
        guard transcripts.count > 1, n > 0 else { return [] }
        let tokens = transcripts.map { Words.tokens($0.text, normalized: true) }
        let spans = tokens.map { Words.spans(words, $0) }
        func disputed(_ agree: Int) -> Bool { llm == nil ? agree < transcripts.count : agree * 2 <= transcripts.count }
        let word = (0..<n).map { i in disputed(spans.indices.filter { t in spans[t].words[i].count == 1 && tokens[t][spans[t].words[i][0]].text == words[i].text }.count) }
        let gap = (0...n).map { g in disputed(spans.filter { $0.gaps[g].isEmpty }.count) }
        // Each disputed word, and the words either side of a disputed gap, as closed ranges of word indices.
        var ranges = (0..<n).filter { word[$0] }.map { $0...$0 } + (0...n).filter { gap[$0] }.map { max(0, $0 - 1)...min(n - 1, $0) }
        func merged(_ ranges: [ClosedRange<Int>]) -> [ClosedRange<Int>] {
            ranges.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { result, r in
                if let last = result.last, r.lowerBound <= last.upperBound + 1 { result[result.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound) }
                else { result.append(r) }
            }
        }
        /// What transcript `t` has over the words in `r`, with the words it adds inside the range and at either end of the text.
        func heard(_ t: Int, _ r: ClosedRange<Int>) -> (text: String, key: String) {
            var indices = r.lowerBound == 0 ? spans[t].gaps[0] : []
            for i in r { if i > r.lowerBound { indices += spans[t].gaps[i] }; indices += spans[t].words[i] }
            if r.upperBound == n - 1 { indices += spans[t].gaps[n] }
            return Words.phrase(transcripts[t].text, tokens[t], indices)
        }
        // A model that heard nothing over a mark can only be offered with a word around it.
        ranges = merged(ranges)
        while let i = ranges.firstIndex(where: { r in r.count < n && transcripts.indices.contains { heard($0, r).key.isEmpty } }) {
            ranges[i] = ranges[i].lowerBound > 0 ? ranges[i].lowerBound - 1...ranges[i].upperBound : ranges[i].lowerBound...ranges[i].upperBound + 1
            ranges = merged(ranges)
        }
        return ranges.compactMap { r in
            let key = r.map { words[$0].text }.joined(separator: " "), phrases = transcripts.indices.map { heard($0, r) }
            let have = transcripts.indices.filter { phrases[$0].key == key }
            guard disputed(have.count) else { return nil }
            let kind: Kind = have.isEmpty && llm != nil ? .llm : .unsure
            var keys: [String] = [], readings: [Reading] = []
            for j in transcripts.indices where !phrases[j].key.isEmpty && phrases[j].key != key {
                if let k = keys.firstIndex(of: phrases[j].key) { readings[k].sources.append(transcripts[j].model); continue }
                keys.append(phrases[j].key)
                readings.append(Reading(text: phrases[j].text.trimmingCharacters(in: .punctuationCharacters), sources: [transcripts[j].model]))
            }
            let range = trimmed(guess, NSRange(location: words[r.lowerBound].range.location, length: NSMaxRange(words[r.upperBound].range) - words[r.lowerBound].range.location))
            let ordered = readings.enumerated().sorted { ($0.element.sources.count, -$0.offset) > ($1.element.sources.count, -$1.offset) }.map(\.element)
            return Mark(kind: kind, word: (guess as NSString).substring(with: range), location: range.location, length: range.length,
                        sources: kind == .llm ? [llm!] : have.map { transcripts[$0].model }, readings: Array(ordered.prefix(9)), outcome: .notLookedAt)
        }
    }
    /// The range without the punctuation at either end, as in "ten" of "ten?".
    public static func trimmed(_ text: String, _ range: NSRange) -> NSRange {
        let source = text as NSString
        var start = range.location, end = NSMaxRange(range)
        func punctuation(_ i: Int) -> Bool { UnicodeScalar(source.character(at: i)).map(CharacterSet.punctuationCharacters.contains) ?? false }
        while start < end, punctuation(start) { start += 1 }
        while end > start, punctuation(end - 1) { end -= 1 }
        return NSRange(location: start, length: end - start)
    }
}

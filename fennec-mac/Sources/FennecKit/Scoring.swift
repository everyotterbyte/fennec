import Foundation

public enum Words {
    public struct Token: Sendable, Equatable { public let text: String; public let range: NSRange }
    public static func tokens(_ text: String, normalized: Bool = false) -> [Token] {
        let source = text as NSString
        return try! NSRegularExpression(pattern: "\\S+").matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap {
            let word = source.substring(with: $0.range)
            let value = normalized ? String(word.lowercased().unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) }) : word
            return value.isEmpty ? nil : Token(text: value, range: $0.range)
        }
    }
    public static func distance(_ a: [String], _ b: [String]) -> Int { row(a, b).last! }
    private static func row(_ a: [String], _ b: [String]) -> [Int] {
        var previous = Array(0...b.count)
        for (i, word) in a.enumerated() {
            var current = [Int](repeating: 0, count: b.count + 1); current[0] = i + 1
            for (j, other) in b.enumerated() { current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (word == other ? 0 : 1)) }
            previous = current
        }
        return previous
    }
    public struct Pair: Sendable, Equatable { public let reference: Int?; public let hypothesis: Int? }
    // Hirschberg alignment keeps memory linear even for very long dictations.
    public static func align(_ a: [String], _ b: [String]) -> [Pair] {
        func split(_ a: [String], _ b: [String], _ x: Int, _ y: Int) -> [Pair] {
            if a.isEmpty { return b.indices.map { Pair(reference: nil, hypothesis: y + $0) } }
            if b.isEmpty { return a.indices.map { Pair(reference: x + $0, hypothesis: nil) } }
            if a.count == 1 || b.count == 1 {
                var grid = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
                for i in 0...a.count { grid[i][0] = i }; for j in 0...b.count { grid[0][j] = j }
                for i in 1...a.count { for j in 1...b.count { grid[i][j] = min(grid[i-1][j]+1, grid[i][j-1]+1, grid[i-1][j-1]+(a[i-1] == b[j-1] ? 0 : 1)) } }
                var i = a.count, j = b.count, result: [Pair] = []
                while i > 0 || j > 0 {
                    if i > 0, j > 0, grid[i][j] == grid[i-1][j-1] + (a[i-1] == b[j-1] ? 0 : 1) { result.append(Pair(reference: x+i-1, hypothesis: y+j-1)); i -= 1; j -= 1 }
                    else if i > 0, grid[i][j] == grid[i-1][j]+1 { result.append(Pair(reference: x+i-1, hypothesis: nil)); i -= 1 }
                    else { result.append(Pair(reference: nil, hypothesis: y+j-1)); j -= 1 }
                }
                return result.reversed()
            }
            let middle = a.count / 2
            let left = row(Array(a.prefix(middle)), b), right = row(Array(a.suffix(a.count-middle).reversed()), Array(b.reversed()))
            let cut = (0...b.count).min { left[$0] + right[b.count-$0] < left[$1] + right[b.count-$1] }!
            return split(Array(a.prefix(middle)), Array(b.prefix(cut)), x, y) + split(Array(a.suffix(a.count-middle)), Array(b.suffix(b.count-cut)), x+middle, y+cut)
        }
        return split(a, b, 0, 0)
    }
    /// What `heard` has at each word of `base`, compared normalized: the indices of its tokens aligned to the word. A word
    /// it adds joins a neighbour the two disagree on, so "fizzy oh" stands against "physio"; one between two words they
    /// agree on goes in `gaps[i]`, before base word i.
    public static func spans(_ base: [Token], _ heard: [Token]) -> (words: [[Int]], gaps: [[Int]]) {
        var words = [[Int]](repeating: [], count: base.count), gaps = [[Int]](repeating: [], count: base.count + 1)
        var added: [Int] = [], previous: Int?
        func same(_ r: Int) -> Bool { words[r].count == 1 && heard[words[r][0]].text == base[r].text }
        for pair in align(base.map(\.text), heard.map(\.text)) {
            guard let r = pair.reference else { added.append(pair.hypothesis!); continue }
            if let h = pair.hypothesis { words[r].append(h) }
            if !added.isEmpty {
                if let p = previous, !same(p) { words[p] += added } else if !same(r) { words[r] = added + words[r] } else { gaps[r] = added }
                added = []
            }
            previous = r
        }
        if !added.isEmpty { if let p = previous, !same(p) { words[p] += added } else { gaps[base.count] = added } }
        return (words, gaps)
    }
    /// The tokens at `indices` of `text`, as written, and their normalized form.
    static func phrase(_ text: String, _ tokens: [Token], _ indices: [Int]) -> (text: String, key: String) {
        guard let first = indices.first, let last = indices.last else { return ("", "") }
        let range = NSRange(location: tokens[first].range.location, length: NSMaxRange(tokens[last].range) - tokens[first].range.location)
        return ((text as NSString).substring(with: range), indices.map { tokens[$0].text }.joined(separator: " "))
    }
    /// Consensus combining: the transcripts aligned word by word, each position taking the words most of them have.
    /// An even split takes the words of the first model in `ranking` (indices into `texts`, most trusted first: the
    /// speaker's own model, then the fewest words wrong on dictations) that has one of them.
    public static func consensus(_ texts: [String], ranking: [Int] = []) -> String {
        guard texts.count > 1 else { return texts.first ?? "" }
        let order = ranking.filter(texts.indices.contains) + texts.indices.filter { !ranking.contains($0) }
        let tokens = texts.map { Self.tokens($0, normalized: true) }
        // The transcript with the fewest edits to all the others is the backbone the rest are aligned to.
        var totals = [Int](repeating: 0, count: texts.count)
        for i in texts.indices { for j in texts.indices where j > i { let edits = distance(tokens[i].map(\.text), tokens[j].map(\.text)); totals[i] += edits; totals[j] += edits } }
        let backbone = order.min { totals[$0] < totals[$1] }!
        let spans = tokens.map { Self.spans(tokens[backbone], $0) }
        /// The winning words: the model they're taken from and its token indices.
        func vote(_ heard: [[Int]]) -> (model: Int, indices: [Int])? {
            let phrases = heard.enumerated().map { phrase(texts[$0], tokens[$0], $1) }
            var counts: [String: Int] = [:]
            for p in phrases { counts[p.key, default: 0] += 1 }
            let most = counts.values.max()!
            let key = phrases[order.first { counts[phrases[$0].key] == most }!].key
            guard !key.isEmpty else { return nil }
            // Written the way most of the models with these words write them, so "ten?" keeps its question mark.
            var written: [String: Int] = [:]
            for p in phrases where p.key == key { written[p.text, default: 0] += 1 }
            let common = written.values.max()!
            let model = order.first { phrases[$0].key == key && written[phrases[$0].text] == common }!
            return (model, heard[model])
        }
        var parts: [(model: Int, indices: [Int])] = []
        for i in 0...tokens[backbone].count {
            if let part = vote(spans.map { $0.gaps[i] }) { parts.append(part) }
            if i < tokens[backbone].count, let part = vote(spans.map { $0.words[i] }) { parts.append(part) }
        }
        // Between words taken from the same model one after the other, and before its first word and after its last, the
        // model's own text, so punctuation that stands alone ("it — today", "Hello , world !") is kept.
        func text(_ m: Int, from: Int, to: Int) -> String { (texts[m] as NSString).substring(with: NSRange(location: from, length: to - from)) }
        var result = ""
        for (k, part) in parts.enumerated() {
            let m = part.model, first = tokens[m][part.indices.first!].range, last = tokens[m][part.indices.last!].range
            if k == 0 { result += part.indices.first == 0 ? text(m, from: 0, to: first.location).replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression) : "" }
            else if parts[k - 1].model == m, let end = parts[k - 1].indices.last, end + 1 == part.indices.first {
                result += text(m, from: NSMaxRange(tokens[m][end].range), to: first.location)
            } else { result += " " }
            result += phrase(texts[m], tokens[m], part.indices).text
            if k == parts.count - 1, part.indices.last == tokens[m].count - 1 {
                result += text(m, from: NSMaxRange(last), to: (texts[m] as NSString).length).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }
        }
        return result
    }
}

public struct Score: Sendable {
    public var errors = 0, words = 0, count = 0
    /// Of `count`, the dictations held out from the speaker's model's training, counted though recorded before it.
    public var heldout = 0
    public var latencies: [Double] = []
    /// For the guess shown in review: when it reached the speaker, the slowest transcript it was made from, plus the LLM.
    public var totals: [Double] = []
    /// Under this many dictations a score is early: too few to trust.
    public static let trusted = 30
    public var early: Bool { count < Self.trusted }
    public var wer: Double? { count == 0 ? nil : Double(errors) / Double(max(1, words)) }
    public var median: Double? { Self.median(latencies) }
    public var medianTotal: Double? { Self.median(totals) }
    static func median(_ values: [Double]) -> Double? { guard !values.isEmpty else { return nil }; let sorted = values.sorted(), mid = sorted.count/2; return sorted.count % 2 == 0 ? (sorted[mid-1]+sorted[mid])/2 : sorted[mid] }
    public mutating func add(reference: String, hypothesis: String, latency: Double) {
        let a = Words.tokens(reference, normalized: true).map(\.text), b = Words.tokens(hypothesis, normalized: true).map(\.text)
        errors += Words.distance(a, b); words += a.count; count += 1; latencies.append(latency)
    }
    public init() {}
}

/// Every model's latest result on a take and its reference, as Setup's voice test and Tune rank them.
public enum TestResults {
    public struct Result: Sendable {
        public let text: String?
        public let latency: Double
        /// The request failed because the network or OpenRouter couldn't be reached, not because the model failed.
        public let unreachable: Bool
        /// The voice test stopped waiting for an answer: it counts as hearing nothing, like a failure.
        public let timedOut: Bool
        public init(text: String?, latency: Double, unreachable: Bool = false, timedOut: Bool = false) { self.text = text; self.latency = latency; self.unreachable = unreachable; self.timedOut = timedOut }
    }
    public struct Take: Sendable {
        /// The recording.
        public let id: String
        public let reference: String
        public let results: [String: Result]
        public init(id: String, reference: String, results: [String: Result]) { self.id = id; self.reference = reference; self.results = results }
    }
}

/// Setup's voice test ranking (spec › Scoring › Voice test ranking). Each model's score is its words heard
/// right, 100% − WER, over the phrases every model has answered; a failed request hears nothing. The top 4
/// are the models that hear the most words between them, so a model with a lower score can be in it.
/// From 10 phrases the phrases are resampled 400 times to see how settled the top 4 is and where each score
/// could land. A standing follows from the one before it, so the bar and the scale never jump back.
public enum VoiceRanking {
    public static let size = 4, minimum = 10, resamples = 400
    /// Where the bar's mark sits: it grows evenly to it over the first 10 phrases.
    public static let mark = 1.0 / 3
    /// Resamples whose top 4 swaps models within this many points of each other count as agreeing.
    public static let swap = 4.0

    public struct Answer: Sendable, Equatable {
        /// Nil: the request failed for good.
        public let text: String?
        public let latency: Double
        public init(text: String?, latency: Double) { self.text = text; self.latency = latency }
    }
    public struct Phrase: Sendable, Equatable {
        public let reference: String
        public let answers: [String: Answer]
        public init(reference: String, answers: [String: Answer]) { self.reference = reference; self.answers = answers }
    }
    public struct Row: Sendable, Equatable, Codable {
        /// Words heard right, 0–100.
        public var score: Double
        /// Where the score lands in 90% of resamples, from 10 phrases.
        public var low: Double?, high: Double?
        public var failures = 0
        public var median: Double?
    }
    public struct Standing: Sendable, Equatable, Codable {
        /// The phrases scored: every model answered or failed for good.
        public var phrases = 0
        /// The top 4 in the order picked, then the rest by score.
        public var order: [String] = []
        public var top: [String] = []
        public var rows: [String: Row] = [:]
        /// The share of resamples that pick the same top 4, from 10 phrases.
        public var agreement: Double?
        /// The same top 4 at least 90% agreed on two phrases running; settled stays while that top 4 does.
        public var settled = false
        /// The "Recorded enough?" bar, 0–1; it never goes back.
        public var fill = 0.0
        /// The scale's low end, in points.
        public var floor = 50.0
        public init(models: [String] = []) { order = models }
        /// "Recorded enough?" in one word.
        public var word: String { settled ? "Yes" : (agreement ?? 0) >= 0.9 || fill >= 0.8 ? "Almost" : "Not yet" }
        public var canStop: Bool { phrases >= VoiceRanking.minimum }
    }

    /// Every standing from no phrases to all of them, reusing `earlier` standings whose phrases are unchanged. `families`
    /// maps a model to its family; a model missing from it is a family of its own.
    public static func standings(_ phrases: [Phrase], models: [String], families: [String: String] = [:], earlier: [Standing] = [], earlierPhrases: [Phrase] = []) -> [Standing] {
        let same = zip(phrases, earlierPhrases).prefix { $0 == $1 }.count
        var result = earlier.first?.order.sorted() == models.sorted() ? Array(earlier.prefix(min(same, earlier.count - 1) + 1)) : [Standing(models: models)]
        let data = Table(phrases, models: models, families: models.map { families[$0] ?? $0 })
        while result.count <= phrases.count { result.append(next(after: result.last!, data: data, count: result.count)) }
        return result
    }

    /// Per phrase and model: words wrong, which reference words it got right (a bit set), and failure.
    struct Table {
        let models: [String], families: [String]
        var words: [Int] = [], errors: [[Int]] = [], right: [[[UInt64]]] = [], failed: [[Bool]] = [], latencies: [[Double?]] = []
        init(_ phrases: [Phrase], models: [String], families: [String]) {
            self.models = models; self.families = families
            for phrase in phrases {
                let reference = Words.tokens(phrase.reference, normalized: true).map(\.text)
                words.append(reference.count)
                var phraseErrors: [Int] = [], phraseRight: [[UInt64]] = [], phraseFailed: [Bool] = [], phraseLatencies: [Double?] = []
                for model in models {
                    var bits = [UInt64](repeating: 0, count: reference.count / 64 + 1)
                    if let text = phrase.answers[model]?.text {
                        let heard = Words.tokens(text, normalized: true).map(\.text)
                        for pair in Words.align(reference, heard) { if let r = pair.reference, let h = pair.hypothesis, reference[r] == heard[h] { bits[r / 64] |= 1 << UInt64(r % 64) } }
                        phraseErrors.append(Words.distance(reference, heard)); phraseFailed.append(false); phraseLatencies.append(phrase.answers[model]?.latency)
                    } else { phraseErrors.append(reference.count); phraseFailed.append(true); phraseLatencies.append(nil) }
                    phraseRight.append(bits)
                }
                errors.append(phraseErrors); right.append(phraseRight); failed.append(phraseFailed); latencies.append(phraseLatencies)
            }
        }
        /// Scores (words heard right) with each phrase counted `counts[p]` times.
        func scores(_ counts: [Int]) -> [Double] {
            let total = zip(words, counts).reduce(0) { $0 + $1.0 * $1.1 }
            return models.indices.map { m in
                let wrong = counts.indices.reduce(0) { $0 + errors[$1][m] * counts[$1] }
                return total == 0 ? 0 : max(0, 100 * (1 - Double(wrong) / Double(total)))
            }
        }
        /// The top 4 for these counts, one per family: the most accurate model, then whoever adds the most words the chosen ones
        /// all missed. A model failing more than 10% of its requests is never chosen.
        func pick(_ counts: [Int], scores: [Double], medians: [Double]) -> [Int] {
            let requests = counts.reduce(0, +)
            var candidates = models.indices.filter { m in counts.indices.reduce(0) { $0 + (failed[$1][m] ? counts[$1] : 0) } * 10 <= requests }
            guard let first = candidates.min(by: { (-scores[$0], medians[$0], models[$0]) < (-scores[$1], medians[$1], models[$1]) }) else { return [] }
            var chosen = [first]; candidates.removeAll { families[$0] == families[first] }
            var covered = right.map { $0[first] }
            while chosen.count < size, !candidates.isEmpty {
                let gains = candidates.map { m in
                    (m, counts.indices.reduce(0) { total, p in
                        counts[p] == 0 ? total : total + counts[p] * zip(right[p][m], covered[p]).reduce(0) { $0 + ($1.0 & ~$1.1).nonzeroBitCount }
                    })
                }
                let next = gains.min { (-$0.1, -scores[$0.0], medians[$0.0], models[$0.0]) < (-$1.1, -scores[$1.0], medians[$1.0], models[$1.0]) }!.0
                chosen.append(next); candidates.removeAll { families[$0] == families[next] }
                covered = covered.indices.map { p in zip(covered[p], right[p][next]).map { $0 | $1 } }
            }
            return chosen
        }
    }

    /// The same top 4 on two phrases running, each picked again by at least 90% of resamples.
    public static func agrees(_ standing: Standing, after previous: Standing) -> Bool {
        (standing.agreement ?? 0) >= 0.9 && (previous.agreement ?? 0) >= 0.9 && Set(standing.top) == Set(previous.top)
    }

    /// A deterministic generator, so a phrase count always resamples the same way.
    struct SplitMix { var state: UInt64; mutating func next() -> UInt64 { state &+= 0x9E37_79B9_7F4A_7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) } }

    static func next(after previous: Standing, data: Table, count n: Int) -> Standing {
        let models = data.models
        let counts = (0..<data.words.count).map { $0 < n ? 1 : 0 }
        let scores = data.scores(counts)
        let medians = models.indices.map { m -> Double in
            var score = Score(); score.latencies = (0..<n).compactMap { data.latencies[$0][m] }; return score.median ?? .infinity
        }
        let top = data.pick(counts, scores: scores, medians: medians)
        var standing = Standing(); standing.phrases = n
        standing.top = top.map { models[$0] }
        // The rest by score; scores equal to one decimal keep the order they had.
        let earlier = Dictionary(uniqueKeysWithValues: previous.order.enumerated().map { ($1, $0) })
        let rest = models.indices.filter { !top.contains($0) }.sorted {
            (-(scores[$0] * 10).rounded(), earlier[models[$0]] ?? .max) < (-(scores[$1] * 10).rounded(), earlier[models[$1]] ?? .max)
        }
        standing.order = standing.top + rest.map { models[$0] }
        for m in models.indices {
            standing.rows[models[m]] = Row(score: scores[m], failures: (0..<n).filter { data.failed[$0][m] }.count, median: medians[m].isFinite ? medians[m] : nil)
        }
        if n >= minimum, !top.isEmpty {
            var random = SplitMix(state: UInt64(n) &* 977), agree = 0, seen = [[Double]](repeating: [], count: models.count)
            for _ in 0..<resamples {
                var sample = [Int](repeating: 0, count: data.words.count)
                for _ in 0..<n { sample[Int(random.next() % UInt64(n))] += 1 }
                let theirScores = data.scores(sample), theirs = data.pick(sample, scores: theirScores, medians: medians)
                for m in models.indices { seen[m].append(theirScores[m]) }
                // A swap between models within `swap` points (on the current scores, inclusive) counts as the same top 4.
                let ins = theirs.filter { !top.contains($0) }.sorted { scores[$0] > scores[$1] }
                let outs = top.filter { !theirs.contains($0) }.sorted { scores[$0] > scores[$1] }
                if ins.count == outs.count, zip(ins, outs).allSatisfy({ abs(scores[$0] - scores[$1]) <= swap + 1e-9 }) { agree += 1 }
            }
            for m in models.indices {
                let sorted = seen[m].sorted()
                standing.rows[models[m]]?.low = sorted[resamples / 20]; standing.rows[models[m]]?.high = sorted[resamples * 19 / 20]
            }
            standing.agreement = Double(agree) / Double(resamples)
        }
        // Settled belongs to this top 4: it stays settled only while the same four models hold it.
        standing.settled = agrees(standing, after: previous) || previous.settled && Set(previous.top) == Set(standing.top)
        if n < minimum { standing.fill = mark * Double(n) / Double(minimum) }
        else if standing.settled { standing.fill = 1 }
        else {
            let aim = mark + (0.95 - mark) * max(0, min(1, ((standing.agreement ?? 0) - 0.5) / 0.4))
            standing.fill = max(previous.fill, previous.fill + (0.95 - previous.fill) * 0.08, min(aim, previous.fill + 0.15))
        }
        // The scale's low end: the lowest score or band end, rounded down to a ten, at most 80 and never below 50
        // (hearing under half the words is no use), leaving out models that failed more than 10% of their requests.
        // It drops at once and rises only once every counted score is 15 points clear, so the dots don't jump.
        let low = standing.rows.values.filter { $0.failures * 10 <= n }.map { $0.low ?? $0.score }.min() ?? 100
        let floor = max(50, min(80, (low / 10).rounded(.down) * 10))
        standing.floor = n == 1 || floor < previous.floor || low >= previous.floor + 15 ? floor : previous.floor
        return standing
    }
}

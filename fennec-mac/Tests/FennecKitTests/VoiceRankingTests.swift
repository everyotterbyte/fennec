import Testing
@testable import FennecKit

// MARK: Setup's voice test ranking

/// Phrase `i` of ten words; each model misses the listed word positions, or fails (no answer).
private func rankingPhrase(_ i: Int, _ misses: [String: [Int]], failed: Set<String> = [], latency: [String: Double] = [:]) -> VoiceRanking.Phrase {
    let words = (0..<10).map { "p\(i)w\($0)" }
    var answers = misses.mapValues { missed in VoiceRanking.Answer(text: words.enumerated().map { missed.contains($0.offset) ? "zz" : $0.element }.joined(separator: " "), latency: 1) }
    for (model, seconds) in latency { answers[model] = .init(text: answers[model]?.text, latency: seconds) }
    for model in failed { answers[model] = .init(text: nil, latency: 1) }
    return .init(reference: words.joined(separator: " "), answers: answers)
}

@Test func rankingPicksTheBestScores() {
    // A misses word 0; B makes A's mistake and a few more; C misses word 1 but hears word 0; D misses words 3 and 4;
    // E would be perfect but fails on every other phrase, so it isn't a candidate; F is far behind.
    let phrases = (0..<12).map { i in
        rankingPhrase(i, ["A": [0], "B": i == 0 ? [0, 5] : [0], "C": i % 2 == 0 ? [1, 2] : [1], "D": [3, 4], "E": [], "F": [1, 2, 3, 4, 5]], failed: i % 2 == 0 ? ["E"] : [])
    }
    let models = ["A", "B", "C", "D", "E", "F"]
    let standings = VoiceRanking.standings(phrases, models: models)
    #expect(standings.count == 13 && standings[0].order == models && standings[0].phrases == 0)
    let last = standings[12]
    // The best scores, in order, though B makes A's mistakes and C hears what A misses.
    #expect(last.top == ["A", "B", "C", "D"])
    #expect(last.rows["C"]!.score < last.rows["B"]!.score)
    // E and F both score 50; F was ahead after the first phrase (E failed it), and equal scores keep their earlier order.
    #expect(last.order == ["A", "B", "C", "D", "F", "E"])
    // A failed request hears nothing.
    #expect(abs(last.rows["E"]!.score - 50) < 1e-9 && last.rows["E"]!.failures == 6)
    // F scores 50, 40 points behind the best, and still takes a free place.
    let few = VoiceRanking.standings(phrases.map { .init(reference: $0.reference, answers: $0.answers.filter { ["A", "F"].contains($0.key) }) }, models: ["A", "F"])
    #expect(few.last!.top == ["A", "F"])
}

@Test func rankingTopFourIsOnePerFamilyAndLabEvenWhenOneModelIsFarAhead() {
    // A hears 90% of the words, the others half or less, and each hears word 0, which A misses. B is another version
    // of A and D of C; E has no family, so it is its own. G hears everything it answers but fails 2 of 12 phrases,
    // more than 10%.
    let phrases = (0..<12).map { i in
        rankingPhrase(i, ["A": [0], "B": [1, 2, 3, 4, 5], "C": [1, 2, 3, 4, 5, 6], "D": [1, 2, 3, 4, 5, 6], "E": [1, 2, 3, 4, 5, 6, 7], "F": [1, 2, 3, 4, 5, 6, 7, 8], "G": []],
                      failed: i < 2 ? ["G"] : [])
    }
    let models = ["A", "B", "C", "D", "E", "F", "G"], families = ["A": "a", "B": "a", "C": "c", "D": "c", "F": "f", "G": "g"]
    let last = VoiceRanking.standings(phrases, models: models, families: families).last!
    #expect(last.top == ["A", "C", "E", "F"])
    #expect(last.rows["G"]!.score > last.rows["B"]!.score && last.rows["G"]!.failures == 2)
    // Fewer families than four: fewer models.
    #expect(VoiceRanking.standings(phrases, models: models, families: models.reduce(into: [:]) { $0[$1] = $1 == "G" ? "g" : "a" }).last!.top == ["A"])
    // One lab's models, of different families, are never two in the top 4 either.
    #expect(VoiceRanking.standings(phrases, models: models, families: families, labs: ["C": "lab", "E": "lab"]).last!.top == ["A", "C", "F"])
}

@Test func rankingSettlesOnTwoAgreeingPhrasesAndTheBarNeverGoesBack() {
    let phrases = (0..<12).map { rankingPhrase($0, ["A": [0], "B": [0], "C": [1], "D": [3, 4], "E": [1, 2, 3, 4, 5, 6]]) }
    let standings = VoiceRanking.standings(phrases, models: ["A", "B", "C", "D", "E"])
    // Before 10 phrases: no resampling, no bands, and the bar grows evenly to the mark.
    #expect(standings[9].agreement == nil && standings[9].rows["A"]?.low == nil && !standings[9].canStop)
    #expect(abs(standings[5].fill - VoiceRanking.mark / 2) < 1e-9 && standings[9].word == "Not yet")
    // From 10, every resample agrees: Almost at once, settled (Yes, full bar) on the second phrase running.
    #expect(standings[10].agreement == 1 && standings[10].word == "Almost" && !standings[10].settled && standings[10].canStop)
    #expect(standings[11].settled && standings[11].fill == 1 && standings[11].word == "Yes" && standings[12].settled)
    #expect(zip(standings, standings.dropFirst()).allSatisfy { $0.fill <= $1.fill })
    // The bands: where each score lands in 90% of resamples (identical phrases: exactly the score).
    #expect(standings[12].rows.values.allSatisfy { $0.low == $0.score && $0.high == $0.score })
    // Reusing the standings of unchanged phrases gives the same answer as starting over.
    let longer = phrases + [rankingPhrase(12, ["A": [0, 1], "B": [0], "C": [1], "D": [3], "E": [1, 2]])]
    #expect(VoiceRanking.standings(longer, models: ["A", "B", "C", "D", "E"], earlier: standings, earlierPhrases: phrases) == VoiceRanking.standings(longer, models: ["A", "B", "C", "D", "E"]))
}

@Test func rankingSettledBelongsToTheCurrentTopFour() {
    // A to E each miss their own words: settled on phrase 11. Then D fails phrases 12 and 13, more than 10%, and E
    // takes its place: that top 4 hasn't agreed on two phrases running, so it isn't settled, and the bar stays full.
    let phrases = (0..<13).map { i in
        rankingPhrase(i, ["A": [0], "B": [1, 2], "C": [3, 4, 5], "D": [6, 7, 8, 9], "E": [1, 2, 3, 4, 5, 6, 7]], failed: i >= 11 ? ["D"] : [])
    }
    let models = ["A", "B", "C", "D", "E"], standings = VoiceRanking.standings(phrases, models: models)
    #expect(standings[11].settled && standings[11].top == ["A", "B", "C", "D"])
    #expect(standings[13].top == ["A", "B", "C", "E"] && !standings[13].settled && standings[13].fill == 1)
}

@Test func rankingUncertainTopFourIsNotSettledAndBandsWiden() {
    // Models whose mistakes vary from phrase to phrase, more than `swap` points apart: resamples disagree on the top 4.
    let phrases = (0..<14).map { i in
        rankingPhrase(i, ["A": [i % 10], "B": i % 3 == 0 ? [1, 2, 3, 4, 5, 6] : [], "C": i % 2 == 0 ? [4, 5, 6, 7] : [], "D": i % 4 == 0 ? [6, 7, 8, 9, 0, 1, 2, 3] : [],
                          "E": i % 5 == 0 ? [] : [7, 8, 9, 0]])
    }
    let last = VoiceRanking.standings(phrases, models: ["A", "B", "C", "D", "E"]).last!
    #expect(last.agreement! < 0.9 && !last.settled && last.word != "Yes")
    #expect(last.rows.values.contains { $0.low! < $0.score && $0.high! > $0.score })
}

@Test func rankingBreaksTiesAndKeepsEqualScoresInTheirEarlierOrder() {
    // Equal scores: the faster median first, then the ID.
    let same = (0..<3).map { rankingPhrase($0, ["Y": [0], "X": [0], "Z": [0]], latency: ["Z": 0.5]) }
    #expect(VoiceRanking.standings(same, models: ["Y", "X", "Z"]).last!.top.first == "Z")
    let tied = (0..<3).map { rankingPhrase($0, ["Y": [0], "X": [0]]) }
    #expect(VoiceRanking.standings(tied, models: ["Y", "X"]).last!.top.first == "X")
    // Outside the top 4, scores equal to one decimal keep the order they had (here, the order given).
    let rest = (0..<3).map { rankingPhrase($0, ["A": [], "B": [], "C": [], "D": [], "N": [0, 1], "M": [0, 1]]) }
    #expect(Array(VoiceRanking.standings(rest, models: ["A", "B", "C", "D", "N", "M"]).last!.order.suffix(2)) == ["N", "M"])
}

@Test func rankingScaleDropsAtOnceAndRisesOnlyWhenEveryScoreIsWellClear() {
    let phrases = [rankingPhrase(0, ["P": [], "Q": []]), rankingPhrase(1, ["P": [], "Q": Array(0..<10)]),
                   rankingPhrase(2, ["P": [], "Q": [0, 1]]), rankingPhrase(3, ["P": [], "Q": []])]
    let floors = VoiceRanking.standings(phrases, models: ["P", "Q"]).map(\.floor)
    // 100 → at most 80; Q at 50 → 50 at once; Q at 60 isn't 15 points clear → stays 50; Q at 70 is → 70.
    #expect(floors == [50, 80, 50, 50, 70])
    // A model failing more than 10% of its requests doesn't stretch the scale, though it scores 50.
    let failing = (0..<4).map { rankingPhrase($0, ["P": [], "R": []], failed: $0 % 2 == 1 ? ["R"] : []) }
    let standings = VoiceRanking.standings(failing, models: ["P", "R"])
    #expect(standings.map(\.floor) == [50, 80, 80, 80, 80] && abs(standings[4].rows["R"]!.score - 50) < 1e-9)
    // A model that answers but hears nothing stops the scale at 50%.
    let filler = (0..<3).map { rankingPhrase($0, ["P": [], "W": Array(0..<10)]) }
    #expect(VoiceRanking.standings(filler, models: ["P", "W"]).map(\.floor) == [50, 50, 50, 50])
}

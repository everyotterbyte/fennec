import CryptoKit
import Foundation

/// Which slice fennec-trainer puts a take in by its text, mirrored from fennec_trainer/export.py `_slice`: the SHA-256 of
/// the normalized text (UTF-8), its first 8 bytes big-endian over 2^64, dev under DEV_SHARE, held out under DEV_SHARE +
/// HELDOUT_SHARE, training above. Fennec uses it to tell which dictations a model of the voice was never trained on
/// when no server listed them (spec › Fine-tuned models). Changing the rule on either side needs the other too; the
/// shared vectors in both projects' tests break when they differ.
public enum TrainerSlice: String, Sendable {
    case train, dev, heldout
    /// export.py's DEV_SHARE and HELDOUT_SHARE.
    public static let devShare = 0.1, heldoutShare = 0.1
    /// The slice, only for a text the rule can be trusted on: every scalar in blocks fully assigned since Unicode 6.3,
    /// whose categories, decompositions and case don't move between the Unicode versions Python and macOS run (ASCII,
    /// Latin-1, Latin Extended-A and -B, combining diacritics, General Punctuation, €). Nil for anything else.
    public static func of(_ text: String) -> TrainerSlice? {
        text.unicodeScalars.allSatisfy { c in stable.contains { $0.contains(c.value) } } ? TrainerSlice(text: text) : nil
    }
    private static let stable: [ClosedRange<UInt32>] = [0...0x24F, 0x300...0x36F, 0x2000...0x2064, 0x2066...0x206F, 0x20AC...0x20AC]
    public init(text: String) {
        let digest = Array(SHA256.hash(data: Data(TrainerText.normalize(text).utf8)))
        // Exact: a UInt64 rounded to a Double, then divided by a power of two, is Python's correctly rounded int / 2**64.
        let h = Double(digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) / 0x1p64
        self = h < Self.devShare ? .dev : h < Self.devShare + Self.heldoutShare ? .heldout : .train
    }
}

/// fennec_trainer/evaluate.py `normalize`: parentheses to spaces, camelCase split, then whisper_normalizer 0.1.15's
/// `EnglishTextNormalizer` (OpenAI Whisper's English normalizer: its numbers, spellings and symbols), ported step by step
/// on Unicode scalars as Python works on code points. Python's regex classes are spelled out where ICU's differ: `\b`
/// and `\w` are Python's (letters, numbers, `_`), `\s` is Python's `str.isspace`. The one known difference, outside
/// ordinary dictation: the two may run different Unicode versions.
public enum TrainerText {
    public static func normalize(_ text: String) -> String {
        let text = sub(camel, text.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " "), " ")
        return split(english(text)).joined(separator: " ")
    }

    // MARK: Python's classes and helpers

    private static let word = "[\\p{L}\\p{N}_]"
    /// Python's `\b` on a str pattern.
    private static let b = "(?:(?<=\(word))(?!\(word))|(?<!\(word))(?=\(word)))"
    /// Python's `\s` on a str pattern: `str.isspace`.
    private static let s = "[\\p{White_Space}\\x{1C}-\\x{1F}]"
    private static func isSpace(_ c: Unicode.Scalar) -> Bool { c.properties.isWhitespace || (0x1C...0x1F).contains(c.value) }
    /// `str.split()`.
    static func split(_ text: String) -> [String] {
        var words: [String] = [], current = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            if isSpace(c) { if !current.isEmpty { words.append(String(current)); current = .init() } } else { current.append(c) }
        }
        if !current.isEmpty { words.append(String(current)) }
        return words
    }
    private static func re(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    /// `re.sub` with a template (`$1` for `\1`).
    private static func sub(_ regex: NSRegularExpression, _ text: String, _ template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
    /// `re.sub` with a function of the match's groups.
    private static func sub(_ regex: NSRegularExpression, _ text: String, _ replace: ([String]) -> String) -> String {
        let ns = text as NSString
        var out = "", last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += replace((0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) })
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
    /// `re.split`, for a pattern without groups.
    private static func split(_ regex: NSRegularExpression, _ text: String) -> [String] {
        let ns = text as NSString
        var parts: [String] = [], last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            parts.append(ns.substring(with: NSRange(location: last, length: m.range.location - last))); last = m.range.location + m.range.length
        }
        return parts + [ns.substring(from: last)]
    }

    // MARK: evaluate.py and EnglishTextNormalizer

    private static let camel = re("(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z]{2,})")
    private static let brackets = re("[<\\[][^>\\]]*[>\\]]"), parentheses = re("\\(([^)]+?)\\)")
    private static let fillers = re("\(b)(hmm|mm|mhm|mmm|uh|um)\(b)"), spaceApostrophe = re("\(s)+'")
    private static let replacers: [(NSRegularExpression, String)] = [
        ("won't", "will not"), ("can't", "can not"), ("let's", "let us"), ("ain't", "aint"), ("y'all", "you all"), ("wanna", "want to"),
        ("kinda", "kind of"), ("sorta", "sort of"), ("dunno", "do not know"), ("gotta", "got to"), ("gonna", "going to"),
        ("i'ma", "i am going to"), ("imma", "i am going to"), ("woulda", "would have"), ("coulda", "could have"),
        ("shoulda", "should have"), ("cause", "because"), ("ma'am", "madam"), ("mr", "mister "), ("mrs", "missus "),
        ("st", "saint "), ("dr", "doctor "), ("prof", "professor "), ("capt", "captain "), ("gov", "governor "),
        ("ald", "alderman "), ("gen", "general "), ("sen", "senator "), ("rep", "representative "), ("pres", "president "),
        ("rev", "reverend "), ("hon", "honorable "), ("asst", "assistant "), ("assoc", "associate "), ("lt", "lieutenant "),
        ("col", "colonel "), ("jr", "junior "), ("sr", "senior "), ("esq", "esquire ")
    ].map { (re("\(b)\($0.0)\(b)"), $0.1) } + [
        ("'d been", " had been"), ("'s been", " has been"), ("'d gone", " had gone"), ("'s gone", " has gone"),
        ("'d done", " had done"), ("'s got", " has got"),
        ("n't", " not"), ("'re", " are"), ("'s", " is"), ("'d", " would"), ("'ll", " will"), ("'t", " not"), ("'ve", " have"), ("'m", " am")
    ].map { (re("\($0.0)\(b)"), $0.1) }
    private static let digitComma = re("(\\d),(\\d)"), periods = re("\\.([^0-9]|$)")
    private static let loneSymbols = re("[.$¢€£]([^0-9])"), lonePercent = re("([^0-9])%"), spaces = re("\(s)+")

    static func english(_ text: String) -> String {
        var t = lower(text)
        t = sub(brackets, t, ""); t = sub(parentheses, t, ""); t = sub(fillers, t, ""); t = sub(spaceApostrophe, t, "'")
        for (regex, replacement) in replacers { t = sub(regex, t, replacement) }
        t = sub(digitComma, t, "$1$2"); t = sub(periods, t, " $1")
        t = removeSymbolsAndDiacritics(t, keep: ".%$¢€£")
        t = numbers(t)
        t = split(t).map { spellings[$0] ?? $0 }.joined(separator: " ")
        t = sub(loneSymbols, t, " $1"); t = sub(lonePercent, t, "$1 ")
        return sub(spaces, t, " ")
    }

    /// `str.lower()`: each code point's full lowercase mapping, and Σ as ς at the end of a word (Unicode's Final_Sigma).
    private static func lower(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        func cased(_ indices: some Sequence<Int>) -> Bool {
            for i in indices where !scalars[i].properties.isCaseIgnorable { return scalars[i].properties.isCased }
            return false
        }
        var out = String.UnicodeScalarView()
        for (i, c) in scalars.enumerated() {
            if c == "\u{03A3}", cased((0..<i).reversed()), !cased(i + 1..<scalars.count) { out.append("\u{03C2}") } else { out.append(contentsOf: c.properties.lowercaseMapping.unicodeScalars) }
        }
        return String(out)
    }

    static let spellings: [String: String] = try! JSONDecoder().decode([String: String].self, from: Data(spellingJSON.utf8))

    /// basic.py's ADDITIONAL_DIACRITICS: letters NFKD doesn't take apart.
    private static let diacritics: [Unicode.Scalar: String] = [
        "œ": "oe", "Œ": "OE", "ø": "o", "Ø": "O", "æ": "ae", "Æ": "AE", "ß": "ss", "ẞ": "SS", "đ": "d", "Đ": "D", "ð": "d", "Ð": "D",
        "þ": "th", "Þ": "th", "ł": "l", "Ł": "L"
    ]
    /// basic.py `remove_symbols_and_diacritics`: NFKD, then marks, symbols and punctuation to a space and nonspacing marks
    /// dropped, except `keep`.
    private static func removeSymbolsAndDiacritics(_ text: String, keep: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
            if keep.unicodeScalars.contains(c) { out.append(c); continue }
            if let letters = diacritics[c] { out.append(contentsOf: letters.unicodeScalars); continue }
            switch c.properties.generalCategory {
            case .nonspacingMark: break
            case .spacingMark, .enclosingMark, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol, .connectorPunctuation, .dashPunctuation,
                 .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation: out.append(" ")
            default: out.append(c)
            }
        }
        return String(out)
    }

    // MARK: EnglishNumberNormalizer

    private static let onesNames = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
                                    "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let zeros: Set = ["o", "oh", "zero"]
    private static let ones = Dictionary(uniqueKeysWithValues: onesNames.enumerated().map { ($1, $0 + 1) })
    private static let onesSuffixed: [String: (Int, String)] = {
        var map = Dictionary(uniqueKeysWithValues: ones.map { ($0 == "six" ? "sixes" : $0 + "s", ($1, "s")) })
        for (name, ordinal) in ["zeroth": (0, "th"), "first": (1, "st"), "second": (2, "nd"), "third": (3, "rd"), "fifth": (5, "th"), "twelfth": (12, "th")] { map[name] = ordinal }
        for (name, value) in ones where value > 3 && value != 5 && value != 12 { map[name + (name.hasSuffix("t") ? "h" : "th")] = (value, "th") }
        return map
    }()
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
    private static let tensSuffixed: [String: (Int, String)] = {
        var map: [String: (Int, String)] = [:]
        for (name, value) in tens { map[name.replacingOccurrences(of: "y", with: "ies")] = (value, "s") }
        for (name, value) in tens { map[name.replacingOccurrences(of: "y", with: "ieth")] = (value, "th") }
        return map
    }()
    /// Each multiplier as its power of ten.
    private static let multipliers = ["hundred": 2, "thousand": 3, "million": 6, "billion": 9, "trillion": 12, "quadrillion": 15, "quintillion": 18,
                                      "sextillion": 21, "septillion": 24, "octillion": 27, "nonillion": 30, "decillion": 33]
    private static let multipliersSuffixed: [String: (Int, String)] = {
        var map: [String: (Int, String)] = [:]
        for (name, power) in multipliers { map[name + "s"] = (power, "s"); map[name + "th"] = (power, "th") }
        return map
    }()
    private static let decimals = zeros.union(ones.keys).union(tens.keys)
    private static let preceding = ["minus": "-", "negative": "-", "plus": "+", "positive": "+"]
    private static let following = ["pound": "£", "pounds": "£", "euro": "€", "euros": "€", "dollar": "$", "dollars": "$", "cent": "¢", "cents": "¢"]
    private static let prefixes: Set<Unicode.Scalar> = ["-", "+", "£", "€", "$", "¢"]
    private static let specials: Set = ["and", "double", "triple", "point"]
    private static let words: Set<String> = zeros.union(ones.keys).union(onesSuffixed.keys).union(tens.keys).union(tensSuffixed.keys)
        .union(multipliers.keys).union(multipliersSuffixed.keys).union(preceding.keys).union(following.keys).union(["per", "percent"]).union(specials)

    private static let andAHalf = re("\(b)and\(s)+a\(s)+half\(b)")
    private static let letterDigit = re("([a-z])([0-9])"), digitLetter = re("([0-9])([a-z])"), suffix = re("([0-9])\(s)+(st|nd|rd|th|s)\(b)")
    private static let cents = re("([€£$])([0-9]+) (?:and )?¢([0-9]{1,2})\(b)"), onlyCents = re("[€£$]0.([0-9]{1,2})\(b)"), one = re("\(b)1(s?)\(b)")

    static func numbers(_ text: String) -> String {
        // preprocess: "<number> and a half" to "<number> point five", spaces at number/letter boundaries but not before a suffix
        let segments = split(andAHalf, text)
        var results: [String] = []
        for (i, segment) in segments.enumerated() where !split(segment).isEmpty {
            results.append(segment)
            if i < segments.count - 1, let last = split(segment).last {
                results.append(decimals.contains(last) || multipliers[last] != nil ? "point five" : "and a half")
            }
        }
        var t = results.joined(separator: " ")
        t = sub(letterDigit, t, "$1 $2"); t = sub(digitLetter, t, "$1 $2"); t = sub(suffix, t, "$1$2")
        t = process(split(t)).joined(separator: " ")
        // postprocess: "$2 and ¢7" to "$2.07", "$0.07" to "¢7", and "one(s)" for "1(s)"
        t = sub(cents, t) { $0[1] + $0[2] + "." + String(format: "%02d", Int($0[3])!) }
        t = sub(onlyCents, t) { "¢" + String(Int($0[1])!) }
        return sub(one, t, "one$1")
    }

    /// A number as Python holds it: an int (decimal digits, no leading zeros) or a str.
    private enum Value {
        case int(String), str(String)
        var text: String { switch self { case .int(let digits), .str(let digits): digits } }
        /// `str(value or "")`.
        var orEmpty: String { switch self { case .int(let digits): digits == "0" ? "" : digits; case .str(let text): text } }
    }
    /// `^\d+(\.\d+)?$`.
    private static func isNumber(_ text: String) -> Bool {
        let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy { $0.properties.generalCategory == .decimalNumber } }
    }
    /// `Fraction(text)` for digits and dots: its whole part (canonical ASCII digits) and its decimals without trailing zeros.
    private static func fraction(_ text: String) -> (whole: String, decimals: String)? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, !(parts[0].isEmpty && (parts.count == 1 || parts[1].isEmpty)),
              parts.allSatisfy({ $0.unicodeScalars.allSatisfy { $0.properties.generalCategory == .decimalNumber } }) else { return nil }
        let ascii = parts.map { String($0.unicodeScalars.map { Character(String(Int($0.properties.numericValue!))) }) }
        var decimals = ascii.count == 2 ? ascii[1] : ""
        while decimals.hasSuffix("0") { decimals.removeLast() }
        return (canonical(ascii[0]), decimals)
    }
    /// `f * 10**power` when it is whole.
    private static func times(_ f: (whole: String, decimals: String), _ power: Int) -> String? {
        f.decimals.count <= power ? canonical(f.whole + f.decimals + String(repeating: "0", count: power - f.decimals.count)) : nil
    }
    private static func canonical(_ digits: String) -> String { let trimmed = digits.drop { $0 == "0" }; return trimmed.isEmpty ? "0" : String(trimmed) }
    private static func mod(_ digits: String, _ n: Int) -> Int { Int(digits.suffix(3))! % n }
    private static func add(_ a: String, _ b: String) -> String {
        let x = Array(a.reversed()), y = Array(b.reversed())
        var out: [Character] = [], carry = 0
        for i in 0..<max(x.count, y.count) {
            let sum = (i < x.count ? x[i].wholeNumberValue! : 0) + (i < y.count ? y[i].wholeNumberValue! : 0) + carry
            out.append(Character(String(sum % 10))); carry = sum / 10
        }
        if carry > 0 { out.append(Character(String(carry))) }
        return canonical(String(out.reversed()))
    }
    /// `value // 1000 * 1000 + value % 1000 * 10**power`.
    private static func scale(_ digits: String, _ power: Int) -> String {
        let residual = mod(digits, 1000), before = digits.count > 3 ? String(digits.dropLast(3)) + "000" : "0"
        return add(before, residual == 0 ? "0" : String(residual) + String(repeating: "0", count: power))
    }
    private static func dropLast(_ text: String) -> String { String(String.UnicodeScalarView(text.unicodeScalars.dropLast())) }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func process(_ list: [String]) -> [String] {
        var out: [String] = [], prefix: String?, value: Value?, skip = false
        func output(_ result: String) { out.append((prefix ?? "") + result); value = nil; prefix = nil }
        for (i, current) in list.enumerated() {
            if skip { skip = false; continue }
            let prev = i > 0 ? list[i - 1] : nil, next = i + 1 < list.count ? list[i + 1] : nil
            let nextIsNumeric = next.map(isNumber) ?? false, nextIsWord = next.map(words.contains) ?? false
            let prevInOnes = prev.map { ones[$0] != nil } ?? false, prevInTens = prev.map { tens[$0] != nil } ?? false
            let first = current.unicodeScalars.first!, hasPrefix = prefixes.contains(first)
            let bare = hasPrefix ? String(String.UnicodeScalarView(current.unicodeScalars.dropFirst())) : current
            if isNumber(bare) {
                // arabic numbers (potentially with signs and fractions)
                let f = fraction(bare)!
                if let v = value {
                    if case .str(let text) = v, text.hasSuffix(".") { value = .str(text + current); continue }
                    output(v.text)
                }
                if hasPrefix { prefix = String(first) }
                value = f.decimals.isEmpty ? .int(f.whole) : .str(bare)
            } else if !words.contains(current) {
                if let v = value { output(v.text) }
                output(current)
            } else if zeros.contains(current) {
                value = .str((value?.orEmpty ?? "") + "0")
            } else if let n = ones[current] {
                switch value {
                case nil: value = .int(String(n))
                case .some(let v) where { if case .str = v { true } else { prevInOnes } }():
                    value = .str(prevInTens && n < 10 ? dropLast(v.text) + String(n) : v.text + String(n))
                case .some(let v):
                    let d = v.text
                    value = mod(d, n < 10 ? 10 : 100) == 0 ? .int(add(d, String(n))) : .str(d + String(n))
                }
            } else if let (n, end) = onesSuffixed[current] {
                switch value {
                case nil: output(String(n) + end)
                case .some(let v) where { if case .str = v { true } else { prevInOnes } }():
                    output((prevInTens && n < 10 ? dropLast(v.text) + String(n) : v.text + String(n)) + end)
                case .some(let v):
                    let d = v.text
                    output((mod(d, n < 10 ? 10 : 100) == 0 ? add(d, String(n)) : d + String(n)) + end)
                }
                value = nil
            } else if let n = tens[current] {
                switch value {
                case nil: value = .int(String(n))
                case .str(let text)?: value = .str(text + String(n))
                case .int(let d)?: value = mod(d, 100) == 0 ? .int(add(d, String(n))) : .str(d + String(n))
                }
            } else if let (n, end) = tensSuffixed[current] {
                switch value {
                case nil: output(String(n) + end)
                case .str(let text)?: output(text + String(n) + end)
                case .int(let d)?: output((mod(d, 100) == 0 ? add(d, String(n)) : d + String(n)) + end)
                }
            } else if let power = multipliers[current] {
                let m = "1" + String(repeating: "0", count: power)
                if let v = value {
                    if case .int(let d) = v, d != "0" { value = .int(scale(d, power)) }
                    // a str, or 0
                    else if let f = fraction(v.text), let p = times(f, power) { value = .int(p) } else { output(v.text); value = .int(m) }
                } else { value = .int(m) }
            } else if let (power, end) = multipliersSuffixed[current] {
                let m = "1" + String(repeating: "0", count: power)
                switch value {
                case nil: output(m + end)
                case .str(let text)?:
                    if let f = fraction(text), let p = times(f, power) { output(p + end) } else { output(text); output(m + end) }
                case .int(let d)?: output(scale(d, power) + end)
                }
                value = nil
            } else if let sign = preceding[current] {
                // a sign only before a number
                if let v = value { output(v.text) }
                if nextIsWord || nextIsNumeric { prefix = sign } else { output(current) }
            } else if let currency = following[current] {
                // a currency only after a number
                if let v = value { prefix = currency; output(v.text) } else { output(current) }
            } else if current == "per" || current == "percent" {
                if let v = value {
                    if current == "percent" { output(v.text + "%") } else if next == "cent" { output(v.text + "%"); skip = true } else { output(v.text); output(current) }
                } else { output(current) }
            } else if !nextIsWord && !nextIsNumeric {
                // and, double, triple, point: only before something that can be a number
                if let v = value { output(v.text) }
                output(current)
            } else if current == "and" {
                // "and" after hundreds, thousands, … is dropped
                if !(prev.map { multipliers[$0] != nil } ?? false) { if let v = value { output(v.text) }; output(current) }
            } else if current == "double" || current == "triple" {
                if let next, ones[next] != nil || zeros.contains(next) {
                    value = .str((value?.orEmpty ?? "") + String(repeating: String(ones[next] ?? 0), count: current == "double" ? 2 : 3)); skip = true
                } else { if let v = value { output(v.text) }; output(current) }
            } else if let next, decimals.contains(next) || nextIsNumeric {
                value = .str((value?.orEmpty ?? "") + ".") // point
            }
        }
        if let v = value { output(v.text) }
        return out
    }
}

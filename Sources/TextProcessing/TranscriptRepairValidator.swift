import Foundation

public enum TranscriptRepairValidator {
    private static let wrappers = [("\"", "\""), ("“", "”"), ("'", "'"), ("‘", "’"), ("`", "`"), ("**", "**"), ("__", "__"), ("*", "*"), ("_", "_"), ("~~~", "~~~")]
    private static let prefixes = ["i cannot", "i can't", "i can’t", "i am unable", "i'm unable", "i’m unable", "sorry", "i apologize",
                        "i'm sorry", "i’m sorry", "i am sorry", "as an ai", "here is", "here’s", "here's", "repaired transcript:",
                        "corrected transcript:", "transcript:", "```", "> ", "# "]

    public enum Rejection: String, Sendable {
        case empty, wrapper, refusal, structure, length, negation, number, unrelatedEdit, excessiveEdits
    }

    public static func accepts(_ result: String, original: String) -> Bool {
        rejection(of: result, for: .init(text: original, vocabulary: .init())) == nil
    }

    private static let lexeme = try! NSRegularExpression(pattern: #"\d+(?:[.,]\d+)*|[\p{L}]+(?:'[\p{L}]+)?|[^\s]"#)
    private static let digits = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    private static let smallNumbers = digits + ["ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen",
                                                "seventeen", "eighteen", "nineteen"]
    private static let writtenNumbers = Dictionary(uniqueKeysWithValues: smallNumbers.enumerated().map { ($0.element, String($0.offset)) })
        .merging(["twenty": "20", "thirty": "30", "forty": "40", "fifty": "50", "sixty": "60", "seventy": "70",
                  "eighty": "80", "ninety": "90", "hundred": "100", "thousand": "1000", "million": "1000000",
                  "billion": "1000000000"]) { first, _ in first }
    private static let spellings = ["slash": "/", "dot": ".", "underscore": "_", "dash": "-", "gigabyte": "gb", "gigabytes": "gb",
                                    "megabyte": "mb", "megabytes": "mb", "kilobyte": "kb", "kilobytes": "kb", "percent": "%"]

    private static func normalized(_ text: String) -> [String] {
        let source = text.lowercased().replacingOccurrences(of: "’", with: "'") as NSString
        let words = lexeme.matches(in: source as String, range: NSRange(location: 0, length: source.length)).map {
            source.substring(with: $0.range)
        }
        var result: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            var value = writtenNumbers[word] ?? spellings[word] ?? word
            if value.first?.isNumber == true, index + 2 < words.count, words[index + 1] == "point",
               digits.contains(words[index + 2]) {
                value += "."
                index += 2
                while index < words.count, let digit = writtenNumbers[words[index]], digit.count == 1 {
                    value += digit
                    index += 1
                }
            } else { index += 1 }
            result.append(value)
        }
        return result
    }

    private static func isNegation(_ word: String) -> Bool {
        ["not", "no", "never", "cannot", "without", "neither", "nor"].contains(word) || word.hasSuffix("n't")
    }

    /// Align unchanged words in order and require evidence for every edit between successive anchors.
    public static func rejection(of result: String, for request: TranscriptRepairRequest) -> Rejection? {
        let original = request.text
        if result == original { return nil }
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard trimmed == result, !wrappers.contains(where: { a, b in
            result.hasPrefix(a) && result.hasSuffix(b) && !(original.hasPrefix(a) && original.hasSuffix(b))
        }) else { return .wrapper }
        let lower = result.lowercased(), before = original.lowercased()
        if prefixes.contains(where: { lower.hasPrefix($0) && !before.hasPrefix($0) }) { return .refusal }
        let structural = "?;|&<>$\n\r=!"
        guard original.filter(structural.contains) == result.filter(structural.contains) else { return .structure }
        if original.caseInsensitiveCompare(result) == .orderedSame { return .unrelatedEdit }

        let source = normalized(original), proposed = normalized(result)
        guard source.filter(isNegation) == proposed.filter(isNegation) else { return .negation }
        // Acronyms, number formatting and filenames can legitimately shrink by more than half.
        if isSpelledAcronym(source, result) { return nil }
        let ratio = Double(result.count) / Double(max(1, original.count))
        guard ratio <= 1.5, ratio >= 0.5 || source == proposed else { return .length }
        let old = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let new = result.split(whereSeparator: \.isWhitespace).map(String.init)
        guard max(old.count, new.count) <= 2048 else { return .excessiveEdits }
        let changes = new.difference(from: old)
        let removed = Set(changes.removals.map(\.offsetValue))
        let inserted = Set(changes.insertions.map(\.offsetValue))
        var i = 0, j = 0, approximateWords = 0
        while i < old.count || j < new.count {
            let start = i, next = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if i != start || j != next {
                let left = old[start..<i].joined(separator: " ")
                let right = new[next..<j].joined(separator: " ")
                let lhs = normalized(left), rhs = normalized(right)
                guard lhs.filter(isNegation) == rhs.filter(isNegation) else { return .negation }
                guard numbersPreserved(lhs, rhs) else { return .number }
                if left.caseInsensitiveCompare(right) == .orderedSame { return .unrelatedEdit }
                if !formatEquivalent(lhs, rhs, replacement: right, glossary: request.glossary) {
                    if right.isEmpty, i == start + 1, !TranscriptRepairCandidates.grammaticalDoubles.contains(left.lowercased()),
                       (start > 0 && old[start - 1] == left || i < old.count && old[i] == left) { continue }
                    guard !left.isEmpty, !right.isEmpty, !isUnitChange(lhs, rhs) else { return .unrelatedEdit }
                    let alias = request.vocabulary.corrections.contains { entry in
                        entry.canonical.caseInsensitiveCompare(right) == .orderedSame
                            && entry.mishearings.contains { $0.caseInsensitiveCompare(left) == .orderedSame }
                    }
                    if !alias {
                        guard max(i - start, j - next) <= 5, soundsSimilar(left, right) else { return .unrelatedEdit }
                        approximateWords += max(i - start, j - next)
                    }
                }
            }
            if i < old.count || j < new.count {
                guard i < old.count, j < new.count, old[i] == new[j] else { return .unrelatedEdit }
                i += 1
                j += 1
            }
        }
        if max(old.count, new.count) >= 5, approximateWords * 2 > max(old.count, new.count) { return .excessiveEdits }
        return nil
    }

    /// Only explicit separators and spelled letters may join words. Removing every dot or space
    /// would also allow a provider to invent a hidden filename or change ordinary word boundaries.
    private static func formatEquivalent(_ lhs: [String], _ rhs: [String], replacement: String, glossary: [String]) -> Bool {
        if lhs == rhs || isSpelledAcronym(lhs, replacement) { return true }
        let isIdentifier = replacement.range(of: #"[\p{L}\d_]\.[\p{L}\d]+"#, options: .regularExpression) != nil
            || glossary.contains { $0.caseInsensitiveCompare(replacement) == .orderedSame }
        guard isIdentifier, rhs.contains("_"), !lhs.contains("_"),
              rhs.first != "_", rhs.last != "_" else { return false }
        return lhs == rhs.filter { $0 != "_" }
    }

    private static func isSpelledAcronym(_ source: [String], _ replacement: String) -> Bool {
        let acronym = replacement.hasSuffix(".") ? String(replacement.dropLast()) : replacement
        guard (2...12).contains(acronym.count), source.count <= acronym.count * 2,
              acronym.allSatisfy({ $0.isASCII && $0.isUppercase }) else { return false }
        let letters = source.filter { $0 != "." }
        return letters.allSatisfy { $0.count == 1 && $0.first?.isLetter == true } && letters.joined() == acronym.lowercased()
    }

    private static func isUnitChange(_ lhs: [String], _ rhs: [String]) -> Bool {
        let units: Set<String> = ["gb", "mb", "kb", "kg", "mg", "ml", "cm", "km", "hz", "mhz", "ghz", "%"]
        return lhs.filter(units.contains) != rhs.filter(units.contains)
    }

    private static func numbersPreserved(_ lhs: [String], _ rhs: [String]) -> Bool {
        func values(_ tokens: [String]) -> [String] {
            tokens.indices.compactMap { index in
                guard tokens[index].first?.isNumber == true else { return nil }
                let preceding = index > 0 ? tokens[index - 1] : ""
                let sign = ["-", "−", "minus", "negative"].contains(preceding) ? "-" : ""
                return sign + tokens[index]
            }
        }
        let source = values(lhs), target = values(rhs)
        if source == target { return true }
        // A model name may contain a spoken digit fused into an ASR word. Require both its letter prefix
        // and the sound of that exact digit. An existing numeric value is immutable.
        guard source.isEmpty, target.count == 1, let digit = Int(target[0]), (0...9).contains(digit),
              let position = rhs.firstIndex(of: target[0]), position > 0, let prefix = lhs.first,
              prefix.count == 1, prefix == rhs[position - 1], lhs.count > 1 else { return false }
        let forms = [digits[digit]] + (digit == 4 ? ["for"] : digit == 2 ? ["to", "too"] : [])
        return forms.contains(where: lhs[1].hasPrefix)
    }

    private static func soundsSimilar(_ lhs: String, _ rhs: String) -> Bool {
        func letters(_ text: String) -> String {
            normalized(text).map { token in
                if let n = Int(token), (0...9).contains(n) { return digits[n] }
                return token
            }.joined().filter(\.isLetter)
        }
        let a = letters(lhs), b = letters(rhs)
        guard !a.isEmpty, !b.isEmpty, max(a.count, b.count) <= 120 else { return false }
        let marks = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "._’'"))
        guard lhs.unicodeScalars.filter({ !marks.contains($0) }) == rhs.unicodeScalars.filter({ !marks.contains($0) }) else { return false }
        if a == b || TranscriptRepairCandidates.inflectionOnly(a, b) { return false }
        if min(a.count, b.count) >= 4, distance(a, b) <= max(a.count, b.count) / 5 { return true }
        func consonants(_ spelling: String) -> String {
            var value = spelling
            for (from, to) in [("ph", "f"), ("ck", "k"), ("c", "k"), ("q", "k"), ("x", "ks")] {
                value = value.replacingOccurrences(of: from, with: to)
            }
            return value.filter { !"aeiou".contains($0) }
        }
        let first = consonants(a), second = consonants(b)
        guard min(first.count, second.count) >= 3, first.first == second.first else { return false }
        return distance(first, second) <= max(first.count, second.count) / 5
    }

    private static func distance(_ first: String, _ second: String) -> Int {
        let target = Array(second)
        var row = Array(0...target.count)
        for (i, letter) in first.enumerated() {
            var next = [i + 1]
            for (j, other) in target.enumerated() {
                next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (letter == other ? 0 : 1)))
            }
            row = next
        }
        return row[target.count]
    }
}

private extension CollectionDifference.Change {
    var offsetValue: Int {
        switch self {
        case .insert(let offset, _, _), .remove(let offset, _, _): return offset
        }
    }
}

import Foundation

/// A rough test of whether two phrases could be mistaken for each other by ear. It compares spellings and a consonant
/// key in the manner of Metaphone, with no pronunciation dictionary.
enum PhoneticSimilarity {
    /// The lowercase letters and digits of `phrase`.
    static func letters(_ phrase: String) -> String {
        String(phrase.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// True when the phrases differ and either their spellings or their consonant keys are close.
    static func soundsAlike(_ first: String, _ second: String) -> Bool {
        let a = letters(first), b = letters(second)
        guard !a.isEmpty, !b.isEmpty, a != b else { return false }
        let shorter = min(a.count, b.count), longer = max(a.count, b.count)
        guard shorter * 3 >= longer else { return false }
        if shorter >= 4, similarity(a, b) >= 0.7 { return true }
        let firstKey = key(first), secondKey = key(second)
        guard firstKey.count >= 2, secondKey.count >= 2 else { return false }
        // A key of two or three sounds is too short to tolerate a different opening sound as well.
        if max(firstKey.count, secondKey.count) <= 3, firstKey.first != secondKey.first { return false }
        return similarity(firstKey, secondKey) >= 0.66
    }

    /// One minus the edit distance divided by the longer length.
    static func similarity(_ first: String, _ second: String) -> Double {
        let longer = max(first.count, second.count)
        return longer == 0 ? 1 : 1 - Double(distance(first, second)) / Double(longer)
    }

    /// The consonant sounds of `phrase`. Vowels are dropped except at the start of a word, where they become `A`.
    /// Digraphs map to one symbol each: `S` for sh, `C` for ch and `T` for th.
    static func key(_ phrase: String) -> String {
        var output: [Character] = []
        let words = phrase.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        for word in words {
            let characters = Array(word)
            var index = 0
            while index < characters.count {
                let character = characters[index]
                let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
                var consumed = 1
                var sound = ""
                switch character {
                case "a", "e", "i", "o", "u": sound = index == 0 ? "A" : ""
                case "y", "h": sound = index == 0 ? String(character) : ""
                case "w": sound = index == 0 && next != "r" ? "w" : ""
                case "p": if next == "h" { sound = "f"; consumed = 2 } else { sound = "p" }
                case "c":
                    if next == "h" { sound = "C"; consumed = 2 }
                    else if next == "k" { sound = "k"; consumed = 2 }
                    else if let next, "eiy".contains(next) { sound = "s" }
                    else { sound = "k" }
                case "s": if next == "h" { sound = "S"; consumed = 2 } else { sound = "s" }
                case "t": if next == "h" { sound = "T"; consumed = 2 } else { sound = "t" }
                case "g": if next == "h" { sound = index == 0 ? "g" : ""; consumed = 2 } else { sound = "g" }
                case "d": if next == "g" { sound = "j"; consumed = 2 } else { sound = "d" }
                case "k": sound = index == 0 && next == "n" ? "" : "k"
                case "q": if next == "u" { sound = "kw"; consumed = 2 } else { sound = "k" }
                case "x": sound = "ks"
                case "z": sound = "s"
                default: sound = String(character)
                }
                for symbol in sound where output.last != symbol { output.append(symbol) }
                index += consumed
            }
        }
        return String(output)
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

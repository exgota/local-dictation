import Foundation

/// Answers two questions about a word for correction learning. Is it an everyday word, so that a rule on it alone
/// would rewrite it everywhere? And is it a real word at all, so that the user may have meant it?
public struct WordLexicon: Sendable {
    private let lookup: @Sendable (String) -> Bool
    private let recognizes: @Sendable (String) -> Bool

    /// `contains` receives one lowercase word and answers whether it is an everyday word. `recognizes` receives a
    /// word as written and answers whether it is a correctly spelled word of any kind, including names, acronyms and
    /// recent words. Without `recognizes`, every word counts as real, which is the cautious answer: nothing is then
    /// taken for a spelling the recognizer made up.
    public init(contains: @escaping @Sendable (String) -> Bool, recognizes: (@Sendable (String) -> Bool)? = nil) {
        lookup = contains
        self.recognizes = recognizes ?? { _ in true }
    }

    /// Both questions are answered from `words`.
    public init(words: Set<String>) {
        lookup = { words.contains($0) }
        recognizes = { words.contains($0) || words.contains($0.lowercased()) }
    }

    /// The same everyday words with another answer to "is this a real word", such as the system spell checker's.
    public func recognizing(_ recognizes: @escaping @Sendable (String) -> Bool) -> WordLexicon {
        WordLexicon(contains: lookup, recognizes: recognizes)
    }

    /// The word list that ships with macOS. It dates from 1934, so it holds no recent words such as "email". When the
    /// list cannot be read every lowercase word counts as ordinary, which is the cautious answer.
    public static let system = WordLexicon(contains: SystemWordList.contains)

    /// True when `token` is written in lowercase letters and is a function word, a listed word or a regular inflection
    /// of a listed word. A capital letter, digit or symbol marks a name, an acronym or an identifier.
    public func isOrdinaryWord(_ token: String) -> Bool {
        let word = token.filter { $0 != "'" && $0 != "’" }
        guard !word.isEmpty, word.allSatisfy({ $0.isLetter && $0.isLowercase }) else { return false }
        if Self.functionWords.contains(word) || lookup(word) { return true }
        if word.hasSuffix("ies"), word.count > 4, lookup(String(word.dropLast(3)) + "y") { return true }
        for suffix in ["s", "es", "ed", "d", "ing", "ly"] where word.hasSuffix(suffix) && word.count >= suffix.count + 3 {
            let stem = String(word.dropLast(suffix.count))
            if lookup(stem) || ((suffix == "ing" || suffix == "ed") && lookup(stem + "e")) { return true }
        }
        return false
    }

    /// True when `token` is a real word: an everyday word in any capitalization, or a word the lexicon recognizes as
    /// written. "email", "Gmail" and "codec" are real words. "Toshiva" is a spelling the recognizer made up.
    public func isKnownWord(_ token: String) -> Bool {
        let word = token.filter { $0 != "'" && $0 != "’" }
        guard !word.isEmpty, word.allSatisfy(\.isLetter) else { return false }
        return isOrdinaryWord(word.lowercased()) || recognizes(word)
    }

    /// True for articles, pronouns, prepositions, conjunctions and auxiliaries, ignoring case.
    public static func isFunctionWord(_ token: String) -> Bool {
        functionWords.contains(token.lowercased().filter { $0 != "'" && $0 != "’" })
    }

    private static let functionWords: Set<String> = Set("""
        a about above across after again against all almost also although always am among an and another any anybody \
        anyone anything are around as at be because been before being below between both but by can could did do does \
        doing done down during each either else enough even ever every everybody everyone everything few for from \
        further get gets got had has have having he her here hers herself him himself his how however i if in into is \
        it its itself just may maybe me might mine more most much must my myself of off often on once only onto or \
        other others ought our ours ourselves out over own per perhaps quite rather really same shall she should since \
        so some somebody someone something still such than that the their theirs them themselves then there these \
        they this those though through thus to too under until up upon us very was we were what whatever when where \
        whether which while who whom whose why will with within would yet you your yours yourself yourselves \
        im ive id ill youre youve youd youll hes shes its were theyre theyve theyd theyll thats theres heres whats \
        lets ok okay oh yeah yes well like
        """.split(separator: " ").map(String.init))
}

/// Looks words up in `/usr/share/dict/words` without loading the list into memory. The file is mapped, and each lookup
/// is one scan of about 2.5 MB.
enum SystemWordList {
    private static let words: Data? = try? Data(
        contentsOf: URL(fileURLWithPath: "/usr/share/dict/words"), options: .alwaysMapped)

    static func contains(_ word: String) -> Bool {
        guard let words, !words.isEmpty else { return true }
        let line = Array(word.utf8) + [UInt8(ascii: "\n")]
        let needle = [UInt8(ascii: "\n")] + line
        return words.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            if buffer.count >= line.count, memcmp(base, line, line.count) == 0 { return true }
            return memmem(base, buffer.count, needle, needle.count) != nil
        }
    }
}

import Foundation

/// Chooses the terms one dictation boosts, from three tiers gathered when the dictation starts: words read from the
/// focused window, words from the developer repository the window belongs to, and the user's own learned and manual
/// vocabulary. The result never exceeds the cap that won on the held-out Gate 2 set.
///
/// A term found in two or more tiers goes first. Each tier then fills its guaranteed slots in its own order. Slots the
/// developer tier leaves unused, as when no repository resolved unambiguously, go to the screen tier; any slots still
/// free go to the remaining terms of every tier in turn, best first.
public enum ContextVocabularyRanker {
    public struct Budget: Equatable, Sendable {
        public var total: Int
        public var screen: Int
        public var developer: Int
        public var personal: Int

        public init(total: Int = ContextVocabularyExtractor.defaultMaxTerms, screen: Int = 12, developer: Int = 6, personal: Int = 5) {
            self.total = total
            self.screen = screen
            self.developer = developer
            self.personal = personal
        }

        public static let standard = Budget()
    }

    /// The terms of each tier, best first.
    public struct Candidates: Equatable, Sendable {
        public var screen: [String]
        public var developer: [String]
        /// Learned terms first, then manual vocabulary.
        public var personal: [String]

        public init(screen: [String] = [], developer: [String] = [], personal: [String] = []) {
            self.screen = screen
            self.developer = developer
            self.personal = personal
        }
    }

    private enum Tier: Int, CaseIterable { case screen, developer, personal }

    /// Returns at most `budget.total` terms, without repeats ignoring case. Terms in `excludedTerms` (compared ignoring
    /// case and spacing) are never returned.
    public static func rank(_ candidates: Candidates, budget: Budget = .standard, excludedTerms: Set<String> = []) -> [String] {
        guard budget.total > 0 else { return [] }
        let excluded = Set(excludedTerms.map(key))
        var lists: [Tier: [(key: String, term: String)]] = [:]
        for tier in Tier.allCases {
            var seen = Set<String>()
            let terms: [String]
            switch tier {
            case .screen: terms = candidates.screen
            case .developer: terms = candidates.developer
            case .personal: terms = candidates.personal
            }
            lists[tier] = terms.compactMap { raw in
                let term = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let termKey = key(term)
                guard !termKey.isEmpty, !excluded.contains(termKey), seen.insert(termKey).inserted else { return nil }
                return (termKey, term)
            }
        }
        // The position of each term in each tier that holds it.
        var positions: [String: [Tier: Int]] = [:]
        for tier in Tier.allCases {
            for (index, entry) in lists[tier, default: []].enumerated() { positions[entry.key, default: [:]][tier] = index }
        }
        // The user's spelling wins, then the repository's, then the screen's.
        func spelling(_ termKey: String) -> String {
            for tier in [Tier.personal, .developer, .screen] {
                if let entry = lists[tier, default: []].first(where: { $0.key == termKey }) { return entry.term }
            }
            return termKey
        }

        var result: [String] = []
        var chosen = Set<String>()
        var quota: [Tier: Int] = [.screen: budget.screen, .developer: budget.developer, .personal: budget.personal]
        func choose(_ termKey: String) {
            guard result.count < budget.total, chosen.insert(termKey).inserted else { return }
            result.append(spelling(termKey))
            for tier in positions[termKey, default: [:]].keys { quota[tier, default: 0] -= 1 }
        }

        let shared = positions.filter { $0.value.count >= 2 }.sorted { left, right in
            if left.value.count != right.value.count { return left.value.count > right.value.count }
            let leftBest = left.value.values.min() ?? 0, rightBest = right.value.values.min() ?? 0
            if leftBest != rightBest { return leftBest < rightBest }
            return left.key < right.key
        }
        for entry in shared { choose(entry.key) }

        for tier in [Tier.personal, .developer, .screen] {
            if tier == .screen {
                // Developer slots left unused, as when no repository resolved, go to the screen first.
                quota[.screen, default: 0] += max(0, quota[.developer, default: 0])
            }
            for entry in lists[tier, default: []] where quota[tier, default: 0] > 0 && !chosen.contains(entry.key) {
                choose(entry.key)
            }
        }

        // Other unused slots go to what is left in every tier, taken in turn, best first; the screen leads each turn.
        var remaining: [(key: String, index: Int, tier: Int)] = []
        for tier in Tier.allCases {
            let leftover = lists[tier, default: []].filter { !chosen.contains($0.key) }
            for (index, entry) in leftover.enumerated() { remaining.append((entry.key, index, tier.rawValue)) }
        }
        remaining.sort { ($0.index, $0.tier) < ($1.index, $1.tier) }
        for entry in remaining where result.count < budget.total { choose(entry.key) }
        return result
    }

    static func key(_ term: String) -> String {
        term.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Drops the screen and developer names that are compounds of ordinary words, keeping any the user's own vocabulary
    /// holds. The system word list dates from 1934, so `unrecognizedWords`, backed by the spell checker, judges the words
    /// it lacks, such as "runtime" and "formatter"; a word it does not report counts as ordinary. It is not asked about
    /// two letters: the list holds the real words of that length, and the checker adds abbreviations, as in `CoreML`.
    public static func removingOrdinaryCompounds(
        from candidates: Candidates,
        isOrdinaryWord: @Sendable (String) -> Bool,
        unrecognizedWords: @Sendable ([String]) async -> Set<String>
    ) async -> Candidates {
        let unlisted = Set((candidates.screen + candidates.developer).flatMap(ContextVocabularyExtractor.nameWords)
            .filter { $0.count >= 3 && $0.allSatisfy(\.isLetter)
                && !ContextVocabularyExtractor.commonWords.contains($0) && !isOrdinaryWord($0) })
        let unknown = unlisted.isEmpty ? [] : await unrecognizedWords(unlisted.sorted())
        let recognized = unlisted.subtracting(unknown)
        let userKeys = Set(candidates.personal.map(key))
        func isKept(_ name: String) -> Bool {
            userKeys.contains(key(name))
                || !ContextVocabularyExtractor.isCompoundOfOrdinaryWords(name) { isOrdinaryWord($0) || recognized.contains($0) }
        }
        return Candidates(screen: candidates.screen.filter(isKept), developer: candidates.developer.filter(isKept),
                          personal: candidates.personal)
    }
}

extension ContextVocabularyExtractor {
    /// Tier 1: names and identifiers read from the focused window, best first.
    ///
    /// A token must carry a technical or proper-noun signal: code punctuation, internal capitals, an acronym or a
    /// leading capital. A capitalized word that is an ordinary dictionary word in lowercase, such as "Settings" or
    /// "Inbox", is interface chrome or a sentence opening and is dropped, unless it is capitalized in the middle of a
    /// sentence at least twice, as a name would be. Each line starts a sentence, so window titles and menu labels count
    /// as sentence openings. A compound of ordinary words, such as `StatusMenu`, is dropped unless it is a user term.
    ///
    /// - Parameter isOrdinaryWord: Receives one lowercase word and answers whether it is an everyday dictionary word.
    public static func screenTerms(
        in texts: [String], isOrdinaryWord: (String) -> Bool, userTerms: [String] = [], maximumCount: Int = defaultMaxTerms
    ) -> [String] {
        screenCandidates(in: texts, isOrdinaryWord: isOrdinaryWord, userTerms: userTerms, maximumCount: maximumCount).map(\.term)
    }

    public struct ScreenCandidate: Sendable {
        public let term: String
        /// A plain capitalized spelling that the word list did not recognize and that lacks corroborating repetition.
        public let needsSpellCheck: Bool
    }

    public static func screenCandidates(
        in texts: [String], isOrdinaryWord: (String) -> Bool, userTerms: [String] = [], maximumCount: Int = defaultMaxTerms
    ) -> [ScreenCandidate] {
        guard maximumCount > 0 else { return [] }
        struct Tally { var canonical: String; var score: Int; var order: Int; var midSentenceCapitals: Int }
        var tallies: [String: Tally] = [:]
        var order = 0
        for text in texts {
            for token in sentenceTokens(text) {
                guard let score = signalScore(for: token.text) else { continue }
                let lower = token.text.lowercased()
                let isMidSentenceCapital = !token.beginsSentence && token.text.first?.isUppercase == true
                if var tally = tallies[lower] {
                    if prefers(token.text, over: tally.canonical) { tally.canonical = token.text }
                    tally.score = max(tally.score, score) + 1
                    tally.midSentenceCapitals += isMidSentenceCapital ? 1 : 0
                    tallies[lower] = tally
                } else {
                    tallies[lower] = Tally(canonical: token.text, score: score, order: order, midSentenceCapitals: isMidSentenceCapital ? 1 : 0)
                    order += 1
                }
            }
        }
        let ranked = tallies.values.sorted { ($0.score, -$0.order) > ($1.score, -$1.order) }
        let userKeys = Set(userTerms.map(ContextVocabularyRanker.key))
        var result: [ScreenCandidate] = []
        for tally in ranked {
            let term = tally.canonical
            let plainCapital = term.first?.isUppercase == true && term.dropFirst().allSatisfy(\.isLowercase)
            let needsSpellCheck = plainCapital && tally.midSentenceCapitals < 2
            if needsSpellCheck && isOrdinaryWord(term.lowercased()) { continue }
            // Dropped before the cap, so identifiers on a code screen do not crowd out the names below them.
            if !userKeys.contains(ContextVocabularyRanker.key(term)),
               isCompoundOfOrdinaryWords(term, isOrdinaryWord: isOrdinaryWord) { continue }
            result.append(.init(term: term, needsSpellCheck: needsSpellCheck))
            if result.count == maximumCount { break }
        }
        return result
    }

    /// Tier 2: identifiers from a repository's name, branch and recently changed file names, in that order. Names are
    /// split at hyphens, underscores, slashes and dots; a part survives when it is at least three characters long,
    /// holds a letter, and is neither an ordinary dictionary word nor interface chrome. An identifier with internal
    /// capitals stays whole; one that is a compound of ordinary words, such as `StreamingTranscription`, is dropped
    /// unless it is a user term.
    public static func developerTerms(
        repositoryName: String?, branch: String?, fileNames: [String], isOrdinaryWord: (String) -> Bool,
        userTerms: [String] = [], maximumCount: Int = defaultMaxTerms
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let userKeys = Set(userTerms.map(ContextVocabularyRanker.key))
        func consider(_ raw: String) {
            guard result.count < maximumCount else { return }
            let part = raw.trimmingCharacters(in: .punctuationCharacters)
            let lower = part.lowercased()
            guard part.count >= 3, part.count <= 48, part.contains(where: \.isLetter), !commonWords.contains(lower),
                  !(lower.allSatisfy(\.isLetter) && isOrdinaryWord(lower)), !(part.contains(where: \.isNumber) && part.allSatisfy(\.isHexDigit)),
                  userKeys.contains(lower) || !isCompoundOfOrdinaryWords(part, isOrdinaryWord: isOrdinaryWord),
                  seen.insert(lower).inserted else { return }
            result.append(part)
        }
        func split(_ name: String) {
            for part in name.split(whereSeparator: { "-_/. ".contains($0) }) {
                consider(String(part))
            }
        }
        if let repositoryName { split(repositoryName) }
        if let branch { split(branch) }
        for fileName in fileNames {
            let stem = (fileName as NSString).deletingPathExtension
            if hasCamelOrPascalCase(stem), !stem.contains(where: { "-_. ".contains($0) }) { consider(stem) } else { split(stem) }
        }
        return result
    }

    /// True for a name of two or more words that are all ordinary, such as `DictationSettings`, `StatusMenu` or
    /// `text_inserter.swift`. Boosting one writes an identifier into ordinary speech: "open the dictation settings"
    /// became "open the DictationSettings". A single word follows the rules for plain words instead.
    static func isCompoundOfOrdinaryWords(_ name: String, isOrdinaryWord: (String) -> Bool) -> Bool {
        let words = nameWords(name)
        return words.count > 1 && words.allSatisfy { commonWords.contains($0) || isOrdinaryWord($0) }
    }

    /// The lowercase words a name is written from, split at spaces, hyphens, underscores, slashes, dots and camel-case
    /// boundaries. An acronym ends where a capitalized word of three or more letters starts, so `HTTPServer` is "http"
    /// and "server" while the plural `APIs` stays one word.
    static func nameWords(_ name: String) -> [String] {
        name.split(whereSeparator: { $0.isWhitespace || "-_/.".contains($0) }).flatMap { piece -> [String] in
            let characters = Array(piece)
            var words: [String] = []
            var start = 0
            for index in characters.indices.dropFirst() where characters[index].isUppercase {
                let endsAcronym = characters[index - 1].isUppercase && index + 2 < characters.count
                    && characters[index + 1].isLowercase && characters[index + 2].isLowercase
                if characters[index - 1].isLowercase || characters[index - 1].isNumber || endsAcronym {
                    words.append(String(characters[start..<index]).lowercased())
                    start = index
                }
            }
            words.append(String(characters[start...]).lowercased())
            return words
        }
    }

    private struct SentenceToken { let text: String; let beginsSentence: Bool }

    /// Tokens with whether each opens a sentence: the first token of the text and of each line, and the first token after
    /// sentence punctuation.
    private static func sentenceTokens(_ text: String) -> [SentenceToken] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_./-"))
        var tokens: [SentenceToken] = []
        var current = ""
        var beginsSentence = true
        var nextBeginsSentence = true
        func flush() {
            guard !current.isEmpty else { return }
            let trimmed = trimEdgePunctuation(current)
            let endsSentence = current.last.map { ".!?".contains($0) } == true
            if !trimmed.isEmpty { tokens.append(SentenceToken(text: trimmed, beginsSentence: beginsSentence)) }
            current.removeAll(keepingCapacity: true)
            nextBeginsSentence = endsSentence
        }
        for scalar in text.unicodeScalars {
            if allowed.contains(scalar) {
                if current.isEmpty { beginsSentence = nextBeginsSentence }
                current.unicodeScalars.append(scalar)
            } else {
                flush()
                if CharacterSet.newlines.contains(scalar) || "!?:|•—–".unicodeScalars.contains(scalar) { nextBeginsSentence = true }
            }
        }
        flush()
        return tokens
    }
}

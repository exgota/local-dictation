import Foundation

/// One word the acoustic vocabulary booster replaced with a vocabulary term in a dictation.
public struct VocabularyBoostReplacement: Equatable, Hashable, Sendable {
    /// The word the speech model recognized.
    public var original: String
    /// The vocabulary term the booster put in its place.
    public var term: String

    public init(original: String, term: String) {
        self.original = original
        self.term = term
    }
}

/// Replacements the user undid. The booster never makes them again: a window whose rescoring would apply one keeps its
/// recognized text. A pair whose original is empty blocks the term in place of any word.
public struct VocabularyBoostBlockList: Equatable, Sendable {
    private var pairs: Set<String>
    private var terms: Set<String>

    public init(_ replacements: [VocabularyBoostReplacement] = []) {
        pairs = []
        terms = []
        for replacement in replacements {
            let term = Self.key(replacement.term)
            guard !term.isEmpty else { continue }
            let original = Self.key(replacement.original)
            if original.isEmpty { terms.insert(term) } else { pairs.insert(original + "\u{1F}" + term) }
        }
    }

    public var isEmpty: Bool { pairs.isEmpty && terms.isEmpty }

    /// False when the user undid this replacement before.
    public func permits(original: String, term: String) -> Bool {
        let termKey = Self.key(term)
        return !terms.contains(termKey) && !pairs.contains(Self.key(original) + "\u{1F}" + termKey)
    }

    /// False when any of `replacements` was undone before.
    public func permits(_ replacements: [VocabularyBoostReplacement]) -> Bool {
        replacements.allSatisfy { permits(original: $0.original, term: $0.term) }
    }

    /// Lowercase, without edge punctuation, with whitespace runs collapsed.
    static func key(_ phrase: String) -> String {
        phrase.lowercased().split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

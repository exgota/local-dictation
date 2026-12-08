import Foundation

/// A phrase the user says and the text it stands for, such as "my calendly" for a booking link.
public struct VoiceSnippet: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var trigger: String
    public var expansion: String

    public init(id: UUID = UUID(), trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }

    /// A snippet missing its identifier gets a new one, so a hand-written entry needs only the two texts.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        trigger = try container.decode(String.self, forKey: .trigger)
        expansion = try container.decode(String.self, forKey: .expansion)
    }

    private enum CodingKeys: String, CodingKey { case id, trigger, expansion }
}

/// Replaces spoken trigger phrases with their expansions. Matching is deterministic: a trigger matches whole words,
/// ignoring case and punctuation, either as the entire dictation or as a run of words inside it. When the dictation is
/// nothing but the trigger, the result is the expansion exactly, without the capital or period that formatting added.
/// Longer triggers win over shorter ones that overlap them.
public enum VoiceSnippetExpander {
    public static func expand(_ text: String, snippets: [VoiceSnippet]) -> String {
        let triggers = snippets.compactMap { snippet -> (words: [String], expansion: String)? in
            let words = normalizedWords(snippet.trigger)
            return words.isEmpty ? nil : (words, snippet.expansion)
        }.sorted { $0.words.count > $1.words.count }
        guard !triggers.isEmpty else { return text }
        let words = wordRanges(in: text)
        guard !words.isEmpty else { return text }
        let keys = words.map { key(String(text[$0])) }
        if let whole = triggers.first(where: { $0.words == keys }) { return whole.expansion }

        var replacements: [(range: Range<String.Index>, expansion: String)] = []
        var index = 0
        while index < keys.count {
            if let match = triggers.first(where: { trigger in
                index + trigger.words.count <= keys.count && Array(keys[index..<(index + trigger.words.count)]) == trigger.words
            }) {
                replacements.append((words[index].lowerBound..<words[index + match.words.count - 1].upperBound, match.expansion))
                index += match.words.count
            } else {
                index += 1
            }
        }
        var result = text
        for replacement in replacements.reversed() { result.replaceSubrange(replacement.range, with: replacement.expansion) }
        return result
    }

    /// Whether `text` begins with a snippet's saved text, whose letter case must stay as saved.
    public static func opensWithExpansion(_ text: String, snippets: [VoiceSnippet]) -> Bool {
        let opening = text.drop(while: \.isWhitespace)
        return snippets.contains { snippet in
            let saved = snippet.expansion.drop(while: \.isWhitespace)
            guard let end = saved.last, opening.hasPrefix(saved) else { return false }
            // Saved text that ends in a word must end a word here too, so a saved "the" does not claim "there".
            guard end.isLetter || end.isNumber, let following = opening.dropFirst(saved.count).first else { return true }
            return !(following.isLetter || following.isNumber)
        }
    }

    /// The trigger's words as they are compared.
    public static func normalizedWords(_ phrase: String) -> [String] {
        wordRanges(in: phrase).map { key(String(phrase[$0])) }
    }

    /// Runs of letters and digits, with apostrophes inside a word kept.
    private static func wordRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let isWordCharacter = character.isLetter || character.isNumber
                || ((character == "'" || character == "’") && start != nil
                    && text.index(after: index) < text.endIndex && text[text.index(after: index)].isLetter)
            if isWordCharacter {
                if start == nil { start = index }
            } else if let open = start {
                ranges.append(open..<index)
                start = nil
            }
            index = text.index(after: index)
        }
        if let open = start { ranges.append(open..<text.endIndex) }
        return ranges
    }

    private static func key(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }
}

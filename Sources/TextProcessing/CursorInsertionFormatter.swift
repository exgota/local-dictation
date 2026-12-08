import Foundation

/// Fits dictated text to the characters around the insertion point, so it joins existing text the way typed text
/// would: one space between words, no doubled spaces, and no capital letter in the middle of a sentence.
///
/// It sees at most two characters on each side of the selection. Terminals are left alone, because a space or a
/// changed letter can change what a shell prompt runs, and so is every field whose surroundings could not be read.
public enum CursorInsertionFormatter {
    /// The characters around the selection that the text replaces. Both are at most two characters long.
    public struct Surroundings: Equatable, Sendable {
        public var before: String
        public var after: String
        /// The selection starts at the beginning of the field.
        public var beginsField: Bool

        public init(before: String, after: String, beginsField: Bool = false) {
            self.before = String(before.suffix(2))
            self.after = String(after.prefix(2))
            self.beginsField = beginsField
        }
    }

    /// Characters after which a word needs a separating space.
    private static let closingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "…", ")", "]", "}", "”", "’", "%"]
    /// Characters a word joins directly: openings, connectors and symbols that start an identifier or address.
    private static let joiningCharacters: Set<Character> = ["(", "[", "{", "“", "‘", "/", "\\", "-", "–", "—", "@", "#", "$", "_", "~", "=", "+", "*", "<", "&", "|", "^"]
    /// Marks that open and close with the same character. What stands before one tells which it is.
    private static let straightMarks: Set<Character> = ["'", "\"", "`"]
    private static let sentenceEnds: Set<Character> = [".", "!", "?"]
    /// Punctuation that may follow a word without a space.
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "”", "’"]

    /// - Parameters:
    ///   - profile: `.terminal` and `.suppressed` return `text` unchanged.
    ///   - surroundings: Nil when Accessibility could not read the field; `text` is returned unchanged.
    ///   - adjustsCapitalization: The profile capitalizes sentences itself, so a capital it gave the first word in the
    ///     middle of a sentence is undone, and a lowercase first word after a sentence end gets one.
    ///   - isOrdinaryWord: Receives one lowercase word and answers whether it is an everyday dictionary word. Only such
    ///     words lose a capital, so names and acronyms keep theirs.
    public static func format(
        _ text: String, surroundings: Surroundings?, profile: TranscriptProfile, adjustsCapitalization: Bool,
        isOrdinaryWord: (String) -> Bool = { _ in false }
    ) -> String {
        guard profile != .terminal, profile.producesText, let surroundings, !text.isEmpty else { return text }
        var result = text
        let previous = surroundings.before.last
        let next = surroundings.after.first

        if let previous, previous.isWhitespace || previous.isNewline {
            // The field already separates the words.
            while let first = result.first, first == " " || first == "\t" { result.removeFirst() }
        } else if let first = result.first, needsSpace(after: surroundings.before, before: first) {
            result = " " + result
        }

        if adjustsCapitalization {
            result = adjustCapitalization(result, surroundings: surroundings, isOrdinaryWord: isOrdinaryWord)
        }

        if let next {
            if next.isWhitespace || next.isNewline {
                while let last = result.last, last == " " || last == "\t" { result.removeLast() }
            } else if trailingPunctuation.contains(next) {
                // The field's own punctuation ends the sentence; the dictated period would double it.
                while let last = result.last, last == " " { result.removeLast() }
                if sentenceEnds.contains(next) || next == ",", let last = result.last, sentenceEnds.contains(last) {
                    result.removeLast()
                }
            } else if next.isLetter || next.isNumber, let last = result.last, !last.isWhitespace,
                      !joinsFollowingWord(surroundings.before + result) {
                result += " "
            }
        }
        return result
    }

    private static func needsSpace(after preceding: String, before first: Character) -> Bool {
        guard let previous = preceding.last, !first.isWhitespace, !trailingPunctuation.contains(first),
              !joinsFollowingWord(preceding) else { return false }
        return previous.isLetter || previous.isNumber || closingPunctuation.contains(previous)
            || straightMarks.contains(previous) || isEmoji(previous)
    }

    /// Whether the next word attaches directly to the end of `text`. A straight quote or backtick takes it when it is
    /// an opening one: at the start of the field, or after a space, a colon, another mark or a joining character.
    private static func joinsFollowingWord(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        guard straightMarks.contains(last) else { return joiningCharacters.contains(last) }
        guard let previous = text.dropLast().last else { return true }
        return previous.isWhitespace || previous == ":" || straightMarks.contains(previous) || joiningCharacters.contains(previous)
    }

    /// Digits and "#" count as emoji in Unicode, so only pictures drawn as emoji count here.
    private static func isEmoji(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0 == "\u{FE0F}" }
    }

    private static func adjustCapitalization(
        _ text: String, surroundings: Surroundings, isOrdinaryWord: (String) -> Bool
    ) -> String {
        guard let wordStart = text.firstIndex(where: { $0.isLetter }) else { return text }
        // Anything but spaces before the first letter, such as a quotation mark, leaves the word alone.
        guard text[text.startIndex..<wordStart].allSatisfy({ $0 == " " }) else { return text }
        let wordEnd = text[wordStart...].firstIndex(where: { !($0.isLetter || $0 == "'" || $0 == "’") }) ?? text.endIndex
        let word = String(text[wordStart..<wordEnd])
        let context = surroundings.before.filter { !($0 == " " || $0 == "\t") }
        let opensSentence: Bool
        if surroundings.beginsField || surroundings.before.last?.isNewline == true {
            opensSentence = true
        } else if let last = context.last {
            opensSentence = sentenceEnds.contains(last)
        } else {
            // Only spaces are known before the selection; the sentence may continue.
            return text
        }
        var result = text
        if opensSentence {
            if let first = word.first, first.isLowercase {
                result.replaceSubrange(wordStart..<text.index(after: wordStart), with: String(first).uppercased())
            }
        } else if let last = context.last, last.isLetter || last.isNumber || last == "," || last == ";" || last == ":" {
            let rest = word.dropFirst()
            let lower = word.lowercased()
            // "I" and its contractions keep their capital.
            guard word.count > 1, !word.hasPrefix("I'"), !word.hasPrefix("I’"), word.first?.isUppercase == true, rest.allSatisfy({ $0.isLowercase || $0 == "'" || $0 == "’" }),
                  isOrdinaryWord(lower) else { return text }
            result.replaceSubrange(wordStart..<wordEnd, with: lower)
        }
        return result
    }
}

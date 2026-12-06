import AppKit

extension WordLexicon {
    /// The system word list for everyday words, and the system spell checker for real words: it knows names,
    /// acronyms and recent words such as "email" and "Gmail", and it knows the words the user taught it. Each answer
    /// is kept, so a word is checked once. The spell checker answers on the main thread only.
    @MainActor public static let spellChecked = WordLexicon.system.recognizing { word in
        MainActor.assumeIsolated { SpellChecker.recognizes(word) }
    }
}

@MainActor private enum SpellChecker {
    private static var answers: [String: Bool] = [:]
    private static let document = NSSpellChecker.uniqueSpellDocumentTag()

    static func recognizes(_ word: String) -> Bool {
        if let answer = answers[word] { return answer }
        let misspelled = NSSpellChecker.shared.checkSpelling(
            of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: document, wordCount: nil)
        let answer = misspelled.location == NSNotFound
        if answers.count >= 4096 { answers.removeAll(keepingCapacity: true) }
        answers[word] = answer
        return answer
    }
}

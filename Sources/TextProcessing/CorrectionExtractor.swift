import Foundation

/// One localized replacement that the user made in dictated text: the words removed, the words typed in their place
/// and the unchanged words beside them. Words carry no surrounding punctuation.
public struct CorrectionSubstitution: Equatable, Sendable {
    public var removed: [String]
    public var inserted: [String]
    /// The unchanged word directly before the replacement, when it belongs to the same clause.
    public var precedingWord: String?
    /// The unchanged word directly after the replacement, when it belongs to the same clause.
    public var followingWord: String?
    /// False when no unchanged word touches the replacement on either side, as when the whole field was retyped.
    public var hasUnchangedNeighbor: Bool
    /// The replacement starts a sentence, so its first capital letter says nothing about the term.
    public var beginsSentence: Bool

    public init(
        removed: [String], inserted: [String], precedingWord: String? = nil, followingWord: String? = nil,
        hasUnchangedNeighbor: Bool = true, beginsSentence: Bool = false
    ) {
        self.removed = removed
        self.inserted = inserted
        self.precedingWord = precedingWord
        self.followingWord = followingWord
        self.hasUnchangedNeighbor = hasUnchangedNeighbor
        self.beginsSentence = beginsSentence
    }
}

/// A substitution that passed every guard and may become a vocabulary correction.
public struct CorrectionCandidate: Equatable, Sendable {
    public enum Evidence: String, Codable, Sendable {
        /// The same letters and digits with different spacing, punctuation or capitals, such as "work tree" and "worktree".
        case respelling
        /// Close in spelling or in consonant sounds, such as "codec" and "codex".
        case soundsAlike
        /// Neither of the above. One side contains a name, an acronym or a term outside the dictionary.
        case unrelatedSound
    }

    public var mishearing: String
    public var canonical: String
    public var evidence: Evidence
    /// True when one observation is not enough: the replacement does not sound like the original, or the original is
    /// made of real words that the user may also mean. Such a rule waits for a second observation, and is dropped if
    /// the user leaves the original standing in the meantime.
    public var needsExtraConfirmation: Bool
    /// False when the replacement started a sentence, where a capital letter is not evidence of a proper noun.
    public var hasReliableCapitalization: Bool

    public init(
        mishearing: String, canonical: String, evidence: Evidence, needsExtraConfirmation: Bool = false,
        hasReliableCapitalization: Bool = true
    ) {
        self.mishearing = mishearing
        self.canonical = canonical
        self.evidence = evidence
        self.needsExtraConfirmation = needsExtraConfirmation
        self.hasReliableCapitalization = hasReliableCapitalization
    }
}

/// Why a substitution is not learned.
public enum CorrectionRejection: String, Error, Equatable, Sendable {
    /// More than three words on one side, or a phrase too long to be a term.
    case rewrite
    /// Fewer than two letters on one side.
    case tooShort
    /// No unchanged word touches the replacement.
    case noContext
    /// A web address, an e-mail address, a file path, a handle or a name written with underscores.
    case identifier
    /// A number, an amount of money, a percentage or a number word changed.
    case quantity
    /// A weekday, a month or a time of day changed.
    case date
    case negation
    case antonym
    /// Only apostrophes or quotation marks differ.
    case punctuationOnly
    /// Only the first letter of a word changed case.
    case capitalizationOnly
    /// One side consists of articles, pronouns, prepositions and similar words.
    case functionWord
    /// A grammatical ending was added or removed, as in "test" and "tests".
    case inflection
    /// The replacement is the beginning of the original, the state of a word while it is being deleted.
    case truncation
    /// One side has more than three times the letters of the other.
    case disproportionate
    /// Ordinary words replaced by ordinary words that do not sound alike.
    case rewording
    /// A single ordinary word with no content word beside it to make the rule specific.
    case unanchoredOrdinaryWord
}

/// A substitution with the verdict on it.
public struct CorrectionFinding: Equatable, Sendable {
    public var substitution: CorrectionSubstitution
    public var assessment: Result<CorrectionCandidate, CorrectionRejection>

    public init(substitution: CorrectionSubstitution, assessment: Result<CorrectionCandidate, CorrectionRejection>) {
        self.substitution = substitution
        self.assessment = assessment
    }

    public var candidate: CorrectionCandidate? { try? assessment.get() }
}

/// Finds the small word replacements between a text and its edited form, and decides which of them are safe to learn.
///
/// The extractor errs toward learning nothing. A replacement is considered only when it is short, when an unchanged
/// word touches it, and when the edit as a whole is small. Each one then passes the guards listed in
/// `CorrectionRejection`.
public enum CorrectionExtractor {
    /// The most words on either side of one replacement.
    public static let maximumWords = 3
    /// More replacements and deletions than this in one short edit make it a rewrite, and nothing is learned from it.
    public static let maximumChanges = 3
    /// A longer passage may hold one more replacement or deletion for each this many words: fixing four names in a
    /// long dictation is not a rewrite.
    public static let wordsPerChange = 10
    static let maximumPhraseLength = 48
    static let maximumTextWords = 2048

    /// The replacements between `before` and `after`, two versions of the same passage. `beginsField` says that the
    /// passage starts at the beginning of its text field, so that its first word starts a sentence.
    public static func substitutions(before: String, after: String, beginsField: Bool = true) -> [CorrectionSubstitution] {
        let old = words(in: before, beginsField: beginsField), new = words(in: after, beginsField: beginsField)
        guard !old.isEmpty, !new.isEmpty, max(old.count, new.count) <= maximumTextWords else { return [] }
        let difference = new.map(\.text).difference(from: old.map(\.text))
        var removals = Set<Int>(), insertions = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removals.insert(offset)
            case .insert(let offset, _, _): insertions.insert(offset)
            }
        }
        var hunks: [(old: Range<Int>, new: Range<Int>)] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            let startOld = i, startNew = j
            while removals.contains(i) { i += 1 }
            while insertions.contains(j) { j += 1 }
            if i != startOld || j != startNew { hunks.append((startOld..<i, startNew..<j)) }
            guard i < old.count, j < new.count else { break }
            i += 1
            j += 1
        }
        // Words typed around the passage are not a rewrite. Deleted and replaced words are.
        let changes = hunks.filter { !$0.old.isEmpty }
        let removedWords = changes.reduce(0) { $0 + $1.old.count }
        guard changes.count <= max(maximumChanges, old.count / wordsPerChange), removedWords * 2 <= max(old.count, 6) else { return [] }
        return changes.compactMap { hunk in
            guard !hunk.new.isEmpty, hunk.old.count <= maximumWords, hunk.new.count <= maximumWords,
                  hunk.old.dropFirst().allSatisfy({ !old[$0].followsBreak }),
                  hunk.new.dropFirst().allSatisfy({ !new[$0].followsBreak })
            else { return nil }
            let hasPreceding = hunk.old.lowerBound > 0 && hunk.new.lowerBound > 0
            let hasFollowing = hunk.old.upperBound < old.count && hunk.new.upperBound < new.count
            let joinsPreceding = hasPreceding && !old[hunk.old.lowerBound].followsBreak && !new[hunk.new.lowerBound].followsBreak
            let joinsFollowing = hasFollowing && !old[hunk.old.upperBound].followsBreak && !new[hunk.new.upperBound].followsBreak
            return CorrectionSubstitution(
                removed: hunk.old.map { old[$0].text }, inserted: hunk.new.map { new[$0].text },
                precedingWord: joinsPreceding ? old[hunk.old.lowerBound - 1].phraseText : nil,
                followingWord: joinsFollowing ? old[hunk.old.upperBound].phraseText : nil,
                hasUnchangedNeighbor: hasPreceding || hasFollowing,
                beginsSentence: old[hunk.old.lowerBound].beginsSentence || new[hunk.new.lowerBound].beginsSentence)
        }
    }

    /// Every replacement between `before` and `after` with its verdict.
    public static func findings(
        before: String, after: String, beginsField: Bool = true, lexicon: WordLexicon = .system
    ) -> [CorrectionFinding] {
        substitutions(before: before, after: after, beginsField: beginsField).map {
            CorrectionFinding(substitution: $0, assessment: assess($0, lexicon: lexicon))
        }
    }

    /// Every replacement in an observed edit with its verdict.
    public static func findings(in edit: ObservedEdit, lexicon: WordLexicon = .system) -> [CorrectionFinding] {
        findings(before: edit.before, after: edit.after, beginsField: edit.beginsField, lexicon: lexicon)
    }

    /// Applies the guards to one substitution.
    public static func assess(
        _ substitution: CorrectionSubstitution, lexicon: WordLexicon = .system
    ) -> Result<CorrectionCandidate, CorrectionRejection> {
        var old = substitution.removed, new = substitution.inserted
        guard (1...maximumWords).contains(old.count), (1...maximumWords).contains(new.count) else { return .failure(.rewrite) }
        guard substitution.hasUnchangedNeighbor else { return .failure(.noContext) }
        guard !(old + new).contains(where: isIdentifier) else { return .failure(.identifier) }
        if substitution.beginsSentence {
            old[0] = withoutSentenceCapital(old[0], lexicon: lexicon)
            new[0] = withoutSentenceCapital(new[0], lexicon: lexicon)
        }
        let oldPhrase = old.joined(separator: " "), newPhrase = new.joined(separator: " ")
        guard oldPhrase.count <= maximumPhraseLength, newPhrase.count <= maximumPhraseLength else { return .failure(.rewrite) }
        let oldLetters = PhoneticSimilarity.letters(oldPhrase), newLetters = PhoneticSimilarity.letters(newPhrase)
        guard quantities(old) == quantities(new) else { return .failure(.quantity) }
        guard dates(old) == dates(new) else { return .failure(.date) }
        guard negations(old) == negations(new) else { return .failure(.negation) }
        guard !isAntonymFlip(old, new) else { return .failure(.antonym) }
        guard oldLetters.count >= 2, newLetters.count >= 2, oldLetters.contains(where: \.isLetter),
              newLetters.contains(where: \.isLetter) else { return .failure(.tooShort) }

        // Words that only changed capitals say nothing about the rest. When what remains is articles and pronouns,
        // as in "a gold" to "the Gold", the edit is a grammar fix.
        var changedOld = old[...], changedNew = new[...]
        func isSameWord(_ first: String, _ second: String) -> Bool { PhoneticSimilarity.letters(first) == PhoneticSimilarity.letters(second) }
        while let first = changedOld.first, let second = changedNew.first, isSameWord(first, second) {
            changedOld.removeFirst()
            changedNew.removeFirst()
        }
        while let first = changedOld.last, let second = changedNew.last, isSameWord(first, second) {
            changedOld.removeLast()
            changedNew.removeLast()
        }
        if !(changedOld.isEmpty && changedNew.isEmpty), (changedOld + changedNew).allSatisfy(WordLexicon.isFunctionWord) {
            return .failure(.functionWord)
        }

        let evidence: CorrectionCandidate.Evidence
        if oldLetters == newLetters {
            let apostrophes: Set<Character> = ["'", "’", "‘", "\"", "“", "”", "`"]
            func withoutApostrophes(_ text: String) -> String { text.filter { !apostrophes.contains($0) } }
            if withoutApostrophes(oldPhrase) == withoutApostrophes(newPhrase) { return .failure(.punctuationOnly) }
            if old.count == new.count,
               zip(old, new).allSatisfy({ withoutApostrophes($0).dropFirst() == withoutApostrophes($1).dropFirst() }) {
                return .failure(.capitalizationOnly)
            }
            guard !new.allSatisfy(WordLexicon.isFunctionWord) else { return .failure(.functionWord) }
            evidence = .respelling
        } else {
            guard !old.allSatisfy(WordLexicon.isFunctionWord), !new.allSatisfy(WordLexicon.isFunctionWord) else {
                return .failure(.functionWord)
            }
            if TranscriptRepairCandidates.inflectionOnly(oldLetters, newLetters) { return .failure(.inflection) }
            if oldLetters.hasPrefix(newLetters) { return .failure(.truncation) }
            guard min(oldLetters.count, newLetters.count) * 3 >= max(oldLetters.count, newLetters.count) else {
                return .failure(.disproportionate)
            }
            // "github.com" to "gitlab.com" and "main.swift" to "app.swift" name another thing. "node js" to "Node.js"
            // above only respells the same letters.
            guard !(old + new).contains(where: hasInnerPeriod) else { return .failure(.identifier) }
            evidence = PhoneticSimilarity.soundsAlike(oldPhrase, newPhrase) ? .soundsAlike : .unrelatedSound
        }
        // Plain words on both sides that do not sound alike are a rewording or a grammar fix, not a mishearing.
        // A hyphenated compound counts by its parts, so "on-call" is as plain as "on call".
        func parts(_ word: String) -> [String] { word.split(separator: "-").map(String.init) }
        func isRealWord(_ word: String) -> Bool { parts(word).allSatisfy(lexicon.isKnownWord) }
        func isPlainWord(_ word: String) -> Bool { word == word.lowercased() && isRealWord(word) }
        if evidence == .unrelatedSound, old.allSatisfy(isPlainWord), new.allSatisfy(isPlainWord) { return .failure(.rewording) }
        // The recognizer wrote real words. The user may mean those words another time, so one fix is not proof. A
        // respelling into a name or a term is the exception: "git hub" is not what anyone means by "GitHub".
        let isMadeOfRealWords = old.allSatisfy(isRealWord)
        let needsExtraConfirmation: Bool
        switch evidence {
        case .respelling: needsExtraConfirmation = isMadeOfRealWords && new.allSatisfy(isPlainWord)
        case .soundsAlike: needsExtraConfirmation = isMadeOfRealWords
        case .unrelatedSound: needsExtraConfirmation = true
        }

        var mishearing = oldPhrase, canonical = newPhrase
        // A rule that rewrites one ordinary word everywhere is too broad. Tie it to the content word beside it.
        if old.count == 1, lexicon.isOrdinaryWord(old[0]) || oldLetters.count < 3 {
            if let anchor = substitution.precedingWord, isAnchor(anchor) {
                mishearing = anchor + " " + oldPhrase
                canonical = anchor + " " + newPhrase
            } else if let anchor = substitution.followingWord, isAnchor(anchor) {
                mishearing = oldPhrase + " " + anchor
                canonical = newPhrase + " " + anchor
            } else {
                return .failure(.unanchoredOrdinaryWord)
            }
        }
        return .success(CorrectionCandidate(
            mishearing: mishearing, canonical: canonical, evidence: evidence,
            needsExtraConfirmation: needsExtraConfirmation,
            hasReliableCapitalization: !substitution.beginsSentence))
    }

    // MARK: Words

    struct Word: Equatable {
        /// The word without surrounding punctuation.
        var text: String
        /// Punctuation or a line break separates this word from the one before it.
        var followsBreak: Bool
        var beginsSentence: Bool

        /// The word as it reads inside a phrase: a capital that only marks the start of a sentence is lowered.
        var phraseText: String {
            beginsSentence && CorrectionExtractor.hasOnlyInitialCapital(text) ? text.lowercased() : text
        }
    }

    private static let leadingSymbols: Set<Character> = ["@", "#", "$", "€", "£", "¥", "."]
    private static let trailingSymbols: Set<Character> = ["+", "#", "%"]
    private static let clauseMarks: Set<Character> = [".", ",", ";", ":", "!", "?", "…", "(", ")", "—", "–", "[", "]"]
    private static let sentenceMarks: Set<Character> = [".", "!", "?", "…"]
    /// Marks that end a word even with no space after them, as in "wait…done" and "this—that".
    private static let separatingMarks: Set<Character> = ["…", "—", "–", "(", ")", "[", "]", ";"]

    static func words(in text: String, beginsField: Bool) -> [Word] {
        var result: [Word] = []
        var followsBreak = false
        var beginsSentence = beginsField
        var piece: [Character] = []
        func finishPiece() {
            guard !piece.isEmpty else { return }
            defer { piece.removeAll(keepingCapacity: true) }
            var start = 0, end = piece.count
            while start < end, !isWordCharacter(piece[start]) {
                // A symbol stays only when the word follows it directly, as in "$5", "@name" and ".env".
                let opensWord = leadingSymbols.contains(piece[start]) && start + 1 < end && isWordCharacter(piece[start + 1])
                    && !(start > 0 && piece[start - 1] == ".")
                if opensWord { break }
                start += 1
            }
            while end > start, !isWordCharacter(piece[end - 1]), !trailingSymbols.contains(piece[end - 1]) { end -= 1 }
            let leading = piece[..<start], trailing = piece[end...]
            let core = String(piece[start..<end])
            if core.contains(where: isWordCharacter) {
                result.append(Word(
                    text: core, followsBreak: !result.isEmpty && (followsBreak || leading.contains(where: clauseMarks.contains)),
                    beginsSentence: beginsSentence))
                followsBreak = trailing.contains(where: clauseMarks.contains)
                beginsSentence = trailing.contains(where: sentenceMarks.contains)
            } else {
                followsBreak = followsBreak || piece.contains(where: clauseMarks.contains)
                beginsSentence = beginsSentence || piece.contains(where: sentenceMarks.contains)
            }
        }
        for character in text {
            if character.isWhitespace {
                finishPiece()
                if character.isNewline {
                    followsBreak = true
                    beginsSentence = true
                }
            } else if separatingMarks.contains(character) {
                finishPiece()
                followsBreak = true
                if sentenceMarks.contains(character) { beginsSentence = true }
            } else {
                piece.append(character)
            }
        }
        finishPiece()
        return result
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    static func hasOnlyInitialCapital(_ word: String) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        return word.dropFirst().allSatisfy { $0.isLowercase || !$0.isLetter }
    }

    /// Lowers a sentence-initial capital when the lowercase word is in the dictionary. A word outside the dictionary
    /// keeps its capital, because it is more likely a name.
    private static func withoutSentenceCapital(_ word: String, lexicon: WordLexicon) -> String {
        guard hasOnlyInitialCapital(word), lexicon.isOrdinaryWord(word.lowercased()) else { return word }
        return word.lowercased()
    }

    // MARK: Guards

    private static func isIdentifier(_ word: String) -> Bool {
        word.count > 32 || word.contains("/") || word.contains("\\") || word.contains("@") || word.contains("_")
    }

    /// A period with a letter or digit on both sides, as in a domain or a file name.
    private static func hasInnerPeriod(_ word: String) -> Bool {
        let characters = Array(word)
        return characters.indices.contains { index in
            characters[index] == "." && index > 0 && index + 1 < characters.count
                && isWordCharacter(characters[index - 1]) && isWordCharacter(characters[index + 1])
        }
    }

    private static func isAnchor(_ word: String) -> Bool {
        word.filter(\.isLetter).count >= 3 && !word.contains(where: \.isNumber) && !WordLexicon.isFunctionWord(word)
            && !isIdentifier(word) && quantities([word]).isEmpty && dates([word]).isEmpty && negations([word]).isEmpty
    }

    private static let numberWords: Set<String> = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty",
        "fifty", "sixty", "seventy", "eighty", "ninety", "hundred", "thousand", "million", "billion", "trillion",
        "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "half",
        "quarter", "dozen", "double", "triple", "once", "twice", "single", "couple",
        "dollar", "dollars", "cent", "cents", "euro", "euros", "pound", "pounds", "percent", "bucks", "grand",
    ]
    private static let quantitySymbols: Set<Character> = ["$", "€", "£", "¥", "%"]

    /// The digits, money and percent signs and number words of a phrase, in order. A substitution must leave them
    /// exactly as they were, so "gpt 5" may become "GPT-5" and "15" may never become "50".
    private static func quantities(_ words: [String]) -> [String] {
        var result: [String] = []
        for word in words.map({ $0.lowercased() }) {
            if numberWords.contains(word) { result.append(word) }
            var digits = ""
            for character in word {
                if character.isNumber { digits.append(character); continue }
                if !digits.isEmpty { result.append(digits); digits = "" }
                if quantitySymbols.contains(character) { result.append(String(character)) }
            }
            if !digits.isEmpty { result.append(digits) }
        }
        return result
    }

    private static let dateWords: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
        "april", "june", "july", "august", "september", "october", "november", "december", "today", "tomorrow",
        "yesterday", "tonight", "morning", "afternoon", "evening", "noon", "midnight", "am", "pm", "a.m", "p.m",
        "daily", "weekly", "monthly", "yearly", "annual", "annually",
    ]

    private static func dates(_ words: [String]) -> [String] {
        words.map { $0.lowercased() }.filter(dateWords.contains)
    }

    private static let negationWords: Set<String> = [
        "not", "no", "never", "cannot", "without", "neither", "nor", "none", "nothing", "nobody", "nowhere", "non",
        "dont", "cant", "wont", "isnt", "arent", "wasnt", "werent", "doesnt", "didnt", "hasnt", "havent", "hadnt",
        "shouldnt", "wouldnt", "couldnt", "mustnt", "aint",
    ]

    private static func negations(_ words: [String]) -> [String] {
        words.map { $0.lowercased().replacingOccurrences(of: "’", with: "'") }
            .filter { negationWords.contains($0) || $0.hasSuffix("n't") }
    }

    private static let antonyms: Set<String> = {
        let pairs = """
            on off, in out, up down, yes no, true false, before after, with without, always never, all none, \
            everything nothing, everyone nobody, more less, most least, many few, higher lower, high low, highest lowest, \
            max min, maximum minimum, enable disable, enabled disabled, allow deny, allow block, allowed denied, \
            allowed blocked, accept reject, accepted rejected, approve reject, approved rejected, approve deny, \
            approved denied, open close, open closed, opened closed, start stop, started stopped, begin end, \
            add remove, added removed, increase decrease, increased decreased, include exclude, included excluded, \
            internal external, import export, input output, inbound outbound, incoming outgoing, upload download, \
            upstream downstream, upgrade downgrade, push pull, buy sell, bought sold, win lose, won lost, pass fail, \
            passed failed, success failure, left right, first last, top bottom, front back, old new, good bad, \
            better worse, best worst, hot cold, big small, large small, long short, early late, earlier later, \
            fast slow, faster slower, public private, positive negative, plus minus, above below, over under, \
            inside outside, legal illegal, send receive, sent received, read write, sync async, synchronous asynchronous, \
            encrypt decrypt, encrypted decrypted, encode decode, encoded decoded, lock unlock, locked unlocked, \
            mount unmount, install uninstall, installed uninstalled, connect disconnect, connected disconnected, \
            online offline, ascending descending, major minor, odd even, east west, north south, day night, \
            debit credit, profit loss, income expense, employer employee, he she, him her, his her, male female, \
            man woman, men women, push pop, show hide, visible hidden, valid invalid, known unknown, same different, \
            cheap expensive, easy hard, simple complex, safe unsafe, safe dangerous, right wrong, correct incorrect, \
            now later, past future, previous next, former latter, required optional, mandatory optional, \
            can cannot, do dont, will wont, should shouldnt, is isnt, was wasnt, does doesnt, did didnt, have havent
            """
        var result = Set<String>()
        for pair in pairs.split(separator: ",") {
            let words = pair.split(separator: " ").map(String.init)
            guard words.count == 2 else { continue }
            result.insert(words[0] + " " + words[1])
            result.insert(words[1] + " " + words[0])
        }
        return result
    }()

    private static let negatingPrefixes = ["un", "in", "im", "il", "ir", "dis", "non", "de", "mis", "anti", "ab", "a", "counter", "mal"]
    private static let opposingPrefixes = [
        ("in", "ex"), ("im", "ex"), ("in", "out"), ("on", "off"), ("up", "down"), ("over", "under"), ("pre", "post"),
        ("sub", "super"), ("hyper", "hypo"), ("micro", "macro"), ("inter", "intra"), ("en", "de"), ("in", "de"),
        ("a", "de"), ("min", "max"), ("pro", "anti"), ("pro", "con"), ("homo", "hetero"), ("mono", "poly"),
        ("uni", "multi"), ("uni", "bi"), ("bi", "tri"), ("fore", "back"), ("left", "right"), ("under", "upper"),
    ]
    private static let opposingSuffixes = [("ful", "less"), ("er", "ee"), ("or", "ee"), ("in", "out"), ("up", "down"), ("on", "off")]

    /// True when a removed word and an inserted word are opposites: a listed pair, a negating prefix as in "able" and
    /// "unable", or opposed prefixes or suffixes around a shared stem as in "online" and "offline".
    private static func isAntonymFlip(_ old: [String], _ new: [String]) -> Bool {
        let removed = old.map(PhoneticSimilarity.letters), inserted = new.map(PhoneticSimilarity.letters)
        return removed.contains { first in inserted.contains { second in first != second && opposes(first, second) } }
    }

    private static func opposes(_ first: String, _ second: String) -> Bool {
        if antonyms.contains(first + " " + second) { return true }
        for (a, b) in [(first, second), (second, first)] {
            for prefix in negatingPrefixes where a.count >= prefix.count + (prefix.count == 1 ? 4 : 3) && a == prefix + b {
                return true
            }
            for (left, right) in opposingPrefixes where a.hasPrefix(left) && b.hasPrefix(right) {
                let stem = a.dropFirst(left.count)
                if stem.count >= 3, stem == b.dropFirst(right.count) { return true }
            }
            for (left, right) in opposingSuffixes where a.hasSuffix(left) && b.hasSuffix(right) {
                let stem = a.dropLast(left.count)
                if stem.count >= 3, stem == b.dropLast(right.count) { return true }
            }
        }
        return false
    }
}

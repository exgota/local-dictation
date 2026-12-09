import Foundation

/// Corrections learned from the user's own edits to dictated text, kept apart from the hand-written vocabulary so that
/// each one can be shown with its origin and removed on its own.
///
/// An entry starts as a proposal and is applied once it has been observed often enough. The JSON form is
/// `{"version": 1, "corrections": [{"mishearing": "codec", "canonical": "codex", "observations": 1, "isActive": true, …}]}`.
public struct LearnedCorrections: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var mishearing: String
        public var canonical: String
        /// How many separate dictations the user corrected this way.
        public var observations: Int
        /// Applied to dictations. False while the entry still awaits confirmation.
        public var isActive: Bool
        public var evidence: CorrectionCandidate.Evidence
        public var needsExtraConfirmation: Bool
        /// The application the correction was last made in.
        public var applicationName: String?
        public var applicationBundleIdentifier: String?
        public var firstObserved: Date
        public var lastObserved: Date

        public init(
            mishearing: String, canonical: String, observations: Int = 1, isActive: Bool = false,
            evidence: CorrectionCandidate.Evidence = .soundsAlike, needsExtraConfirmation: Bool = false,
            applicationName: String? = nil, applicationBundleIdentifier: String? = nil,
            firstObserved: Date = Date(), lastObserved: Date = Date()
        ) {
            self.mishearing = mishearing
            self.canonical = canonical
            self.observations = observations
            self.isActive = isActive
            self.evidence = evidence
            self.needsExtraConfirmation = needsExtraConfirmation
            self.applicationName = applicationName
            self.applicationBundleIdentifier = applicationBundleIdentifier
            self.firstObserved = firstObserved
            self.lastObserved = lastObserved
        }

        /// The pair, ignoring case and spacing. Two entries never share it.
        public var id: String { LearnedCorrections.key(mishearing) + "\u{1F}" + LearnedCorrections.key(canonical) }

        /// Observations needed before the entry is applied, given the user's setting.
        public func confirmationsRequired(threshold: Int) -> Int {
            max(1, threshold) + (needsExtraConfirmation ? 1 : 0)
        }
    }

    /// What one recorded edit changed, for the event log. It carries counts only, never words.
    public struct Summary: Equatable, Sendable {
        public var activated = 0
        public var proposed = 0
        public var retired = 0
        /// Proposals dropped because the user left their mishearing standing.
        public var declined = 0

        public init(activated: Int = 0, proposed: Int = 0, retired: Int = 0, declined: Int = 0) {
            self.activated = activated
            self.proposed = proposed
            self.retired = retired
            self.declined = declined
        }
    }

    /// A vocabulary term the acoustic booster put in place of a recognized word, and the user changed back. The booster
    /// never makes that replacement again.
    public struct BlockedBoost: Codable, Equatable, Hashable, Sendable {
        public var term: String
        public var original: String
        public var blocked: Date

        public init(term: String, original: String, blocked: Date = Date()) {
            self.term = term
            self.original = original
            self.blocked = blocked
        }
    }

    public static let currentVersion = 1
    /// The most blocked replacements kept, newest first.
    public static let blockedBoostCapacity = 200
    /// The most entries kept. Proposals are dropped first, oldest first. Applied entries are never dropped.
    public static let capacity = 500
    /// A proposal that is not confirmed within this time is dropped.
    public static let proposalLifetime: TimeInterval = 30 * 24 * 60 * 60

    public var version: Int
    public var corrections: [Entry]
    /// Replacements by the acoustic booster that the user undid. Files written before this list existed read as empty.
    public var blockedBoosts: [BlockedBoost]

    public init(corrections: [Entry] = [], blockedBoosts: [BlockedBoost] = []) {
        version = Self.currentVersion
        self.corrections = corrections
        self.blockedBoosts = blockedBoosts
    }

    /// A file written by a later version is refused rather than misread.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "written by a later version")
        }
        corrections = try container.decode([Entry].self, forKey: .corrections)
        blockedBoosts = try container.decodeIfPresent([BlockedBoost].self, forKey: .blockedBoosts) ?? []
    }

    public static func load(from url: URL) throws -> LearnedCorrections {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LearnedCorrections.self, from: Data(contentsOf: url))
    }

    /// Writes the corrections atomically.
    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    // MARK: Learning

    /// Records the findings of one edited dictation.
    ///
    /// A replacement that exactly undoes an applied entry retires that entry: the rule produced text the user did not
    /// want. Every other candidate counts once, however often it occurs in the edit. A candidate is skipped when the
    /// vocabulary already covers it or when it would contradict a vocabulary entry or an applied entry.
    ///
    /// `keptText` is the dictated passage as the user left it, after they had the chance to correct it. A proposal
    /// whose mishearing still stands there is dropped: the user means those words at least some of the time, so a
    /// rule that replaces them everywhere would be wrong.
    public mutating func record(
        _ findings: [CorrectionFinding], keptText: String? = nil, confirmationsRequired threshold: Int,
        vocabulary: VocabularyCorrections = .init(), applicationName: String? = nil,
        applicationBundleIdentifier: String? = nil, at date: Date = Date()
    ) -> Summary {
        var summary = Summary()
        // Whole seconds, which is what the file keeps.
        let date = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
        removeExpiredProposals(at: date)
        var counted = Set<String>()
        for finding in findings {
            if let index = indexOfEntry(undoneBy: finding.substitution) {
                corrections.remove(at: index)
                summary.retired += 1
                continue
            }
            guard let candidate = finding.candidate else { continue }
            let mishearing = Self.key(candidate.mishearing), canonical = Self.key(candidate.canonical)
            guard mishearing != canonical || candidate.mishearing != candidate.canonical,
                  counted.insert(mishearing + "\u{1F}" + canonical).inserted,
                  !contradicts(mishearing: mishearing, canonical: canonical, vocabulary: vocabulary) else { continue }
            let index: Int
            if let existing = corrections.firstIndex(where: { Self.key($0.mishearing) == mishearing && Self.key($0.canonical) == canonical }) {
                index = existing
                corrections[index].observations += 1
                corrections[index].lastObserved = date
                corrections[index].needsExtraConfirmation = corrections[index].needsExtraConfirmation && candidate.needsExtraConfirmation
                if candidate.hasReliableCapitalization { corrections[index].canonical = candidate.canonical }
            } else {
                index = corrections.count
                corrections.append(Entry(
                    mishearing: candidate.mishearing, canonical: candidate.canonical, evidence: candidate.evidence,
                    needsExtraConfirmation: candidate.needsExtraConfirmation, firstObserved: date, lastObserved: date))
            }
            corrections[index].applicationName = applicationName
            corrections[index].applicationBundleIdentifier = applicationBundleIdentifier
            guard !corrections[index].isActive else { continue }
            // One mishearing maps to one spelling. A second spelling waits until the user removes the first.
            let hasRival = corrections.contains { $0.isActive && Self.key($0.mishearing) == mishearing }
            if !hasRival, corrections[index].observations >= corrections[index].confirmationsRequired(threshold: threshold) {
                corrections[index].isActive = true
                summary.activated += 1
            } else {
                summary.proposed += 1
            }
        }
        if let keptText {
            let kept = " " + CorrectionExtractor.words(in: keptText, beginsField: false).map { Self.key($0.text) }.joined(separator: " ") + " "
            let before = corrections.count
            corrections.removeAll { entry in
                !entry.isActive && !counted.contains(entry.id) && kept.contains(" " + Self.key(entry.mishearing) + " ")
            }
            summary.declined = before - corrections.count
        }
        removeProposalsBeyondCapacity()
        return summary
    }

    /// Blocks each boosted replacement the edit undid: the user removed the term the booster inserted, whether they
    /// typed the recognized word back, typed something else or deleted it. Returns how many were newly blocked.
    @discardableResult public mutating func recordBoostReversals(
        _ findings: [CorrectionFinding], boosted: [BlockedBoost], at date: Date = Date()
    ) -> Int {
        guard !boosted.isEmpty, !findings.isEmpty else { return 0 }
        let date = Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.rounded(.down))
        var added = 0
        for finding in findings {
            let removed = " " + finding.substitution.removed.map(Self.wordKey).joined(separator: " ") + " "
            let inserted = " " + finding.substitution.inserted.map(Self.wordKey).joined(separator: " ") + " "
            for boost in boosted {
                let term = " " + Self.wordKey(boost.term) + " "
                guard term.count > 2, removed.contains(term), !inserted.contains(term),
                      !blockedBoosts.contains(where: { Self.key($0.term) == Self.key(boost.term) && Self.key($0.original) == Self.key(boost.original) })
                else { continue }
                blockedBoosts.insert(BlockedBoost(term: boost.term, original: boost.original, blocked: date), at: 0)
                added += 1
            }
        }
        if blockedBoosts.count > Self.blockedBoostCapacity { blockedBoosts.removeLast(blockedBoosts.count - Self.blockedBoostCapacity) }
        return added
    }

    /// Lowercase words without edge punctuation, as the booster compares them.
    private static func wordKey(_ phrase: String) -> String {
        phrase.lowercased().split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    public mutating func remove(_ identifiers: Set<String>) {
        corrections.removeAll { identifiers.contains($0.id) }
    }

    private mutating func removeExpiredProposals(at date: Date) {
        corrections.removeAll { !$0.isActive && date.timeIntervalSince($0.lastObserved) > Self.proposalLifetime }
    }

    private mutating func removeProposalsBeyondCapacity() {
        guard corrections.count > Self.capacity else { return }
        let oldestFirst = corrections.filter { !$0.isActive }.sorted { $0.lastObserved < $1.lastObserved }
        remove(Set(oldestFirst.prefix(corrections.count - Self.capacity).map(\.id)))
    }

    /// The applied entry whose spelling the user changed back to its mishearing. The entry may have been learned with
    /// the neighboring word, so the replacement is compared alone and with the word on either side.
    private func indexOfEntry(undoneBy substitution: CorrectionSubstitution) -> Int? {
        let removed = substitution.removed.joined(separator: " "), inserted = substitution.inserted.joined(separator: " ")
        var forms = [(removed, inserted)]
        if let word = substitution.precedingWord { forms.append((word + " " + removed, word + " " + inserted)) }
        if let word = substitution.followingWord { forms.append((removed + " " + word, inserted + " " + word)) }
        return corrections.firstIndex { entry in
            entry.isActive && forms.contains { removed, inserted in
                // Typing the learned spelling itself confirms a rule that only changes capitals. It does not undo it.
                Self.key(removed) == Self.key(entry.canonical) && Self.key(inserted) == Self.key(entry.mishearing)
                    && Self.spelling(inserted) != Self.spelling(entry.canonical)
            }
        }
    }

    private func contradicts(mishearing: String, canonical: String, vocabulary: VocabularyCorrections) -> Bool {
        for entry in vocabulary.corrections {
            let forms = entry.mishearings.map(Self.key), spelling = Self.key(entry.canonical)
            // Covered already, rewritten already, or about to be rewritten again.
            if forms.contains(mishearing) || spelling == mishearing || forms.contains(canonical) { return true }
        }
        return corrections.contains { entry in
            let entryMishearing = Self.key(entry.mishearing), entryCanonical = Self.key(entry.canonical)
            // The same pair again is a confirmation, also when it only changes capitals and both keys are equal.
            guard entry.isActive, entryMishearing != mishearing || entryCanonical != canonical else { return false }
            return entryCanonical == mishearing || entryMishearing == canonical
        }
    }

    // MARK: Use

    /// The applied entries as vocabulary corrections, in the order they were learned.
    public var activeVocabulary: VocabularyCorrections {
        corrections.filter(\.isActive).reduce(into: VocabularyCorrections()) { vocabulary, entry in
            vocabulary = vocabulary.adding(canonical: entry.canonical, mishearing: entry.mishearing)
        }
    }

    /// The spellings of the applied entries, most often observed first, without repeats. A recognizer that accepts
    /// vocabulary hints can be biased toward these terms.
    public var boostingTerms: [String] { boostingTerms(preferringApplication: nil) }

    /// The spellings of the applied entries for one dictation: those learned in `bundleIdentifier` first, then the rest,
    /// each group most often observed first, without repeats.
    public func boostingTerms(preferringApplication bundleIdentifier: String?) -> [String] {
        var seen = Set<String>()
        let isSameApplication: (Entry) -> Bool = { entry in
            guard let bundleIdentifier, let entryIdentifier = entry.applicationBundleIdentifier else { return false }
            return entryIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }
        return corrections.filter(\.isActive)
            .sorted { left, right in
                let leftSame = isSameApplication(left), rightSame = isSameApplication(right)
                if leftSame != rightSame { return leftSame }
                return (left.observations, left.lastObserved) > (right.observations, right.lastObserved)
            }
            .compactMap { seen.insert(Self.key($0.canonical)).inserted ? $0.canonical : nil }
    }

    /// Lowercase, with runs of whitespace collapsed, which is how `VocabularyCorrections` compares phrases.
    static func key(_ phrase: String) -> String {
        spelling(phrase.lowercased())
    }

    private static func spelling(_ phrase: String) -> String {
        phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension VocabularyCorrections {
    /// These corrections followed by `learned`. The receiver wins every disagreement: a learned mishearing that the
    /// receiver already lists as a mishearing or a spelling is dropped, and so is a learned spelling that the receiver
    /// rewrites to something else.
    public func merging(_ learned: VocabularyCorrections) -> VocabularyCorrections {
        guard !learned.corrections.isEmpty else { return self }
        let mishearings = Set(corrections.flatMap { $0.mishearings.map(LearnedCorrections.key) })
        let spellings = Set(corrections.map { LearnedCorrections.key($0.canonical) })
        var result = self
        for entry in learned.corrections where !mishearings.contains(LearnedCorrections.key(entry.canonical)) {
            for mishearing in entry.mishearings.isEmpty ? [entry.canonical] : entry.mishearings {
                let key = LearnedCorrections.key(mishearing)
                if mishearings.contains(key) || (spellings.contains(key) && key != LearnedCorrections.key(entry.canonical)) { continue }
                result = result.adding(canonical: entry.canonical, mishearing: mishearing)
            }
        }
        return result
    }
}

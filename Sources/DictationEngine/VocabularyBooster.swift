import DictationCore
import FluidAudio
import Foundation

/// On-device acoustic vocabulary boosting powered by FluidAudio's parakeet-ctc-110m keyword spotter.
///
/// The defaults (`cbw: 0.50`, `minSimilarity: 0.65`, `itnDefaultConfig`, candidate-gated via
/// `hasCTCRescoringCandidates`, and filtered through `VocabularyEditSafetyGuard`) were calibrated on the
/// contextual-earnings22 dev split, and the cap of 25 terms won on its held-out test split.
/// `docs/measurements/v2-names-on-screen.txt` holds the test split results and the commands that produce them.
public actor VocabularyBooster {
    public struct Configuration: Sendable, Equatable {
        public var cbw: Float
        public var minSimilarity: Float
        public var marginSeconds: Double
        public var maxTerms: Int

        public init(
            cbw: Float = 0.50,
            minSimilarity: Float = 0.65,
            marginSeconds: Double = 0.5,
            maxTerms: Int = ContextVocabularyExtractor.defaultMaxTerms
        ) {
            self.cbw = cbw
            self.minSimilarity = minSimilarity
            self.marginSeconds = marginSeconds
            self.maxTerms = maxTerms
        }

        public static let gate2Default = Configuration()
    }

    /// One dictation's vocabulary, tokenized once and reused for every window of that dictation.
    public struct PreparedVocabulary: Sendable {
        fileprivate let session: VocabularyBoostingSession
        public let terms: [String]
        /// Replacements the user undid, never applied again.
        public let blockList: VocabularyBoostBlockList
    }

    public struct RescoreResult: Sendable {
        public let text: String
        public let tokenTimings: [TokenTiming]
        public let wasModified: Bool
        public let hadCandidates: Bool
        /// The replacements applied, empty when the window was left as recognized.
        public let replacements: [VocabularyBoostReplacement]

        init(text: String, tokenTimings: [TokenTiming], wasModified: Bool, hadCandidates: Bool,
             replacements: [VocabularyBoostReplacement] = []) {
            self.text = text
            self.tokenTimings = tokenTimings
            self.wasModified = wasModified
            self.hadCandidates = hadCandidates
            self.replacements = replacements
        }
    }

    public enum LoadError: Error { case notInstalled }

    /// Only a completed installation of the pinned revision can enable automatic boosting.
    public static func installedModelDirectory(modelRoot: URL) -> URL? {
        let store = ModelStore(rootDirectory: modelRoot)
        return store.isVocabularyModelInstalled ? store.vocabularyModelDirectory : nil
    }

    private let ctcModels: CtcModels
    private let configuration: Configuration

    private init(
        ctcModels: CtcModels,
        configuration: Configuration
    ) {
        self.ctcModels = ctcModels
        self.configuration = configuration
    }

    /// Loads an already-installed parakeet-ctc-110m model directory from disk. It never downloads: an incomplete
    /// directory throws `LoadError.notInstalled`.
    public static func loadLocal(
        from ctcDirectory: URL,
        configuration: Configuration = .gate2Default
    ) async throws -> VocabularyBooster {
        guard CtcModels.modelsExist(at: ctcDirectory),
              FileManager.default.fileExists(atPath: ctcDirectory.appendingPathComponent("tokenizer.json").path) else { throw LoadError.notInstalled }
        // FluidAudio logs individual dropped terms at warning level and rescored words at debug level.
        AppLogger.minimumLevel = max(AppLogger.minimumLevel, .error)
        let models = try await CtcModels.loadDirect(from: ctcDirectory, variant: .ctc110m)
        return VocabularyBooster(
            ctcModels: models,
            configuration: configuration
        )
    }

    /// Tokenizes up to `maxTerms` terms, deduplicated case-insensitively in order, and builds the rescoring session.
    /// Returns nil when no term is usable or the session cannot be built, so the dictation runs without boosting.
    public func prepare(terms: [String], blockList: VocabularyBoostBlockList = .init()) async -> PreparedVocabulary? {
        let cappedTerms = ContextVocabularyExtractor.extract(explicitTerms: terms, maxTerms: configuration.maxTerms)
        guard !cappedTerms.isEmpty else { return nil }
        let thresholds = VocabularyBoostingSession.Thresholds(
            cbw: configuration.cbw,
            minSimilarity: configuration.minSimilarity,
            marginSeconds: configuration.marginSeconds
        )
        do {
            let session = try await VocabularyBoostingSession(
                vocabulary: CustomVocabularyContext(terms: cappedTerms.map { CustomVocabularyTerm(text: $0) }),
                ctcModels: ctcModels,
                config: VocabularyBoostingSession.itnDefaultConfig,
                thresholds: thresholds
            )
            return PreparedVocabulary(session: session, terms: cappedTerms, blockList: blockList)
        } catch {
            return nil
        }
    }

    /// Runs candidate-gated, meaning-safe CTC vocabulary rescoring on one decoded window.
    /// `paddedAudioSamples` must share the exact time-zero clock as `tokenTimings` (including the 250 ms
    /// leading silence prefix added by `SpeechTranscriber`).
    public func rescoreWindow(
        text: String,
        tokenTimings: [TokenTiming],
        paddedAudioSamples: [Float],
        vocabulary: PreparedVocabulary
    ) async -> RescoreResult {
        guard !text.isEmpty, !tokenTimings.isEmpty, !paddedAudioSamples.isEmpty else {
            return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: false)
        }
        let session = vocabulary.session

        // Candidate-gate before paying the ~18 ms CTC encoder pass (~57-86% of windows skip CTC cleanly).
        guard session.hasCTCRescoringCandidates(text: text, tokenTimings: tokenTimings) else {
            return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: false)
        }

        guard let output = await session.rescore(
            text: text,
            tokenTimings: tokenTimings,
            audioSamples: paddedAudioSamples
        ), output.wasModified else {
            return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: true)
        }

        // Apply meaning-safety filter: reject the entire rescore if any applied swap violates
        // digit/number preservation or negation polarity safety, or repeats a swap the user undid.
        let applied = output.replacements.filter(\.shouldReplace)
        guard !applied.isEmpty else {
            return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: true)
        }
        var replacements: [VocabularyBoostReplacement] = []
        var spans: [ReplacedSpan] = []
        for replacement in applied {
            guard let replacementWord = replacement.replacementWord,
                  VocabularyEditSafetyGuard.isSafeReplacement(
                    original: replacement.originalWord,
                    replacement: replacementWord
                  ),
                  vocabulary.blockList.permits(original: replacement.originalWord, term: replacementWord),
                  let words = replacement.wordRange
            else {
                return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: true)
            }
            replacements.append(VocabularyBoostReplacement(original: replacement.originalWord, term: replacementWord))
            spans.append(ReplacedSpan(
                words: words, replacementWordCount: replacementWord.split(whereSeparator: \.isWhitespace).count))
        }

        guard let rescoredTimings = Self.rescoredTimings(
            originalTimings: tokenTimings, rescoredText: output.text, replacedSpans: spans
        ) else {
            return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: true)
        }
        return RescoreResult(
            text: output.text,
            tokenTimings: rescoredTimings,
            wasModified: true,
            hadCandidates: true,
            replacements: replacements
        )
    }

    /// One replacement: the half-open range of recognized words it covers and the number of words it writes.
    struct ReplacedSpan {
        let words: Range<Int>
        let replacementWordCount: Int
    }

    /// The recognizer's token timings with the tokens of each replaced span joined into one that spells the replacement
    /// and lasts from the span's first token to its last. Every other token is unchanged, so `TranscriptOverlapMerger`
    /// still aligns overlapping windows by when each word was spoken. Nil when the spans do not account for
    /// `rescoredText`.
    static func rescoredTimings(
        originalTimings: [TokenTiming], rescoredText: String, replacedSpans: [ReplacedSpan]
    ) -> [TokenTiming]? {
        let recognizedWords = wordTokenRanges(originalTimings)
        let rescoredWords = rescoredText.split(whereSeparator: \.isWhitespace)
        var joinedTokens: [(range: Range<Int>, timing: TokenTiming)] = []
        // Rescored words minus recognized words ahead of the span being placed.
        var wordCountChange = 0
        var precedingWordEnd = 0
        for span in replacedSpans.sorted(by: { $0.words.lowerBound < $1.words.lowerBound }) {
            let start = span.words.lowerBound + wordCountChange
            let end = start + span.replacementWordCount
            guard !span.words.isEmpty, span.words.lowerBound >= precedingWordEnd,
                  span.words.upperBound <= recognizedWords.count,
                  start >= 0, end > start, end <= rescoredWords.count else { return nil }
            let tokens = recognizedWords[span.words.lowerBound].lowerBound..<recognizedWords[span.words.upperBound - 1].upperBound
            let first = originalTimings[tokens.lowerBound]
            let last = originalTimings[tokens.upperBound - 1]
            joinedTokens.append((tokens, TokenTiming(
                token: " " + rescoredWords[start..<end].joined(separator: " "), tokenId: first.tokenId,
                startTime: first.startTime, endTime: last.endTime, confidence: 1)))
            wordCountChange += span.replacementWordCount - span.words.count
            precedingWordEnd = span.words.upperBound
        }
        var timings = originalTimings
        for joined in joinedTokens.reversed() { timings.replaceSubrange(joined.range, with: [joined.timing]) }

        // The merger accepts a window only when its tokens spell its text.
        var merger = TranscriptOverlapMerger()
        let tokens = timings.map { TranscriptOverlapMerger.Token(piece: $0.token, start: $0.startTime, end: $0.endTime) }
        return merger.append(text: rescoredText, tokens: tokens, windowStart: 0) ? timings : nil
    }

    /// The tokens of each recognized word, grouped as the rescorer groups them, so its word ranges index this list. A
    /// token that is only a word boundary, which the model writes ahead of some numbers, belongs to no word; the
    /// rescorer therefore reports no token range for a phrase that crosses one.
    private static func wordTokenRanges(_ timings: [TokenTiming]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var current: Range<Int>?
        for (index, timing) in timings.enumerated() {
            let token = timing.token
            guard !token.isEmpty, token != "<blank>", token != "<pad>" else { continue }
            let text = stripWordBoundaryPrefix(token).trimmingCharacters(in: .whitespaces)
            if isWordBoundary(token) || current == nil {
                if let word = current { ranges.append(word) }
                current = text.isEmpty ? nil : index..<(index + 1)
            } else if let word = current {
                current = word.lowerBound..<(index + 1)
            }
        }
        if let word = current { ranges.append(word) }
        return ranges
    }
}

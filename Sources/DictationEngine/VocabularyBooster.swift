import DictationCore
import FluidAudio
import Foundation

/// On-device acoustic vocabulary boosting powered by FluidAudio's parakeet-ctc-110m keyword spotter.
///
/// Gate 2 dev-calibrated defaults (`cbw: 0.50`, `minSimilarity: 0.65`, `itnDefaultConfig`, candidate-gated via
/// `hasCTCRescoringCandidates`, and filtered through `VocabularyEditSafetyGuard`). The term cap is 25, the winner on
/// the 772-clip held-out Gate 2 set; the dev figures below were measured with a cap of 40:
/// - Lifts contextual-earnings22 dev hard-term recall from 53.85% -> 76.92% (+23.1 pts, above Canto-2's 69.2% bar)
/// - Keeps false flips at 2.00% full / 3.00% target-withheld (below the 3.75% bar)
/// - 0 added negation or digit flips across all 203 measured clips
/// - ~18 ms median CTC inference on windows with candidates (0 ms on candidate-free windows; ~56 ms total median)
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
        for replacement in applied {
            guard let replacementWord = replacement.replacementWord,
                  VocabularyEditSafetyGuard.isSafeReplacement(
                    original: replacement.originalWord,
                    replacement: replacementWord
                  ),
                  vocabulary.blockList.permits(original: replacement.originalWord, term: replacementWord)
            else {
                return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: true)
            }
            replacements.append(VocabularyBoostReplacement(original: replacement.originalWord, term: replacementWord))
        }

        let projectedTimings = Self.projectWordTimings(
            originalTimings: tokenTimings,
            rescoredText: output.text
        )
        return RescoreResult(
            text: output.text,
            tokenTimings: projectedTimings ?? tokenTimings,
            wasModified: true,
            hadCandidates: true,
            replacements: replacements
        )
    }

    /// Re-projects rescored words onto monotonic word-level `TokenTiming` entries so `TranscriptOverlapMerger`
    /// keeps exact `reconstructed == expected` consistency across 14.5 s windows.
    static func projectWordTimings(originalTimings: [TokenTiming], rescoredText: String) -> [TokenTiming]? {
        let newWords = rescoredText.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !newWords.isEmpty, let firstTime = originalTimings.first?.startTime,
              let lastTime = originalTimings.last?.endTime, lastTime >= firstTime else {
            return nil
        }

        // Group original token pieces into word spans with start/end timestamps.
        var origSpans: [(word: String, start: Double, end: Double)] = []
        var curWord = ""
        var curStart = firstTime
        var curEnd = firstTime
        for token in originalTimings {
            let piece = TranscriptUnknownMarker.remove(fromPiece: token.token).replacingOccurrences(of: "▁", with: " ")
            guard !piece.isEmpty else { continue }
            let parts = piece.split(separator: " ", omittingEmptySubsequences: false)
            for (index, part) in parts.enumerated() {
                if index > 0 || curWord.isEmpty {
                    if !curWord.isEmpty {
                        origSpans.append((curWord, curStart, curEnd))
                        curWord = ""
                    }
                    curStart = token.startTime
                }
                curWord += part
                curEnd = token.endTime
            }
        }
        if !curWord.isEmpty {
            origSpans.append((curWord, curStart, curEnd))
        }
        guard !origSpans.isEmpty else { return nil }

        // If word counts match (common single-word swap), map 1:1 with exact timestamps.
        if origSpans.count == newWords.count {
            return zip(newWords, origSpans).enumerated().map { idx, pair in
                let prefix = idx == 0 ? "" : " "
                return TokenTiming(
                    token: prefix + pair.0,
                    tokenId: 0,
                    startTime: pair.1.start,
                    endTime: max(pair.1.start, pair.1.end),
                    confidence: 1.0
                )
            }
        }

        // Otherwise linearly interpolate monotonic timestamps across the window's [firstTime, lastTime] span.
        let totalDuration = max(lastTime - firstTime, 0.001)
        let step = totalDuration / Double(newWords.count)
        return newWords.enumerated().map { idx, word in
            let start = firstTime + Double(idx) * step
            let end = firstTime + Double(idx + 1) * step
            let prefix = idx == 0 ? "" : " "
            return TokenTiming(
                token: prefix + word,
                tokenId: 0,
                startTime: start,
                endTime: max(start, end),
                confidence: 1.0
            )
        }
    }
}

import DictationCore
import FluidAudio
import Foundation

/// On-device acoustic vocabulary boosting powered by FluidAudio's parakeet-ctc-110m keyword spotter.
///
/// Gate 2 dev-calibrated defaults (`cbw: 0.50`, `minSimilarity: 0.65`, `itnDefaultConfig`, capped at 40 terms,
/// candidate-gated via `hasCTCRescoringCandidates`, and filtered through `VocabularyEditSafetyGuard`):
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

    public struct RescoreResult: Sendable {
        public let text: String
        public let tokenTimings: [TokenTiming]
        public let wasModified: Bool
        public let hadCandidates: Bool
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

    /// Loads an already-installed parakeet-ctc-110m model directory from disk without network access.
    public static func loadLocal(
        from ctcDirectory: URL,
        configuration: Configuration = .gate2Default
    ) async throws -> VocabularyBooster {
        let models = try await CtcModels.load(from: ctcDirectory, variant: .ctc110m)
        return VocabularyBooster(
            ctcModels: models,
            configuration: configuration
        )
    }

    /// Runs candidate-gated, meaning-safe CTC vocabulary rescoring on one decoded window.
    /// `paddedAudioSamples` must share the exact time-zero clock as `tokenTimings` (including the 250 ms
    /// leading silence prefix added by `SpeechTranscriber`).
    public func rescoreWindow(
        text: String,
        tokenTimings: [TokenTiming],
        paddedAudioSamples: [Float],
        terms: [String]
    ) async -> RescoreResult {
        let cappedTerms = Array(terms.prefix(configuration.maxTerms))
        guard !cappedTerms.isEmpty, !text.isEmpty, !tokenTimings.isEmpty, !paddedAudioSamples.isEmpty else {
            return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: false)
        }

        do {
            let vocab = CustomVocabularyContext(terms: cappedTerms.map { CustomVocabularyTerm(text: $0) })
            let thresholds = VocabularyBoostingSession.Thresholds(
                cbw: configuration.cbw,
                minSimilarity: configuration.minSimilarity,
                marginSeconds: configuration.marginSeconds
            )
            let session = try await VocabularyBoostingSession(
                vocabulary: vocab,
                ctcModels: ctcModels,
                config: VocabularyBoostingSession.itnDefaultConfig,
                thresholds: thresholds
            )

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
            // digit/number preservation or negation polarity safety.
            let applied = output.replacements.filter(\.shouldReplace)
            guard !applied.isEmpty else {
                return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: true)
            }
            for replacement in applied {
                guard let replacementWord = replacement.replacementWord,
                      VocabularyEditSafetyGuard.isSafeReplacement(
                        original: replacement.originalWord,
                        replacement: replacementWord
                      )
                else {
                    return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: true)
                }
            }

            let projectedTimings = Self.projectWordTimings(
                originalTimings: tokenTimings,
                rescoredText: output.text
            )
            return RescoreResult(
                text: output.text,
                tokenTimings: projectedTimings ?? tokenTimings,
                wasModified: true,
                hadCandidates: true
            )
        } catch {
            return RescoreResult(text: text, tokenTimings: tokenTimings, wasModified: false, hadCandidates: false)
        }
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

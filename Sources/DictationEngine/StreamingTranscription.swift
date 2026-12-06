@preconcurrency import CoreML
import DictationCore
import FluidAudio
import Foundation
import os

/// Silero voice activity detection on 256 ms frames. It runs on the CPU only, so it does not use the Neural Engine or
/// GPU that the speech encoder runs on.
public actor VoiceActivityDetector {
    private let manager: VadManager

    public init(compiledModelURL: URL) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiledModelURL, configuration: configuration)
        manager = VadManager(config: VadConfig(computeUnits: .cpuOnly), vadModel: model)
    }

    public func initialState() async -> VadStreamState {
        await manager.makeStreamState()
    }

    /// Returns the speech probability of one 4096-sample frame and the recurrent state to pass with the next frame.
    public func speechProbability(of frame: [Float], state: VadStreamState) async throws -> (Float, VadStreamState) {
        let result = try await manager.processStreamingChunk(frame, state: state)
        return (result.probability, result.state)
    }
}

public struct StreamingTranscriptionResult: Sendable {
    public let text: String
    public let audioSeconds: Double
    /// Total model input, including overlapping samples.
    public let transcribedSeconds: Double
    public let chunkCount: Int
    /// Model time of the chunks that finished transcribing after the recording ended. This is the model's share of the
    /// wait after the user stops.
    public let processingSecondsAfterEnd: Double
    /// Words the vocabulary booster replaced, so an edit that undoes one can block it for later dictations.
    public let boostedReplacements: [VocabularyBoostReplacement]

    public init(
        text: String, audioSeconds: Double, transcribedSeconds: Double, chunkCount: Int, processingSecondsAfterEnd: Double,
        boostedReplacements: [VocabularyBoostReplacement] = []
    ) {
        self.text = text
        self.audioSeconds = audioSeconds
        self.transcribedSeconds = transcribedSeconds
        self.chunkCount = chunkCount
        self.processingSecondsAfterEnd = processingSecondsAfterEnd
        self.boostedReplacements = boostedReplacements
    }
}

/// One buffered result per recording. Finishing the stream also releases a consumer already waiting when stop arrives.
struct VocabularyTermDelivery: Sendable {
    private let stream: AsyncStream<[String]>
    private let continuation: AsyncStream<[String]>.Continuation
    private let producer: Task<Void, Never>

    init(provider: @escaping @Sendable () async -> [String]) {
        let (stream, continuation) = AsyncStream<[String]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.stream = stream
        self.continuation = continuation
        producer = Task {
            continuation.yield(await provider())
            continuation.finish()
        }
    }

    func terms() async -> [String] {
        let timeout = Task {
            try await Task.sleep(for: .seconds(StreamingTranscription.providerDeadlineWhileRecording))
            continuation.finish()
        }
        defer { timeout.cancel() }
        for await terms in stream { return terms }
        return []
    }

    func recordingEnded() {
        let continuation = continuation
        DispatchQueue.global().asyncAfter(deadline: .now() + StreamingTranscription.providerDeadlineAfterEnd) {
            continuation.finish()
        }
    }

    func cancel() {
        continuation.finish()
        producer.cancel()
    }
}

/// Transcribes while recording using overlapping model windows. The capture stream retains every sample until the
/// worker consumes it. The window buffer retains only the overlap needed by the next decode.
public final class StreamingTranscription: Sendable {
    public struct Activity: Sendable {
        public let hasDetectedSpeech: Bool
        public let trailingSilence: TimeInterval
    }

    private let continuation: AsyncStream<[Float]>.Continuation
    private let ended = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)
    private let vocabularyDelivery: VocabularyTermDelivery?
    private let worker: Task<StreamingTranscriptionResult, Error>

    /// - Parameters:
    ///   - vocabularyTerms: Terms known when the dictation starts, such as the user's own vocabulary. They rank first.
    ///   - vocabularyTermProvider: Terms gathered while the user speaks, such as context read from the screen. It starts
    ///     with the dictation, off the main thread, and is awaited right before the first window is rescored, so a slow
    ///     provider delays only that window. The combined list is tokenized once and reused for every window. Once the
    ///     recording has ended the provider gets at most `providerDeadlineAfterEnd`, and while it records at most
    ///     `providerDeadlineWhileRecording`; a provider that misses its deadline is ignored, so a slow application never
    ///     holds back the transcript.
    ///   - vocabularyBlockList: Replacements the user undid, which the booster never applies again.
    public init(
        transcriber: SpeechTranscriber,
        voiceActivity: VoiceActivityDetector,
        vocabularyBooster: VocabularyBooster? = nil,
        vocabularyTerms: [String] = [],
        vocabularyTermProvider: (@Sendable () async -> [String])? = nil,
        vocabularyBlockList: VocabularyBoostBlockList = .init(),
        onActivity: @escaping @Sendable (Activity) -> Void = { _ in }
    ) {
        let (stream, continuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .unbounded)
        self.continuation = continuation
        let vocabularyDelivery = vocabularyBooster == nil ? nil : vocabularyTermProvider.map(VocabularyTermDelivery.init)
        self.vocabularyDelivery = vocabularyDelivery
        let ended = self.ended
        worker = Task.detached(priority: .userInitiated) {
            try await Self.run(
                stream: stream,
                transcriber: transcriber,
                voiceActivity: voiceActivity,
                vocabularyBooster: vocabularyBooster,
                vocabularyTerms: vocabularyTerms,
                vocabularyDelivery: vocabularyDelivery,
                vocabularyBlockList: vocabularyBlockList,
                ended: ended,
                onActivity: onActivity
            )
        }
    }

    public func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        continuation.yield(samples)
    }

    public func finish() async throws -> StreamingTranscriptionResult {
        vocabularyDelivery?.recordingEnded()
        ended.withLock { $0 = ProcessInfo.processInfo.systemUptime }
        continuation.finish()
        return try await worker.value
    }

    public func cancel() {
        vocabularyDelivery?.cancel()
        continuation.finish()
        worker.cancel()
    }

    private static func run(
        stream: AsyncStream<[Float]>,
        transcriber: SpeechTranscriber,
        voiceActivity: VoiceActivityDetector,
        vocabularyBooster: VocabularyBooster?,
        vocabularyTerms: [String],
        vocabularyDelivery: VocabularyTermDelivery?,
        vocabularyBlockList: VocabularyBoostBlockList,
        ended: OSAllocatedUnfairLock<TimeInterval?>,
        onActivity: @Sendable (Activity) -> Void
    ) async throws -> StreamingTranscriptionResult {
        let frameSize = 4096
        let sampleRate = SpeechAudioFormat.sampleRate
        var state = await voiceActivity.initialState()
        var pending: [Float] = []
        var buffer = SpeechWindowBuffer()
        var totalSamples = 0
        var framesSinceSpeech = 0
        var hasDetectedSpeech = false
        var merger = TranscriptOverlapMerger()
        var completedTexts: [String] = []
        var lastDecodedEnd = 0
        var transcribedSamples = 0
        var chunkCount = 0
        var processingAfterEnd = 0.0
        var boostedReplacements: [VocabularyBoostReplacement] = []
        let warmUp = Task { try? await transcriber.warmUpIfIdle() }
        defer { warmUp.cancel() }
        defer { vocabularyDelivery?.cancel() }
        var preparedVocabulary: VocabularyBooster.PreparedVocabulary?
        var hasPreparedVocabulary = false

        /// The dictation's vocabulary, built on first use and then reused, including when no term was usable.
        func vocabulary(for booster: VocabularyBooster) async -> VocabularyBooster.PreparedVocabulary? {
            if !hasPreparedVocabulary {
                hasPreparedVocabulary = true
                let provided = await vocabularyDelivery?.terms() ?? []
                let terms = vocabularyTerms + provided
                preparedVocabulary = terms.isEmpty ? nil : await booster.prepare(terms: terms, blockList: vocabularyBlockList)
            }
            return preparedVocabulary
        }

        func decode(_ samples: [Float]) async throws -> TranscriptionOutcome? {
            try Task.checkCancellation()
            guard !samples.isEmpty else { return nil }
            do {
                let outcome = try await transcriber.transcribe(samples)
                if ended.withLock({ $0 }) != nil { processingAfterEnd += outcome.processingSeconds }
                transcribedSamples += samples.count
                chunkCount += 1
                return outcome
            } catch TranscriptionError.audioTooShort { return nil }
        }

        func finishMergedText() {
            if !merger.text.isEmpty { completedTexts.append(merger.text) }
            merger = TranscriptOverlapMerger()
        }

        /// Returns true when the next window must start after this one, rather than overlap it.
        /// Silero VAD drives trailing-silence auto-stop only; Parakeet Ultra's TDT decoder naturally emits empty text
        /// on silence without dropping quiet or whispered speech.
        func transcribeWindow(_ samples: [Float], start: Int) async throws -> Bool {
            let end = start + samples.count
            guard let outcome = try await decode(samples) else { return false }
            var windowText = outcome.text
            var windowTokenTimings = outcome.tokenTimings
            if let vocabularyBooster, let timings = outcome.tokenTimings, !timings.isEmpty,
               let vocabulary = await vocabulary(for: vocabularyBooster) {
                var padded = [Float](repeating: 0, count: SpeechTranscriber.leadingSilenceSamples)
                padded.reserveCapacity(samples.count + SpeechTranscriber.leadingSilenceSamples)
                padded.append(contentsOf: samples)
                let rescored = await vocabularyBooster.rescoreWindow(
                    text: windowText,
                    tokenTimings: timings,
                    paddedAudioSamples: padded,
                    vocabulary: vocabulary
                )
                if rescored.wasModified {
                    windowText = rescored.text
                    windowTokenTimings = rescored.tokenTimings
                    boostedReplacements.append(contentsOf: rescored.replacements)
                }
            }
            let offset = Double(start - SpeechTranscriber.leadingSilenceSamples) / Double(sampleRate)
            let tokens = windowTokenTimings?.map {
                TranscriptOverlapMerger.Token(piece: $0.token, start: $0.startTime + offset, end: $0.endTime + offset)
            }
            if merger.append(text: windowText, tokens: tokens, windowStart: Double(start) / Double(sampleRate)) {
                lastDecodedEnd = end
                return false
            }
            // Without usable timings there is no reliable overlap boundary. Keep the previous result and decode only
            // the not-yet-covered audio, then restart on the next sample. No word is guessed or deduplicated by text.
            if lastDecodedEnd <= start || merger.text.isEmpty {
                finishMergedText()
                if !windowText.isEmpty { completedTexts.append(windowText) }
            } else {
                finishMergedText()
                let unseenStart = max(start, min(lastDecodedEnd, end))
                if unseenStart < end,
                   let tail = try await decode(Array(samples[(unseenStart - start)..<(end - start)])), !tail.text.isEmpty {
                    completedTexts.append(tail.text)
                }
            }
            lastDecodedEnd = end
            return true
        }

        func process(frame: [Float], sampleCount: Int) async throws {
            try Task.checkCancellation()
            let (probability, nextState) = try await voiceActivity.speechProbability(of: frame, state: state)
            state = nextState
            let threshold: Float = hasDetectedSpeech && framesSinceSpeech <= 3 ? 0.35 : 0.5
            if probability >= threshold {
                framesSinceSpeech = 0
                hasDetectedSpeech = true
            } else { framesSinceSpeech += 1 }
            buffer.append(contentsOf: frame.prefix(sampleCount))
            while buffer.hasFullWindow {
                let reset = try await transcribeWindow(buffer.window(), start: buffer.startSample)
                buffer.advance(reset: reset)
            }
            onActivity(Activity(hasDetectedSpeech: hasDetectedSpeech, trailingSilence: Double(framesSinceSpeech * frameSize) / Double(sampleRate)))
        }

        for await samples in stream {
            try Task.checkCancellation()
            totalSamples += samples.count
            var index = 0
            while index < samples.count {
                let count = min(frameSize - pending.count, samples.count - index)
                pending.append(contentsOf: samples[index..<(index + count)])
                index += count
                if pending.count == frameSize {
                    try await process(frame: pending, sampleCount: frameSize)
                    pending.removeAll(keepingCapacity: true)
                }
            }
        }
        try Task.checkCancellation()
        if !pending.isEmpty {
            try await process(frame: pending + [Float](repeating: 0, count: frameSize - pending.count), sampleCount: pending.count)
        }
        if buffer.needsFinalWindow {
            _ = try await transcribeWindow(buffer.window(), start: buffer.startSample)
        }
        finishMergedText()
        return StreamingTranscriptionResult(
            text: completedTexts.joined(separator: " "), audioSeconds: Double(totalSamples) / Double(sampleRate),
            transcribedSeconds: Double(transcribedSamples) / Double(sampleRate), chunkCount: chunkCount,
            processingSecondsAfterEnd: processingAfterEnd, boostedReplacements: boostedReplacements)
    }

    /// The longest wait for the vocabulary provider once the user has stopped recording.
    public static let providerDeadlineAfterEnd: TimeInterval = 0.15
    /// The longest wait for the vocabulary provider while the recording continues.
    public static let providerDeadlineWhileRecording: TimeInterval = 1
}

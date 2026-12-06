#if MOON_DIAGNOSTICS
import AVFoundation
import DictationCore
import DictationEngine
import Foundation
import TextProcessing

/// Exercises local inference with generated, 16 kHz mono WAVs. The caller supplies a fresh fixture directory.
@MainActor enum SpeechFeatureDiagnostics {
    static func run(directory: URL, models: URL, vocabularyModel: URL) async throws {
        let settings = try InterfaceDiagnostics.makeFixtureSettings(fixtureDirectory: directory)
        settings.configuration.correctionLearning.isEnabled = true
        settings.configuration.voiceSnippets = [.init(trigger: "meeting address", expansion: "Room 307")]
        let vocabulary = directory.appendingPathComponent("vocabulary.json")
        try VocabularyCorrections().save(to: vocabulary)
        let pipeline = TranscriptPipeline(settings: settings, vocabularyURL: vocabulary)
        let store = ModelStore(rootDirectory: models)
        let transcriber = SpeechTranscriber(compiledDirectory: store.revisionDirectory, vocabularyURL: store.vocabularyURL,
                                            computeTarget: .neuralEngine)
        try await transcriber.load()
        let detector = try VoiceActivityDetector(compiledModelURL: store.voiceActivityModelURL)
        func recognize(_ name: String, booster: VocabularyBooster? = nil,
                       blocked: VocabularyBoostBlockList = .init()) async throws -> StreamingTranscriptionResult {
            let file = try AVAudioFile(forReading: directory.appendingPathComponent(name + ".wav"))
            guard file.processingFormat.sampleRate == Double(SpeechAudioFormat.sampleRate),
                  file.processingFormat.channelCount == 1, let buffer = AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat, frameCapacity: 4096) else { throw CocoaError(.fileReadCorruptFile) }
            let session = StreamingTranscription(transcriber: transcriber, voiceActivity: detector, vocabularyBooster: booster,
                                                 vocabularyTerms: ["Kustomer"], vocabularyBlockList: blocked)
            while file.framePosition < file.length {
                try file.read(into: buffer, frameCount: buffer.frameCapacity)
                guard buffer.frameLength > 0, let samples = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
                session.append(Array(UnsafeBufferPointer(start: samples[0], count: Int(buffer.frameLength))))
            }
            return try await session.finish()
        }

        let snippet = try await recognize("snippet")
        print("snippet recognized: \(snippet.text)")
        print("snippet expanded: \(pipeline.prepare(snippet.text, bundleIdentifier: nil).finalText)")

        let instruction = try await recognize("instruction")
        let request = SelectionEditRequest(selection: "The meeting is on Monday.", instruction: instruction.text)
        print("edit instruction: \(instruction.text)")
        do {
            let response = try await TranscriptRepairCoordinator.withDeadline(SelectionEditService.perBackendTimeout) {
                try await FoundationModelsSelectionEditor().edit(request)
            }
            if case let .accepted(text) = SelectionEditValidator.validate(response, for: request) {
                print("validated edit: \(text)")
            } else {
                print("edit validation failed")
            }
        } catch { print("edit generation failed: \(error)") }

        let baseline = try await recognize("entity")
        let booster = try await VocabularyBooster.loadLocal(from: vocabularyModel)
        let neighbouringWords = try await recognize("neighbours", booster: booster)
        print("neighbouring words: \(neighbouringWords.text)")
        let boosted = try await recognize("entity", booster: booster)
        print("unboosted recognition: \(baseline.text)")
        print("boosted recognition: \(boosted.text)")
        let reversal = ObservedEdit(before: boosted.text, after: baseline.text, beginsField: true)
        pipeline.learnCorrections(from: reversal, applicationName: "Fixture", bundleIdentifier: nil,
                                  boostedReplacements: boosted.boostedReplacements)
        let learned = try LearnedCorrections.load(from: settings.learnedCorrections.fileURL)
        let pairs = learned.blockedBoosts.map { VocabularyBoostReplacement(original: $0.original, term: $0.term) }
        for pair in pairs { print("blocked replacement: \(pair.original) -> \(pair.term)") }
        let repeated = try await recognize("entity", booster: booster, blocked: VocabularyBoostBlockList(pairs))
        print("recognition after reversal: \(repeated.text)")
        print("repeated replacements: \(repeated.boostedReplacements.count)")
    }
}
#endif

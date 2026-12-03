import CoreML
import DictationCore
import FluidAudio
import Foundation

public enum EncoderComputeTarget: String, CaseIterable, Sendable {
    case neuralEngine
    case graphicsProcessor

    var computeUnits: MLComputeUnits {
        switch self {
        case .neuralEngine: return .cpuAndNeuralEngine
        case .graphicsProcessor: return .cpuAndGPU
        }
    }
}

public enum TranscriptionError: LocalizedError {
    case modelNotLoaded
    case audioTooShort
    case invalidVocabulary

    public var errorDescription: String? {
        switch self {
        case .modelNotLoaded: return "The speech model is not loaded."
        case .audioTooShort: return "The recording is too short to transcribe."
        case .invalidVocabulary: return "The speech model vocabulary is incomplete."
        }
    }
}

public struct TranscriptionOutcome: Sendable {
    public let text: String
    public let tokenTimings: [TokenTiming]?
    public let encoderFunction: String
    public let audioSeconds: Double
    public let processingSeconds: Double
}

/// Records completion on a monotonic clock. Active predictions already exercise the encoder,
/// including when a second recording starts before the previous recording has finished.
struct InferenceActivity {
    private(set) var lastInferenceUptime: ContinuousClock.Instant?
    private var activeInferences = 0

    mutating func beginInference() { activeInferences += 1 }

    mutating func beginWarmUpIfIdle(at now: ContinuousClock.Instant) -> Bool {
        guard activeInferences == 0 else { return false }
        if let lastInferenceUptime, now - lastInferenceUptime <= .seconds(25) { return false }
        beginInference()
        return true
    }

    mutating func finishInference(succeededAt completion: ContinuousClock.Instant?) {
        activeInferences -= 1
        if let completion { lastInferenceUptime = completion }
    }
}

/// Runs Parakeet Ultra from local precompiled components. Only the encoder uses the selected accelerator.
public actor SpeechTranscriber {
    static let leadingSilenceSamples = SpeechAudioFormat.sampleRate / 4

    private let compiledDirectory: URL
    private let vocabularyURL: URL
    private let computeTarget: EncoderComputeTarget
    private var manager: AsrManager?
    private var activity = InferenceActivity()

    public init(compiledDirectory: URL, vocabularyURL: URL, computeTarget: EncoderComputeTarget) {
        self.compiledDirectory = compiledDirectory
        self.vocabularyURL = vocabularyURL
        self.computeTarget = computeTarget
    }

    public var isLoaded: Bool { manager != nil }

    public func load() throws {
        guard !isLoaded else { return }
        let version = AsrModelVersion.ultra
        let raw = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: vocabularyURL))
        var vocabulary: [Int: String] = [:]
        for (key, piece) in raw {
            if let id = Int(key) { vocabulary[id] = piece }
        }
        guard (0..<version.blankId).allSatisfy({ vocabulary[$0] != nil }) else {
            throw TranscriptionError.invalidVocabulary
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let models = try AsrModels(
            encoder: loadModel("Encoder", units: computeTarget.computeUnits),
            preprocessor: loadModel("Preprocessor", units: .cpuOnly),
            decoder: loadModel("Decoder", units: .cpuOnly),
            joint: loadModel("JointDecisionv3", units: .cpuOnly),
            configuration: configuration, vocabulary: vocabulary, version: version)
        manager = AsrManager(models: models)
    }

    public func unload() {
        manager = nil
        activity = InferenceActivity()
    }

    public func transcribe(_ samples: [Float]) async throws -> TranscriptionOutcome {
        guard let manager else { throw TranscriptionError.modelNotLoaded }
        activity.beginInference()
        return try await predict(samples, using: manager)
    }

    /// Reserves the warm-up on this actor before suspending, so overlapping starts cannot enqueue two.
    public func warmUpIfIdle() async throws {
        try Task.checkCancellation()
        guard let manager else { throw TranscriptionError.modelNotLoaded }
        guard activity.beginWarmUpIfIdle(at: .now) else { return }
        _ = try await predict([Float](repeating: 0, count: SpeechAudioFormat.sampleRate), using: manager)
    }

    private func predict(_ samples: [Float], using manager: AsrManager) async throws -> TranscriptionOutcome {
        var completion: ContinuousClock.Instant?
        defer {
            if self.manager === manager { activity.finishInference(succeededAt: completion) }
        }
        try Task.checkCancellation()
        var padded = [Float](repeating: 0, count: Self.leadingSilenceSamples)
        padded.reserveCapacity(samples.count + Self.leadingSilenceSamples)
        padded.append(contentsOf: samples)
        guard padded.count >= ASRConstants.minimumRequiredSamples(forSampleRate: SpeechAudioFormat.sampleRate) else {
            throw TranscriptionError.audioTooShort
        }
        let start = ProcessInfo.processInfo.systemUptime
        var state = try TdtDecoderState()
        let result = try await manager.transcribe(padded, decoderState: &state)
        completion = .now
        return TranscriptionOutcome(
            text: TranscriptUnknownMarker.remove(from: result.text).trimmingCharacters(in: .whitespacesAndNewlines),
            tokenTimings: result.tokenTimings?.map {
                TokenTiming(token: TranscriptUnknownMarker.remove(fromPiece: $0.token), tokenId: $0.tokenId,
                            startTime: $0.startTime, endTime: $0.endTime, confidence: $0.confidence)
            },
            encoderFunction: "main",
            audioSeconds: Double(samples.count) / Double(SpeechAudioFormat.sampleRate),
            processingSeconds: ProcessInfo.processInfo.systemUptime - start)
    }

    private func loadModel(_ name: String, units: MLComputeUnits) throws -> MLModel {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = units
        let url = compiledDirectory.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
        return try MLModel(contentsOf: url, configuration: configuration)
    }
}

public enum ProcessMemory {
    /// Current physical footprint of this process in bytes, the figure Activity Monitor reports as Memory. Returns 0
    /// when the kernel call fails.
    public static func physicalFootprint() -> UInt64 {
        var information = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &information) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? information.phys_footprint : 0
    }

    /// Peak physical footprint since process start, from the kernel's lifetime maximum. Returns 0 when the kernel call
    /// fails.
    public static func peakPhysicalFootprint() -> UInt64 {
        var information = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &information) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(max(information.ledger_phys_footprint_peak, 0)) : 0
    }
}

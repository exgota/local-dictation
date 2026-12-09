import Foundation

/// One buffer of microphone audio, measured twice.
public struct MicrophoneLevel: Sendable, Equatable {
    /// Everything the microphone delivered, in dBFS from -140 for silence to 0 at full scale. It tells a dead
    /// microphone from a quiet room.
    public let input: Float
    /// The sum of the squared samples left above mains hum. The indicator's level pipeline averages it over each of
    /// its steps.
    public let voiceSumOfSquares: Double
    public let sampleCount: Int

    public init(input: Float, voiceSumOfSquares: Double, sampleCount: Int) {
        self.input = input
        self.voiceSumOfSquares = voiceSumOfSquares
        self.sampleCount = sampleCount
    }
}

/// Measures consecutive capture buffers. Only the meter's copy of the audio is filtered; transcription hears it as
/// captured.
public struct MicrophoneLevelMeter: Sendable {
    /// Mains hum and its first harmonic, 50 or 60 Hz and 100 or 120 Hz, fall below this. Speech carries enough above it.
    public static let cutoffFrequency = 180.0

    // Two biquad sections, Q 0.5412 and 1.3066, which together form a fourth-order Butterworth high-pass.
    private var sections: [HighPassSection]

    public init(sampleRate: Int = SpeechAudioFormat.sampleRate) {
        sections = [0.5412, 1.3066].map { HighPassSection(sampleRate: Double(sampleRate), frequency: Self.cutoffFrequency, quality: $0) }
    }

    public mutating func measure(_ samples: [Float]) -> MicrophoneLevel {
        var inputSquares: Float = 0
        var voiceSquares = 0.0
        for sample in samples {
            let filtered = sections[1].step(sections[0].step(Double(sample)))
            inputSquares += sample * sample
            voiceSquares += filtered * filtered
        }
        return MicrophoneLevel(input: Self.decibels(inputSquares, count: samples.count), voiceSumOfSquares: voiceSquares,
                               sampleCount: samples.count)
    }

    private static func decibels(_ sumOfSquares: Float, count: Int) -> Float {
        guard count > 0 else { return -140 }
        let rootMeanSquare = (sumOfSquares / Float(count)).squareRoot()
        return min(20 * log10(max(rootMeanSquare, 1e-7)), 0)
    }
}

/// A biquad high-pass in transposed direct form II, as the playground's `highPassFilter`.
struct HighPassSection: Sendable {
    private let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0, z2 = 0.0

    init(sampleRate: Double, frequency: Double, quality: Double) {
        let angle = 2 * Double.pi * frequency / sampleRate, c = cos(angle), alpha = sin(angle) / (2 * quality), a0 = 1 + alpha
        b0 = (1 + c) / 2 / a0
        b1 = -(1 + c) / a0
        b2 = (1 + c) / 2 / a0
        a1 = -2 * c / a0
        a2 = (1 - alpha) / a0
    }

    mutating func step(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// The indicator's level pipeline (build specification, section 3 and Appendix C): an adaptive noise floor, a voice
/// gate and one loudness from 0 to 1. Mains hum holds it at zero; it moves only while the gate is open.
public struct IndicatorLevelAnalyzer: Sendable {
    public private(set) var level = 0.0
    public private(set) var isOpen = false
    private var floor: Double?
    private var peak = 0.0
    private var hold = 0.0
    private var decibels = -120.0

    public init() {}

    /// One step of the pipeline. `meanSquare` is the high-passed power of the samples since the last step, nil when
    /// none arrived; the last level then holds while the gate and smoothing run on.
    public mutating func process(meanSquare: Double?, dt: Double) {
        // The display runs frames before the microphone's first buffer arrives. Seeding the floor from the -120 dB
        // placeholder held the gate open for the whole recording and lit the bars on hum alone.
        if meanSquare == nil && floor == nil { return }
        if let meanSquare { decibels = 10 * log10(meanSquare + 1e-12) }
        let level = decibels
        let floor: Double
        if let current = self.floor {
            if level < current { floor = current + (level - current) * (1 - exp(-dt / 0.3)) }
            else if !isOpen { floor = current + min(level - current, 0.8 * dt) }
            else { floor = current }
        } else {
            floor = level
            peak = level + 30
        }
        self.floor = floor
        let openAt = floor + 9, closeAt = floor + 5
        if level > openAt {
            isOpen = true
            hold = 0.22
        } else if level < closeAt {
            hold -= dt
            if hold <= 0 { isOpen = false }
        }
        peak = max(level, peak - 2 * dt, floor + 27)
        let span = max(22, peak - closeAt)
        let target = isOpen ? min(1, max(0, (level - closeAt) / span)) : 0
        let tau = target > self.level ? 0.03 : 0.08
        self.level += (target - self.level) * (1 - exp(-dt / tau))
        // Without this snap the level decays forever and silence never stops drawing.
        if !isOpen && self.level < 0.003 { self.level = 0 }
    }
}

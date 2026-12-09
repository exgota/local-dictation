import Foundation

/// The two levels of one buffer of microphone audio, in dBFS from -140 for silence to 0 at full scale.
public struct MicrophoneLevel: Sendable, Equatable {
    /// Everything the microphone delivered. It tells a dead microphone from a quiet room.
    public let input: Float
    /// What is left above mains hum. The listening moon follows it.
    public let voice: Float
}

/// Measures consecutive capture buffers. Only the meter's copy of the audio is filtered; transcription hears it as
/// captured.
public struct MicrophoneLevelMeter: Sendable {
    /// Mains hum and its first harmonic, 50 or 60 Hz and 100 or 120 Hz, fall below this. Speech carries enough above it.
    public static let cutoffFrequency = 200.0

    // A second-order Butterworth high-pass.
    private let gain: Float
    private let firstFeedback: Float
    private let secondFeedback: Float
    private var previousInput: (Float, Float) = (0, 0)
    private var previousOutput: (Float, Float) = (0, 0)

    public init(sampleRate: Int = SpeechAudioFormat.sampleRate) {
        let angle = 2 * Double.pi * Self.cutoffFrequency / Double(sampleRate)
        let bandwidth = sin(angle) / 2.0.squareRoot()
        gain = Float((1 + cos(angle)) / 2 / (1 + bandwidth))
        firstFeedback = Float(-2 * cos(angle) / (1 + bandwidth))
        secondFeedback = Float((1 - bandwidth) / (1 + bandwidth))
    }

    public mutating func measure(_ samples: [Float]) -> MicrophoneLevel {
        var inputSquares: Float = 0
        var voiceSquares: Float = 0
        for sample in samples {
            let difference = sample - 2 * previousInput.0 + previousInput.1
            let filtered = gain * difference - firstFeedback * previousOutput.0 - secondFeedback * previousOutput.1
            previousInput = (sample, previousInput.0)
            previousOutput = (filtered, previousOutput.0)
            inputSquares += sample * sample
            voiceSquares += filtered * filtered
        }
        return MicrophoneLevel(input: Self.decibels(inputSquares, count: samples.count),
                               voice: Self.decibels(voiceSquares, count: samples.count))
    }

    private static func decibels(_ sumOfSquares: Float, count: Int) -> Float {
        guard count > 0 else { return -140 }
        let rootMeanSquare = (sumOfSquares / Float(count)).squareRoot()
        return min(20 * log10(max(rootMeanSquare, 1e-7)), 0)
    }
}

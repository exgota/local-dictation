import XCTest
@testable import DictationCore

final class MicrophoneLevelMeterTests: XCTestCase {
    /// The listening moon starts to grow above this level.
    private let moonFloor: Float = -50

    func testMainsHumStaysUnderTheMoonsFloorAndStillCountsAsInput() {
        for mains in [50.0, 60.0] {
            // Both partials together are -44 dBFS, 4 dB above the hum measured on a headphone-jack microphone.
            let hum = zip(tone(mains, decibels: -47), tone(2 * mains, decibels: -47)).map(+)
            var meter = MicrophoneLevelMeter()
            _ = meter.measure(Array(hum[..<1600]))
            let settled = meter.measure(Array(hum[1600..<3200]))
            XCTAssertLessThan(settled.voice, moonFloor, "\(mains) Hz mains")
            XCTAssertEqual(settled.input, -44, accuracy: 0.5, "\(mains) Hz mains")
        }
    }

    func testSpeechFrequenciesPassNearlyUnchanged() {
        for frequency in [500.0, 1000.0, 3000.0] {
            let speech = tone(frequency, decibels: -35)
            var meter = MicrophoneLevelMeter()
            _ = meter.measure(Array(speech[..<1600]))
            XCTAssertEqual(meter.measure(Array(speech[1600..<3200])).voice, -35, accuracy: 0.3, "\(frequency) Hz")
        }
    }

    func testBufferBoundariesDoNotDisturbTheFilter() {
        let samples = Array(zip(tone(60, decibels: -40), tone(700, decibels: -45)).map(+)[..<3200])
        var whole = MicrophoneLevelMeter()
        var pieces = MicrophoneLevelMeter()
        let expected = whole.measure(samples).voice
        let meanSquares = stride(from: 0, to: samples.count, by: 160).map { start in
            powf(10, pieces.measure(Array(samples[start..<start + 160])).voice / 10)
        }
        XCTAssertEqual(10 * log10(meanSquares.reduce(0, +) / Float(meanSquares.count)), expected, accuracy: 0.01)
    }

    func testEmptyBufferReadsAsSilence() {
        var meter = MicrophoneLevelMeter()
        XCTAssertEqual(meter.measure([]), MicrophoneLevel(input: -140, voice: -140))
    }

    /// One second of a sine at the given RMS level.
    private func tone(_ frequency: Double, decibels: Double) -> [Float] {
        let amplitude = pow(10, decibels / 20) * 2.0.squareRoot()
        return (0..<SpeechAudioFormat.sampleRate).map {
            Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / Double(SpeechAudioFormat.sampleRate)))
        }
    }
}

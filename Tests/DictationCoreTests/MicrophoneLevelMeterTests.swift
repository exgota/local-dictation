import XCTest
@testable import DictationCore

final class MicrophoneLevelMeterTests: XCTestCase {
    func testMainsHumIsCutAndStillCountsAsInput() {
        for mains in [50.0, 60.0] {
            let hum = tone(mains, decibels: -47)
            var meter = MicrophoneLevelMeter()
            _ = meter.measure(Array(hum[..<1600]))
            let settled = meter.measure(Array(hum[1600..<3200]))
            XCTAssertLessThan(voiceDecibels(settled), -47 - 35, "\(mains) Hz mains")
            XCTAssertEqual(settled.input, -47, accuracy: 0.5, "\(mains) Hz mains")
        }
    }

    func testSpeechFrequenciesPassNearlyUnchanged() {
        for frequency in [500.0, 1000.0, 3000.0] {
            let speech = tone(frequency, decibels: -35)
            var meter = MicrophoneLevelMeter()
            _ = meter.measure(Array(speech[..<1600]))
            XCTAssertEqual(voiceDecibels(meter.measure(Array(speech[1600..<3200]))), -35, accuracy: 0.3, "\(frequency) Hz")
        }
    }

    func testBufferBoundariesDoNotDisturbTheFilter() {
        let samples = Array(zip(tone(60, decibels: -40), tone(700, decibels: -45)).map(+)[..<3200])
        var whole = MicrophoneLevelMeter()
        var pieces = MicrophoneLevelMeter()
        let expected = whole.measure(samples).voiceSumOfSquares
        let sum = stride(from: 0, to: samples.count, by: 160).map { pieces.measure(Array(samples[$0..<$0 + 160])).voiceSumOfSquares }
            .reduce(0, +)
        XCTAssertEqual(sum, expected, accuracy: expected * 1e-9)
    }

    func testEmptyBufferReadsAsSilence() {
        var meter = MicrophoneLevelMeter()
        XCTAssertEqual(meter.measure([]), MicrophoneLevel(input: -140, voiceSumOfSquares: 0, sampleCount: 0))
    }

    private func voiceDecibels(_ level: MicrophoneLevel) -> Double {
        10 * log10(level.voiceSumOfSquares / Double(level.sampleCount) + 1e-12)
    }

    /// One second of a sine at the given RMS level.
    private func tone(_ frequency: Double, decibels: Double) -> [Float] {
        let amplitude = pow(10, decibels / 20) * 2.0.squareRoot()
        return (0..<SpeechAudioFormat.sampleRate).map {
            Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / Double(SpeechAudioFormat.sampleRate)))
        }
    }
}

final class IndicatorLevelAnalyzerTests: XCTestCase {
    private let step = 1.0 / 60

    private func power(_ decibels: Double) -> Double { pow(10, decibels / 10) }

    func testSteadyHumHoldsTheBarsAtRest() {
        var analyzer = IndicatorLevelAnalyzer()
        for index in 0..<600 {
            // Hum near -48 dBFS that wanders by a decibel.
            analyzer.process(meanSquare: power(-48 + sin(Double(index) * 0.3)), dt: step)
            XCTAssertFalse(analyzer.isOpen)
            XCTAssertEqual(analyzer.level, 0)
        }
    }

    func testFramesBeforeTheFirstBufferDoNotSeedTheFloor() {
        var analyzer = IndicatorLevelAnalyzer()
        // About 70 ms of display frames run before the microphone delivers its first buffer.
        for _ in 0..<5 { analyzer.process(meanSquare: nil, dt: step) }
        for index in 0..<600 {
            analyzer.process(meanSquare: power(-48 + sin(Double(index) * 0.3)), dt: step)
            XCTAssertFalse(analyzer.isOpen, "Hum must not open the gate at step \(index)")
            XCTAssertEqual(analyzer.level, 0)
        }
    }

    func testVoiceOpensTheGateAndTheLevelSnapsToZeroAfterIt() {
        var analyzer = IndicatorLevelAnalyzer()
        for _ in 0..<120 { analyzer.process(meanSquare: power(-60), dt: step) }
        for _ in 0..<30 { analyzer.process(meanSquare: power(-30), dt: step) }
        XCTAssertTrue(analyzer.isOpen)
        XCTAssertGreaterThan(analyzer.level, 0.5)
        var stepsToRest = 0
        while analyzer.level > 0 && stepsToRest < 120 {
            analyzer.process(meanSquare: power(-60), dt: step)
            stepsToRest += 1
        }
        XCTAssertEqual(analyzer.level, 0, "The level must reach exactly zero, or silence never stops drawing")
        // The 0.22 s hold, then a fall with a 0.08 s time constant.
        XCTAssertLessThan(Double(stepsToRest) * step, 0.9)
        XCTAssertFalse(analyzer.isOpen)
    }

    func testRisesFastAndFallsWithinAboutTwoHundredMilliseconds() {
        var analyzer = IndicatorLevelAnalyzer()
        for _ in 0..<120 { analyzer.process(meanSquare: power(-60), dt: step) }
        analyzer.process(meanSquare: power(-25), dt: step)
        let first = analyzer.level
        for _ in 0..<5 { analyzer.process(meanSquare: power(-25), dt: step) }
        XCTAssertGreaterThan(first, 0.3, "τ = 0.03 s reaches most of the target in one 60 Hz step")
        let peak = analyzer.level
        // The gate holds 0.22 s after the voice stops, then the level falls with τ = 0.08 s.
        for _ in 0..<Int(0.22 / step) { analyzer.process(meanSquare: power(-60), dt: step) }
        for _ in 0..<Int(0.2 / step) { analyzer.process(meanSquare: power(-60), dt: step) }
        XCTAssertLessThan(analyzer.level, peak * 0.1)
    }

    func testMissingSamplesHoldTheLastLevel() {
        var analyzer = IndicatorLevelAnalyzer()
        for _ in 0..<120 { analyzer.process(meanSquare: power(-60), dt: step) }
        for _ in 0..<10 { analyzer.process(meanSquare: power(-30), dt: step) }
        let level = analyzer.level
        analyzer.process(meanSquare: nil, dt: step)
        XCTAssertTrue(analyzer.isOpen)
        XCTAssertGreaterThanOrEqual(analyzer.level, level * 0.95)
    }
}

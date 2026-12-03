import XCTest

@testable import DictationCore

final class SpeechWindowBufferTests: XCTestCase {
    func testShortClipsHaveOneFinalWindowStartingAtTheFirstSample() {
        let rate = SpeechAudioFormat.sampleRate
        for count in [rate / 2, 4 * rate, 12 * rate - 1] {
            var buffer = SpeechWindowBuffer()
            let input = (0..<count).map(Float.init)
            var position = 0
            while position < count {
                let end = min(position + 4096, count)
                buffer.append(contentsOf: input[position..<end])
                XCTAssertFalse(buffer.hasFullWindow)
                position = end
            }
            XCTAssertTrue(buffer.needsFinalWindow)
            XCTAssertEqual(buffer.startSample, 0)
            XCTAssertEqual(buffer.window(), input)
            buffer.advance()
            XCTAssertFalse(buffer.needsFinalWindow)
        }
    }

    func testWindowsRetainAllSamplesAndOneBoundedTail() {
        var buffer = SpeechWindowBuffer()
        // 16 kHz: 14.5 seconds per decode, a 12.5-second hop, and 32,000 samples heard twice.
        let window = 232_000
        let hop = 200_000
        let input = (0..<(window + hop + 100)).map(Float.init)
        buffer.append(contentsOf: input[...])
        XCTAssertEqual(buffer.window(), Array(input[..<window]))
        buffer.advance()
        XCTAssertEqual(buffer.latestWindowEnd - buffer.startSample, 32_000)
        XCTAssertEqual(buffer.startSample, hop)
        XCTAssertEqual(buffer.window(), Array(input[hop..<(hop + window)]))
        buffer.advance()
        XCTAssertTrue(buffer.needsFinalWindow)
        XCTAssertEqual(buffer.window(), Array(input[(2 * hop)...]))
        XCTAssertLessThan(buffer.count, window)
    }

    func testExactWindowHasNoRedundantTail() {
        var buffer = SpeechWindowBuffer()
        buffer.append(contentsOf: [Float](repeating: 1, count: SpeechWindowBuffer.windowSampleCount)[...])
        buffer.advance()
        XCTAssertFalse(buffer.needsFinalWindow)
        buffer.append(contentsOf: [2][...])
        XCTAssertTrue(buffer.needsFinalWindow)
        XCTAssertEqual(buffer.window().count, 32_001)
        XCTAssertEqual(buffer.window().last, 2)
    }

    func testTenMinutesStayCoveredWithAWindowSizedBuffer() {
        var buffer = SpeechWindowBuffer()
        let sampleCount = 10 * 60 * SpeechAudioFormat.sampleRate
        let frameSize = 4096
        var position = 0
        var coveredEnd = 0
        var maximumRetained = 0
        while position < sampleCount {
            let length = min(frameSize, sampleCount - position)
            let frame = (position..<(position + length)).map(Float.init)
            buffer.append(contentsOf: frame[...])
            position += length
            maximumRetained = max(maximumRetained, buffer.count)
            while buffer.hasFullWindow {
                let window = buffer.window()
                XCTAssertLessThanOrEqual(buffer.startSample, coveredEnd)
                XCTAssertEqual(window.first, Float(buffer.startSample))
                XCTAssertEqual(window.last, Float(buffer.startSample + window.count - 1))
                coveredEnd = buffer.startSample + window.count
                buffer.advance()
            }
        }
        if buffer.needsFinalWindow {
            let window = buffer.window()
            XCTAssertLessThanOrEqual(buffer.startSample, coveredEnd)
            XCTAssertEqual(window.last, Float(sampleCount - 1))
            coveredEnd = buffer.startSample + window.count
        }
        XCTAssertEqual(coveredEnd, sampleCount)
        XCTAssertLessThanOrEqual(maximumRetained, SpeechWindowBuffer.windowSampleCount + frameSize - 1)
    }

    func testResetDoesNotReplayInvalidWindow() {
        var buffer = SpeechWindowBuffer()
        let input = (0..<432_032).map(Float.init)
        buffer.append(contentsOf: input[...])
        buffer.advance()
        XCTAssertEqual(buffer.latestWindowEnd, 232_000)
        XCTAssertEqual(buffer.startSample, 200_000)
        buffer.advance(reset: true)
        XCTAssertEqual(buffer.startSample, 432_000)
        XCTAssertEqual(buffer.window(), Array(input[432_000...]))
        XCTAssertTrue(buffer.needsFinalWindow)
    }
}

import XCTest
@testable import DictationEngine

final class InferenceActivityTests: XCTestCase {
    func testWarmUpWaitsMoreThanTwentyFiveSecondsSinceSuccessfulInference() {
        var activity = InferenceActivity()
        let start = ContinuousClock.now
        XCTAssertTrue(activity.beginWarmUpIfIdle(at: start))
        XCTAssertFalse(activity.beginWarmUpIfIdle(at: start + .seconds(60)))
        let completion = start + .seconds(61)
        activity.finishInference(succeededAt: completion)
        XCTAssertFalse(activity.beginWarmUpIfIdle(at: completion + .seconds(25)))
        XCTAssertTrue(activity.beginWarmUpIfIdle(at: completion + .seconds(25) + .milliseconds(1)))
    }

    func testOverlappingRealPredictionsKeepEncoderActiveAndRefreshIdleTime() {
        var activity = InferenceActivity()
        let start = ContinuousClock.now
        activity.beginInference()
        activity.beginInference()
        activity.finishInference(succeededAt: start)
        XCTAssertFalse(activity.beginWarmUpIfIdle(at: start + .seconds(26)))
        activity.finishInference(succeededAt: start + .seconds(27))
        XCTAssertFalse(activity.beginWarmUpIfIdle(at: start + .seconds(52)))
        XCTAssertTrue(activity.beginWarmUpIfIdle(at: start + .seconds(53)))
    }

    func testFailedWarmUpCanRetryAndFailedInferenceDoesNotResetTheClock() {
        var activity = InferenceActivity()
        let start = ContinuousClock.now
        XCTAssertTrue(activity.beginWarmUpIfIdle(at: start))
        activity.finishInference(succeededAt: nil)
        XCTAssertTrue(activity.beginWarmUpIfIdle(at: start))
        activity.finishInference(succeededAt: start)
        activity.beginInference()
        activity.finishInference(succeededAt: nil)
        XCTAssertEqual(activity.lastInferenceUptime, start)
        XCTAssertTrue(activity.beginWarmUpIfIdle(at: start + .seconds(26)))
    }
}

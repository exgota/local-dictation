import XCTest
@testable import DictationCore

final class MoonSetupAnimationTests: XCTestCase {
    func testSetupTransitionBoundaries() {
        XCTAssertEqual(MoonSetupAnimation.transition(after: 0), 0)
        XCTAssertEqual(MoonSetupAnimation.transition(after: 0.2375), 0.0625, accuracy: 0.000001)
        XCTAssertEqual(MoonSetupAnimation.transition(after: 0.475), 0.5, accuracy: 0.000001)
        XCTAssertEqual(MoonSetupAnimation.transition(after: 0.95), 1)
    }

    func testReduceMotionFreezesOnlyTheShaderClock() {
        XCTAssertEqual(MoonSetupAnimation.shaderTime(elapsed: 8, reduceMotion: true), 2)
        XCTAssertEqual(MoonSetupAnimation.shaderTime(elapsed: 8, reduceMotion: false), 8)
    }

    func testSetupCompletesTheMoonBeforeChangingToTheFunctionKey() {
        var animation = MoonSetupAnimation(shape: 0, ready: false)
        animation.update(shape: 0, progress: 0.5, ready: false, at: 1)
        XCTAssertEqual(animation.frame(at: 1).phase, 0.5)
        animation.update(shape: 2, progress: 1.5, ready: true, at: 2)
        XCTAssertEqual(animation.frame(at: 2).next, 0)
        XCTAssertEqual(animation.frame(at: 2.4).phase, 1.25, accuracy: 0.000001)
        XCTAssertEqual(animation.frame(at: 2.8).phase, 1.5, accuracy: 0.000001)
        XCTAssertEqual(animation.frame(at: 3.79).next, 0)
        XCTAssertEqual(animation.frame(at: 3.81).next, 2)
        XCTAssertEqual(animation.frame(at: 4.285).transition, 0.5, accuracy: 0.000001)
    }

    func testSetupStartsWithTheCorrectShapeAndResetsAfterPermissionRevocation() {
        var animation = MoonSetupAnimation(shape: 1, ready: false)
        XCTAssertEqual(animation.frame(at: 0).transition, 1)
        animation.update(shape: 2, progress: 0, ready: false, at: 1)
        XCTAssertEqual(animation.frame(at: 1).previous, 1)
        XCTAssertEqual(animation.frame(at: 1).next, 2)
        animation.update(shape: 0, progress: 0.99, ready: false, at: 2)
        animation.update(shape: 2, progress: 1.5, ready: true, at: 3)
        animation.update(shape: 1, progress: 1.5, ready: true, at: 4)
        XCTAssertEqual(animation.frame(at: 4).next, 1)
    }
}

import XCTest
@testable import DictationCore

final class RecordingIndicatorModelTests: XCTestCase {
    typealias Model = RecordingIndicatorModel
    typealias State = RecordingIndicatorModel.State
    private let step = 1.0 / 120

    private func label(_ kind: Model.Label.Part.Kind, _ text: String, width: Double) -> Model.Label {
        Model.Label(parts: [.init(kind: kind, text: text, textWidth: width)])
    }

    private func voice(_ model: inout Model, at seconds: Double) {
        model.level = min(1, max(0, 0.55 + 0.25 * sin(seconds * 13) + 0.1 * sin(seconds * 31)))
        model.gateIsOpen = true
    }

    /// Steps the model, calling `check` with each frame and the time since the start.
    private func run(_ model: inout Model, for seconds: Double, from start: Double = 0, voiced: Bool = true,
                     check: (Model.Frame?, Double) -> Void = { _, _ in }) {
        var time = start
        for _ in 0..<Int((seconds / step).rounded()) {
            if voiced, model.state.isLive { voice(&model, at: time) }
            model.update(by: step)
            time += step
            check(model.frame(), time)
        }
    }

    private func listening(reduceMotion: Bool = false, instruction: Bool = false) -> Model {
        var model = Model()
        model.reduceMotion = reduceMotion
        model.setState(.appearing, next: instruction ? .instruction : .listening)
        run(&model, for: 1)
        return model
    }

    // MARK: One rule for every transition

    /// No frame shows bars over words or an icon, or anything outside the capsule.
    private func assertNothingOverlapsOrIsCut(_ frame: Model.Frame?, _ time: Double, _ name: String,
                                              file: StaticString = #filePath, line: UInt = #line) {
        guard let frame, frame.presence > 0.004 else { return }
        let half = frame.width / 2
        var bars: [ClosedRange<Double>] = []
        if let plan = frame.bars, plan.alpha > 0.004 {
            for index in 0..<Model.Layout.barCount where plan.visibility[index] > 0.002 {
                let height = (Model.Layout.barRest + (Model.Layout.barMaximum - Model.Layout.barRest) * plan.values[index])
                    * (plan.reduceMotion ? 1 : Model.easeOutCubic(plan.visibility[index])) * (1 - plan.shrink)
                guard height >= 0.25 else { continue }
                let x = plan.x + (Double(index) - Model.Layout.barMiddle) * Model.Layout.barPitch
                bars.append((x - 1)...(x + 1))
                XCTAssertLessThanOrEqual(abs(x) + 1, half + 0.01, "\(name): bar \(index) cut at \(time)", file: file, line: line)
            }
        }
        var others: [ClosedRange<Double>] = []
        for placed in frame.labels where placed.alpha > 0.004 {
            let range = placed.x...(placed.x + placed.label.width)
            others.append(range)
            XCTAssertGreaterThanOrEqual(range.lowerBound, -half - 0.01, "\(name): words cut at \(time)", file: file, line: line)
            XCTAssertLessThanOrEqual(range.upperBound, half + 0.01, "\(name): words cut at \(time)", file: file, line: line)
        }
        if let icons = frame.icons, icons.presence > 0.004 {
            for layer in [icons.a, icons.b] {
                let extent = 11 * layer.size / Model.Layout.besideIconSize
                let range = (layer.x - extent)...(layer.x + extent)
                others.append(range)
                XCTAssertGreaterThanOrEqual(range.lowerBound, -half - 0.01, "\(name): icon cut at \(time)", file: file, line: line)
                XCTAssertLessThanOrEqual(range.upperBound, half + 0.01, "\(name): icon cut at \(time)", file: file, line: line)
            }
        }
        for bar in bars {
            for other in others {
                XCTAssertFalse(bar.overlaps(other), "\(name): a bar crosses words or an icon at \(time)", file: file, line: line)
            }
        }
    }

    private func verify(_ name: String, from start: Model, _ transitions: [(after: Double, apply: (inout Model) -> Void)],
                        tail: Double = 2) {
        for reduceMotion in [false, true] {
            var model = start
            model.reduceMotion = reduceMotion
            for transition in transitions {
                transition.apply(&model)
                run(&model, for: transition.after) { assertNothingOverlapsOrIsCut($0, $1, name + (reduceMotion ? " reduced" : "")) }
            }
            run(&model, for: tail) { assertNothingOverlapsOrIsCut($0, $1, name + (reduceMotion ? " reduced" : "")) }
        }
    }

    func testEveryVerifiedTransitionKeepsTheRule() {
        let newer = label(.key, "⌥⇧V", width: 30), copied = label(.key, "⌘V", width: 20)
        let check = label(.text, "Check what got typed", width: 132), again = label(.text, "Say it again", width: 76)
        verify("appear", from: Model(), [(1, { $0.setState(.appearing, next: .listening) })])
        for state in [State.stopped, .cancelled, .polishing, .waiting, .microphoneSilent] {
            verify("listening to \(state)", from: listening(), [(2, { $0.setState(state) })])
        }
        verify("microphone silent and back", from: listening(), [(1.2, { $0.setState(.microphoneSilent) }), (1, { $0.setState(.listening) })])
        for (state, words) in [(State.copied, copied), (.clipboardNewer, newer), (.deliveryTimedOut, check), (.transcriptionTimedOut, again)] {
            verify("listening to \(state)", from: listening(), [(1, { $0.setState(state, label: words) })], tail: 5)
        }
        verify("listening to password", from: listening(), [(1, { $0.setState(.passwordRefused) })])
        verify("copied to pasted", from: listening(), [(1.4, { $0.setState(.copied, label: copied) }), (1.5, { $0.setState(.pasted) })])
        verify("copied to recording", from: listening(), [(1.4, { $0.setState(.copied, label: copied) }),
                                                          (1, { $0.setState(.appearing, next: .listening) })])
        verify("pasted to recording", from: listening(), [(1.4, { $0.setState(.copied, label: copied) }), (0.6, { $0.setState(.pasted) }),
                                                          (1, { $0.setState(.appearing, next: .listening) })])
        verify("instruction to editing", from: listening(instruction: true), [(2, { $0.setState(.editing) })])
    }

    // MARK: Timings

    func testOpensFromTheCircleAndShowsTheFirstBarWithinAHundredMilliseconds() throws {
        var model = Model()
        model.setState(.appearing, next: .listening)
        XCTAssertEqual(model.width, 50)
        var firstBar: Double?
        var widthAt200: Double?
        run(&model, for: 0.3) { frame, time in
            if firstBar == nil, let bars = frame?.bars, bars.visibility.contains(where: { $0 > 0.002 }) { firstBar = time }
            if abs(time - 0.2) < 0.001 { widthAt200 = frame?.width }
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(firstBar), 0.1)
        // A critically damped spring at 24 rad/s reaches about 95 % in 200 ms and never overshoots.
        let travelled = (try XCTUnwrap(widthAt200) - 50) / (124 - 50)
        XCTAssertGreaterThan(travelled, 0.9)
        XCTAssertLessThanOrEqual(model.width, 124 + 1e-9)
        XCTAssertEqual(model.state, .listening)
    }

    func testStoppedSettlesThenLeavesInATotalOf240Milliseconds() {
        var model = listening()
        model.setState(.stopped)
        var lastVisible = 0.0
        run(&model, for: 0.4, voiced: false) { frame, time in if frame != nil { lastVisible = time } }
        XCTAssertEqual(lastVisible, 0.24, accuracy: step + 1e-9)
        XCTAssertTrue(model.isIdle)
    }

    func testCancelledSinksBelowRest() {
        var model = listening()
        model.setState(.cancelled)
        run(&model, for: 0.1, voiced: false)
        let bars = try? XCTUnwrap(model.frame()?.bars)
        XCTAssertEqual(bars?.sink ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(bars?.shrink ?? 0, 0.6, accuracy: 1e-9)
    }

    func testWorkingRippleStartsAtOnceAndKeepsTheCapsule() {
        var model = listening()
        let frozen = model.frame()?.bars?.values
        model.setState(.polishing)
        model.update(by: step)
        let first = model.frame()
        XCTAssertNotEqual(first?.bars?.values, frozen, "The ripple must start on the first frame after the stop")
        XCTAssertGreaterThan(first?.bars?.dim ?? 0, 0)
        run(&model, for: 1, voiced: false) { frame, _ in XCTAssertEqual(frame?.width ?? 0, 124, accuracy: 1e-3) }
        // Settled ripple: never flat, crest about 10 pt.
        let values = model.frame()?.bars?.values ?? []
        let crest = (10 - 4.5) / (28 - 4.5)
        XCTAssertGreaterThanOrEqual(values.min() ?? 0, crest * 0.35 - 1e-9)
        XCTAssertLessThanOrEqual(values.max() ?? 1, crest + 1e-9)
    }

    func testWaitingClosesToTheRingAfterOnePointTwoSeconds() {
        var model = listening()
        model.setState(.waiting)
        run(&model, for: 1.15, voiced: false)
        XCTAssertNotNil(model.frame()?.bars)
        run(&model, for: 1, voiced: false)
        XCTAssertNil(model.frame()?.bars)
        XCTAssertEqual(model.frame()?.icons?.a.icon, .progressRing)
        XCTAssertEqual(model.width, 50, accuracy: 0.5)
    }

    func testLabelledWidthIsIconWordsAndPadding() {
        var model = listening()
        let words = label(.text, "Say it again", width: 76)
        model.setState(.transcriptionTimedOut, label: words)
        run(&model, for: 1.5, voiced: false)
        XCTAssertEqual(model.width, 22 + 7 + 76 + 36, accuracy: 0.01)
        XCTAssertEqual(model.frame()?.labels.first?.x ?? 0, -(22 + 7 + 76) / 2 + 29, accuracy: 1e-9)
        // A key is its text plus 10 pt.
        XCTAssertEqual(label(.key, "⌘V", width: 20).width, 30)
    }

    func testCopiedCountdownHoldsWhileHovered() {
        var model = listening()
        model.setState(.copied, label: label(.key, "⌘V", width: 20))
        run(&model, for: 1, voiced: false)
        model.hovered = true
        run(&model, for: 10, voiced: false)
        XCTAssertEqual(model.state, .copied)
        XCTAssertEqual(model.frame()?.countdown?.remaining ?? 0, 0.8, accuracy: 0.01)
        model.hovered = false
        run(&model, for: 4.1, voiced: false)
        XCTAssertEqual(model.state, .hidden)
    }

    func testPastedMeltsTheClipboardIntoTheCheckAndCloses() {
        var model = listening()
        model.setState(.copied, label: label(.key, "⌘V", width: 20))
        run(&model, for: 1.5, voiced: false)
        model.setState(.pasted)
        var sawMelt = false
        run(&model, for: 1, voiced: false) { frame, _ in
            if let icons = frame?.icons, icons.a.icon == .clipboard, icons.b.icon == .check, icons.mix > 0, icons.mix < 1 { sawMelt = true }
        }
        XCTAssertTrue(sawMelt)
        XCTAssertEqual(model.frame()?.icons?.a.icon, .check)
        XCTAssertEqual(model.width, 50, accuracy: 0.5)
    }

    // MARK: Silence and Reduce Motion

    func testSilenceCostsNoFrames() {
        var model = Model()
        model.setState(.appearing, next: .listening)
        run(&model, for: 1, voiced: false)
        let key = model.frame()?.drawKey(scale: 2)
        run(&model, for: 1, voiced: false) { frame, _ in XCTAssertEqual(frame?.drawKey(scale: 2), key) }
    }

    func testReduceMotionCutsWidthScaleTurnAndRippleButKeepsTheRing() {
        var model = Model()
        model.reduceMotion = true
        model.setState(.appearing, next: .listening)
        XCTAssertEqual(model.width, 124)
        model.update(by: step)
        XCTAssertEqual(model.frame()?.grow, 1)
        run(&model, for: 1)
        // Live bars follow the voice without the wobble.
        let values = model.frame()?.bars?.values ?? []
        XCTAssertEqual(values[0] / Model.Layout.barOffsets[0], values[1] / Model.Layout.barOffsets[1], accuracy: 1e-9)
        model.setState(.polishing)
        run(&model, for: 0.5, voiced: false)
        XCTAssertEqual(model.frame()?.bars?.values, values)
        XCTAssertEqual(model.frame()?.bars?.dim, 1)
        model.setState(.copied, label: label(.key, "⌘V", width: 20))
        run(&model, for: 1, voiced: false)
        XCTAssertEqual(model.frame()?.icons?.a.yaw, 0)
        model.setState(.waiting)
        run(&model, for: 1.3, voiced: false)
        let spin = model.frame()?.icons?.spin
        run(&model, for: 0.2, voiced: false)
        XCTAssertNotEqual(model.frame()?.icons?.spin, spin, "The waiting ring still turns")
    }

    func testReduceMotionChangeOfIconIsACutAtTheHalfwayPoint() {
        var model = listening(reduceMotion: true)
        model.setState(.copied, label: label(.key, "⌘V", width: 20))
        run(&model, for: 1.5, voiced: false)
        model.setState(.pasted)
        run(&model, for: 1, voiced: false) { frame, _ in
            if let mix = frame?.icons?.mix { XCTAssertTrue(mix == 0 || mix == 1) }
            if let yaw = frame?.icons?.a.yaw { XCTAssertEqual(yaw, 0) }
        }
    }
}

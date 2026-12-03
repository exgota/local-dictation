import DictationCore
import Foundation

/// A shader fold at the stopped moon's radius, level and phase. Release sends the folded shape up as smoke.
public struct MoonPark: Sendable {
    public struct Frame: Sendable {
        public let bitmap: MoonBitmap
        public let opacity: Double
        public let shader: MoonFrame
    }

    public struct Presentation: Sendable {
        public let drawing: MoonCanvasView.Drawing
        fileprivate let shaderPixels: Int
        public let opacity: Double
        public let shader: MoonFrame

        @MainActor public func capture() throws -> Frame {
            Frame(bitmap: try drawing.capture(at: shaderPixels), opacity: opacity, shader: shader)
        }
    }

    @MainActor private final class DepartureCapture {
        var shader: MoonFrame?
        var usesBitmap = false
        var smoke: MoonSmoke?
    }

    private let departureCapture: DepartureCapture
    private let source: MoonBitmap
    private let sourceOpacity: Double
    private let shader: MoonFrame
    private let interruptedSource: MoonParkSource?

    @MainActor public init(source: MoonBitmap, shader: MoonFrame, opacity: Double = 1) throws {
        departureCapture = DepartureCapture()
        self.source = source
        let alteredShape = shader.warning > 0 || shader.loading > 0 || shader.formation < 1 || shader.park > 0
        let captured = try opacity > 0 && (alteredShape || MoonRenderer.shared.get().render(shader, pixels: source.width).bytes != source.bytes)
        interruptedSource = captured ? MoonParkSource(bitmap: source) : nil
        var initial = shader
        initial.park = 0
        initial.parkSourceWeight = 0
        initial.warning = 0
        initial.loading = 0
        initial.formation = 1
        self.shader = initial
        sourceOpacity = min(1, max(0, opacity))
    }

    @MainActor public func render(age: Double, reason: DictationMiss, departureAge: Double? = nil,
                                  reduceMotion: Bool = false) throws -> Frame {
        try presentation(age: age, reason: reason, departureAge: departureAge, reduceMotion: reduceMotion).capture()
    }

    @MainActor public func presentation(age: Double, reason: DictationMiss, departureAge: Double? = nil,
                                        reduceMotion: Bool = false) throws -> Presentation {
        if reason == .secureField {
            let progress = Self.smoothstep((age - (departureAge ?? 0)) / 0.25)
            let departure = departureAge.map { 1 - Self.smoothstep($0 / 0.12) } ?? 1
            return Presentation(drawing: .bitmap(source), shaderPixels: source.width, opacity: sourceOpacity * (1 - progress) * departure, shader: shader)
        }
        // Departure freezes the fold where it was; the shape on screen then rises away as smoke.
        let departureAt = departureAge.map { max(0, age - $0) }
        let entryAge = departureAt ?? age
        var animation = MoonAnimation()
        animation.showPark(at: 0, weight: Double(shader.park))
        animation.advance(to: entryAge)
        var frame = shader
        frame.park = reason.showsCopyMark ? Float(animation.park) : 0
        frame.reduceMotion = reduceMotion
        if interruptedSource != nil {
            frame.parkSourceWeight = Float(1 - animation.park)
        }
        let opacity = reason.showsCopyMark
            ? sourceOpacity + (1 - sourceOpacity) * Self.smoothstep(entryAge / MoonAnimation.parkEntryDuration)
            : sourceOpacity + (1 - sourceOpacity) * Self.smoothstep(entryAge / 0.25)
        let usesBitmap = entryAge <= 0 || !reason.showsCopyMark
        let drawing: MoonCanvasView.Drawing = usesBitmap ? .bitmap(source) : .park(frame, interruptedSource, pixels: source.width)
        if let departureAge {
            // A release freezes one shape. Deterministic diagnostics can also request a different release instant.
            let smoke: MoonSmoke
            if let captured = departureCapture.smoke, departureCapture.shader == frame,
               departureCapture.usesBitmap == usesBitmap {
                smoke = captured
            } else {
                smoke = MoonSmoke(bitmap: try drawing.capture(at: source.width))
                departureCapture.smoke = smoke
                departureCapture.shader = frame
                departureCapture.usesBitmap = usesBitmap
            }
            return Presentation(drawing: .smoke(smoke, fraction: departureAge / MoonAnimation.smokeDuration), shaderPixels: source.width,
                                opacity: opacity * MoonAnimation.smokeOpacity(after: departureAge), shader: frame)
        }
        return Presentation(drawing: drawing, shaderPixels: source.width, opacity: opacity, shader: frame)
    }

    private static func smoothstep(_ fraction: Double) -> Double {
        let progress = min(1, max(0, fraction))
        return progress * progress * (3 - 2 * progress)
    }
}

import AppKit
import Metal
import QuartzCore
import XCTest
@testable import MoonRendering

final class MoonRenderingTests: XCTestCase {
    @MainActor func testCorruptPackagedLibraryFallsBackToBundledShader() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".metallib")
        try Data("invalid Metal library".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try device.makeLibrary(URL: url))
        let library = try MoonRenderer.loadLibrary(device: device, packagedURL: url, capturesTone: false)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = try XCTUnwrap(library.makeFunction(name: "moonVertex"))
        pipeline.fragmentFunction = try XCTUnwrap(library.makeFunction(name: "moonFragment"))
        pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm
        XCTAssertNoThrow(try device.makeRenderPipelineState(descriptor: pipeline))
    }

    @MainActor func testHiddenCanvasHasNoDisplayTimerOrDraws() {
        let view = MoonCanvasView(frame: NSRect(x: 0, y: 0, width: 56, height: 56))
        view.drawing = { _ in XCTFail("A detached canvas must never request a frame"); return nil }
        view.setActive(true)
        view.redraw()
        XCTAssertFalse(view.timerIsRunning)
        XCTAssertEqual(view.renderedFrames, 0)
        view.setActive(false)
        XCTAssertFalse(view.timerIsRunning)
    }

    @MainActor func testRendererProducesBinaryHalfPointDots() throws {
        let bitmap = try MoonRenderer().render(MoonFrame(), pixels: 112)
        let alpha = stride(from: 3, to: bitmap.bytes.count, by: 4).map { bitmap.bytes[$0] }
        XCTAssertTrue(alpha.allSatisfy { $0 == 0 || $0 == 255 })
        XCTAssertGreaterThan(alpha.filter { $0 == 255 }.count, 300)
        XCTAssertLessThan(alpha.filter { $0 == 255 }.count, 2000)
    }

    @MainActor func testFirstDrawablePresentsFromADetachedCanvasAndFollowsItsBounds() throws {
        let view = MoonCanvasView(frame: NSRect(x: 0, y: 0, width: 56, height: 56))
        var frame = MoonFrame()
        frame.level = 0.61
        let renderer = try MoonRenderer.shared.get()
        let expected = try renderer.render(frame, pixels: 112)
        let beforeSubmission = renderer.submittedFrames
        XCTAssertNil(view.layer?.sublayers?.first { $0 is CAMetalLayer })
        func submit() {
            let before = view.renderedFrames
            view.requestFrame { .shader(frame) }
            let deadline = Date(timeIntervalSinceNow: 2)
            while view.renderedFrames == before, Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            }
            XCTAssertEqual(view.renderedFrames, before + 1)
        }
        submit()
        let metal = try XCTUnwrap(view.layer?.sublayers?.compactMap { $0 as? CAMetalLayer }.first)
        XCTAssertEqual(renderer.submittedFrames, beforeSubmission + 1)
        XCTAssertEqual(view.currentBitmap?.bytes, expected.bytes)
        XCTAssertEqual(view.currentBitmap?.bytes, expected.bytes)
        XCTAssertEqual(renderer.submittedFrames, beforeSubmission + 2, "Repeated access must reuse the transition capture")
        XCTAssertEqual(metal.frame, view.layer?.bounds)
        XCTAssertEqual(metal.drawableSize, CGSize(width: 112, height: 112))
        XCTAssertFalse(metal.isOpaque)
        XCTAssertEqual(metal.colorspace?.name, CGColorSpace.sRGB)
        view.setFrameSize(NSSize(width: 40, height: 40))
        submit()
        XCTAssertEqual(metal.frame, view.layer?.bounds)
        XCTAssertEqual(metal.drawableSize, CGSize(width: 80, height: 80))
        XCTAssertEqual(view.currentBitmap?.width, 80)
        XCTAssertFalse(view.timerIsRunning)
    }

    @MainActor func testParkReleaseCapturesTheFoldOnce() throws {
        let renderer = try MoonRenderer.shared.get()
        let frame = MoonFrame()
        let park = try MoonPark(source: renderer.render(frame, pixels: 112), shader: frame)
        let beforeDeparture = renderer.submittedFrames
        for interval in 0...26 {
            let elapsed = Double(interval) / 60
            let presentation = try park.presentation(age: 0.25 + elapsed, reason: .focusMoved, departureAge: elapsed)
            guard case .smoke = presentation.drawing else { return XCTFail("Expected the frozen fold to disperse") }
        }
        XCTAssertEqual(renderer.submittedFrames, beforeDeparture + 1)
    }

    @MainActor func testDisplayPipelineMatchesRGBAIncludingSmokeAndInterruptedPark() throws {
        let renderer = try MoonRenderer.shared.get()
        var frame = MoonFrame()
        frame.time = 1.7
        frame.level = 0.68
        let moon = try renderer.render(frame, pixels: 112)
        let smoke = MoonSmoke(bitmap: moon)
        let interrupted = smoke.render(fraction: 0.53)
        let source = MoonParkSource(bitmap: interrupted)
        frame.park = 0.35
        frame.parkSourceWeight = 0.65
        let queue = try XCTUnwrap(renderer.device.makeCommandQueue())
        for drawing in [MoonCanvasView.Drawing.shader(frame), .bitmap(interrupted),
                        .park(frame, source, pixels: 112), .smoke(smoke, fraction: 0.53), .smoke(smoke, fraction: 1)] {
            let expected = try drawing.capture(at: 112)
            for pixels in [112, 56] {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                    width: pixels, height: pixels, mipmapped: false)
                descriptor.storageMode = .shared
                descriptor.usage = .renderTarget
                let texture = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
                let command = try XCTUnwrap(queue.makeCommandBuffer())
                try renderer.encodeDisplay(drawing, into: texture, command: command)
                command.commit()
                command.waitUntilCompleted()
                XCTAssertEqual(command.status, .completed)
                var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
                texture.getBytes(&bytes, bytesPerRow: pixels * 4,
                    from: MTLRegionMake2D(0, 0, pixels, pixels), mipmapLevel: 0)
                for index in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(index, index + 2) }
                if pixels == 112 {
                    XCTAssertTrue(bytes == expected.bytes, "BGRA display differs from the RGBA capture")
                } else if case .shader(let shader) = drawing {
                    XCTAssertTrue(bytes == (try renderer.render(shader, pixels: pixels)).bytes)
                } else {
                    // A 1x drawable samples the centers of the pixels of a frozen 2x source.
                    var scaled: [UInt8] = []
                    for row in 0..<pixels {
                        for column in 0..<pixels {
                            let offset = ((row * 2 + 1) * 112 + column * 2 + 1) * 4
                            scaled.append(contentsOf: expected.bytes[offset..<offset + 4])
                        }
                    }
                    XCTAssertTrue(bytes == scaled, "Frozen pixel grid changed between display scales")
                }
            }
        }
    }

    func testSmokeKeepsStartingCoordinatesAndExpires() {
        var bytes = [UInt8](repeating: 0, count: 112 * 112 * 4)
        for column in 45..<65 { bytes[(56 * 112 + column) * 4 + 3] = 255 }
        let source = MoonBitmap(width: 112, height: 112, bytes: bytes)
        let smoke = MoonSmoke(bitmap: source)
        let initial = smoke.render(fraction: 0)
        for offset in stride(from: 3, to: bytes.count, by: 4) {
            XCTAssertEqual(initial.bytes[offset], bytes[offset])
        }
        XCTAssertTrue(smoke.render(fraction: 1).bytes.allSatisfy { $0 == 0 })
    }
}

final class MoonSetupMotionTests: XCTestCase {
    @MainActor func testSetupFloatIsEnabledByDefaultAndReduceMotionRemovesIt() throws {
        let renderer = try MoonRenderer()
        for shape: Float in [0, 1, 2] {
            var frame = MoonFrame()
            frame.mode = 2
            frame.previousShape = shape
            frame.nextShape = shape
            frame.transition = 1
            frame.download = 0.52
            frame.time = 1.5
            let floating = try renderer.render(frame, pixels: 240)
            frame.reduceMotion = true
            XCTAssertNotEqual(try renderer.render(frame, pixels: 240).bytes, floating.bytes)
        }
    }

    /// The microphone and the fn key rock about facing front. A full turn would show each edge on, as a slab.
    @MainActor func testSetupObjectsNeverTurnEdgeOn() throws {
        let renderer = try MoonRenderer(capturesTone: true)
        let pixels = 240
        func tones(_ shape: Float, time: Float) throws -> [Int] {
            var frame = MoonFrame()
            frame.mode = 2
            frame.previousShape = shape
            frame.nextShape = shape
            frame.transition = 1
            frame.time = time
            let bitmap = try renderer.render(frame, pixels: pixels)
            // One typed statement per channel: Swift 6.3 cannot type-check the combined expression in reasonable time.
            return stride(from: 0, to: bitmap.bytes.count, by: 4).map { (offset: Int) -> Int in
                let lowByte = Int(bitmap.bytes[offset])
                let middleByte = Int(bitmap.bytes[offset + 1])
                let highByte = Int(bitmap.bytes[offset + 2])
                return lowByte | middleByte << 8 | highByte << 16
            }
        }
        let times = (0..<24).map { Float($0) * 0.5 }
        // Only the key's legend is drawn at full tone.
        let legend = try times.map { time in try tones(2, time: time).filter { $0 == 0xFF_FFFF }.count }
        XCTAssertGreaterThan(try XCTUnwrap(legend.min()), try XCTUnwrap(legend.max()) * 6 / 10)
        // The silhouette's width above the shadow.
        let widths = try times.map { time -> Int in
            let columns = try tones(1, time: time).prefix(pixels * pixels * 3 / 4).enumerated()
                .filter { $0.element > 0 }.map { $0.offset % pixels }
            return try XCTUnwrap(columns.max()) - XCTUnwrap(columns.min())
        }
        XCTAssertGreaterThan(try XCTUnwrap(widths.min()), try XCTUnwrap(widths.max()) * 3 / 4)
    }

    @MainActor func testVoiceLevelStillChangesTheFormingMoon() throws {
        let renderer = try MoonRenderer()
        var frame = MoonFrame()
        frame.formation = 0.86
        let quiet = try renderer.render(frame, pixels: 112)
        frame.level = 0.9
        let speaking = try renderer.render(frame, pixels: 112)
        XCTAssertNotEqual(quiet.bytes, speaking.bytes)
    }
}

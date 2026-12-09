import DictationCore
import Metal
import XCTest
@testable import MoonRendering

final class IndicatorIconRendererTests: XCTestCase {
    typealias Frame = RecordingIndicatorModel.Frame

    private func icons(_ icon: RecordingIndicatorModel.Icon, size: Double = 1.3, presence: Double = 1, spin: Double = 0) -> Frame.Icons {
        let layer = Frame.IconLayer(icon: icon, x: 0, yaw: 0, size: size)
        return Frame.Icons(a: layer, b: layer, mix: 0, presence: presence, spin: spin)
    }

    private func litDots(_ bitmap: MoonBitmap) -> Int { stride(from: 3, to: bitmap.bytes.count, by: 4).filter { bitmap.bytes[$0] == 255 }.count }

    @MainActor func testEveryIconDrawsBinaryInkDotsAtBothScales() throws {
        let renderer = try IndicatorIconRenderer()
        for icon in RecordingIndicatorModel.Icon.allCases {
            for scale in [1.0, 2.0] {
                let side = Int(50 * scale)
                let bitmap = try renderer.render(icons(icon), width: side, height: side, scale: scale)
                let alpha = stride(from: 3, to: bitmap.bytes.count, by: 4).map { bitmap.bytes[$0] }
                XCTAssertTrue(alpha.allSatisfy { $0 == 0 || $0 == 255 }, "\(icon) at \(scale)x")
                // Every icon fills a fair share of its 22 pt box without spilling over the circle.
                let lit = litDots(bitmap)
                XCTAssertGreaterThan(lit, Int(30 * scale * scale), "\(icon) at \(scale)x")
                XCTAssertLessThan(lit, side * side / 2, "\(icon) at \(scale)x")
                for offset in stride(from: 0, to: bitmap.bytes.count, by: 4) where bitmap.bytes[offset + 3] == 255 {
                    XCTAssertEqual(Array(bitmap.bytes[offset..<offset + 3]), [242, 240, 234])
                    break
                }
            }
        }
    }

    @MainActor func testPresenceRevealsDotsOneByOne() throws {
        let renderer = try IndicatorIconRenderer()
        let none = try renderer.render(icons(.clipboard, presence: 0), width: 100, height: 100, scale: 2)
        XCTAssertEqual(litDots(none), 0)
        let half = litDots(try renderer.render(icons(.clipboard, presence: 0.5), width: 100, height: 100, scale: 2))
        let full = litDots(try renderer.render(icons(.clipboard, presence: 1), width: 100, height: 100, scale: 2))
        XCTAssertEqual(Double(half) / Double(full), 0.5, accuracy: 0.1)
    }

    @MainActor func testUnchangedRequestDoesNotDrawAgain() throws {
        let renderer = try IndicatorIconRenderer()
        _ = try renderer.render(icons(.check), width: 100, height: 100, scale: 2)
        let drawn = renderer.renderedRegions
        _ = try renderer.render(icons(.check), width: 100, height: 100, scale: 2)
        XCTAssertEqual(renderer.renderedRegions, drawn)
        _ = try renderer.render(icons(.progressRing, spin: 0.25), width: 100, height: 100, scale: 2)
        XCTAssertEqual(renderer.renderedRegions, drawn + 1)
    }

    @MainActor func testCorruptPackagedLibraryFallsBackToBundledShader() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".metallib")
        try Data("invalid Metal library".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let library = try IndicatorIconRenderer.loadLibrary(device: device, packagedURL: url)
        XCTAssertNotNil(library.makeFunction(name: "indicatorIconFragment"))
    }
}

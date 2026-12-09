import CoreGraphics
import DictationCore
import Foundation
import Metal
import os

/// Draws the recording indicator's dithered icons (build specification, section 6 and Appendix A) into a transparent
/// region the size of the capsule, at device pixels. It is a separate object set from setup's moon renderer.
@MainActor public final class IndicatorIconRenderer {
    public static let shared: Result<IndicatorIconRenderer, Error> = Result { try IndicatorIconRenderer() }
    /// Setup's off-white, #F2F0EA.
    public static let ink = SIMD3<Float>(242, 240, 234) / 255
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var target: MTLTexture?
    private var cached: (key: [Float], image: MoonBitmap)?
    public private(set) var renderedRegions = 0

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw MoonRenderingError.unavailable
        }
        self.device = device
        self.queue = queue
        let library = try Self.loadLibrary(device: device,
                                           packagedURL: Bundle.main.url(forResource: "IndicatorIcons", withExtension: "metallib"))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "indicatorIconVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "indicatorIconFragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func loadLibrary(device: MTLDevice, packagedURL: URL?) throws -> MTLLibrary {
        if let packagedURL {
            do {
                return try device.makeLibrary(URL: packagedURL)
            } catch {
                Logger(subsystem: "com.exgota.LocalDictation", category: "MoonRendering")
                    .notice("IndicatorIcons.metallib could not be loaded. Compiling the bundled source. \(error.localizedDescription)")
            }
        }
        let source = try String(contentsOf: MoonRenderer.resource("IndicatorIcons", extension: "metal"), encoding: .utf8)
        let options = MTLCompileOptions()
        options.mathMode = .safe
        options.mathFloatingPointFunctions = .precise
        return try device.makeLibrary(source: source, options: options)
    }

    /// Renders the icons for a region of `width` × `height` device pixels whose centre is the capsule's centre.
    /// Rows run from the top. An unchanged request returns the previous region without drawing.
    public func render(_ icons: RecordingIndicatorModel.Frame.Icons, width: Int, height: Int, scale: Double) throws -> MoonBitmap {
        let key = Self.uniforms(icons, width: width, height: height, scale: scale)
        if let cached, cached.key == key { return cached.image }
        if target?.width != width || target?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height,
                                                                      mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = [.renderTarget]
            target = device.makeTexture(descriptor: descriptor)
        }
        guard let target, let command = queue.makeCommandBuffer() else { throw MoonRenderingError.unavailable }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw MoonRenderingError.unavailable }
        encoder.setRenderPipelineState(pipeline)
        key.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            throw MoonRenderingError.commandFailed(command.error?.localizedDescription ?? "Metal command failed")
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let image = MoonBitmap(width: width, height: height, bytes: bytes)
        cached = (key, image)
        renderedRegions += 1
        return image
    }

    /// The shader's uniform block, laid out as `IndicatorIconUniforms` in IndicatorIcons.metal.
    static func uniforms(_ icons: RecordingIndicatorModel.Frame.Icons, width: Int, height: Int, scale: Double) -> [Float] {
        var values = [Float](repeating: 0, count: 24)
        values[0] = Float(width)
        values[1] = Float(height)
        values[2] = Float(scale)
        values[3] = scale == 1 ? 0.5 : 0
        values[4] = Float(bitPattern: UInt32(bitPattern: icons.a.icon.rawValue))
        values[5] = Float(bitPattern: UInt32(bitPattern: icons.b.icon.rawValue))
        values[6] = Float(icons.a.x)
        values[8] = Float(icons.b.x)
        values[10] = Float(icons.a.yaw)
        values[11] = Float(icons.b.yaw)
        values[12] = Float(icons.a.size)
        values[13] = Float(icons.b.size)
        values[14] = Float(icons.mix)
        values[15] = Float(icons.presence)
        values[16] = Float(icons.spin)
        values[20] = ink.x
        values[21] = ink.y
        values[22] = ink.z
        values[23] = 1
        return values
    }
}

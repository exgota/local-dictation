import AppKit
import Metal
import QuartzCore

// Geometry and hierarchy belong to the main actor. Only nextDrawable runs on the acquisition queue.
private struct MoonDrawableSource: @unchecked Sendable {
    let layer = CAMetalLayer()

    @MainActor func acquireDrawable() async -> CAMetalDrawable? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInteractive).async {
                continuation.resume(returning: layer.nextDrawable())
            }
        }
    }
}

/// A transparent native canvas. The display timer exists only while its window is visible and unoccluded.
@MainActor public final class MoonCanvasView: NSView {
    public enum Drawing: Sendable {
        case shader(MoonFrame)
        case park(MoonFrame, MoonParkSource?, pixels: Int)
        case bitmap(MoonBitmap)
        case smoke(MoonSmoke, fraction: Double)

        var fixedRenderPixels: Int? {
            switch self {
            case .shader, .bitmap: nil
            case let .park(_, _, pixels): pixels
            case let .smoke(smoke, _): smoke.pixels
            }
        }

        @MainActor func capture(at pixels: Int) throws -> MoonBitmap {
            switch self {
            case .shader(let frame): try MoonRenderer.shared.get().render(frame, pixels: pixels)
            case let .park(frame, source, size): try MoonRenderer.shared.get().render(frame, pixels: size, parkSource: source)
            case .bitmap(let bitmap): bitmap
            case let .smoke(smoke, fraction): smoke.render(fraction: fraction)
            }
        }
    }

    public var drawing: ((TimeInterval) -> Drawing?)?
    public private(set) var isPreparingFrame = false
    /// Stop and Park request the last submitted frame once. The display timer never reads it back.
    public var currentBitmap: MoonBitmap? {
        if let capturedBitmap { return capturedBitmap }
        guard let displayed else { return nil }
        capturedBitmap = try? displayed.drawing.capture(at: displayed.pixels)
        return capturedBitmap
    }
    public private(set) var currentShader: MoonFrame?
    public private(set) var renderedFrames = 0
    public private(set) var timerIsRunning = false
    private var requested = false
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private var drawableSource: MoonDrawableSource?
    private var acquiringDrawable = false
    private var displayed: (drawing: Drawing, pixels: Int)?
    private var capturedBitmap: MoonBitmap?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.minificationFilter = .nearest
        layer?.magnificationFilter = .nearest
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.updateScheduling() } }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    isolated deinit {
        timer?.invalidate()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateScheduling() }
    public override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); redraw() }
    public override func viewDidHide() { super.viewDidHide(); updateScheduling() }
    public override func viewDidUnhide() { super.viewDidUnhide(); updateScheduling() }

    public override func layout() {
        super.layout()
        if let drawableSource { updateGeometry(drawableSource.layer) }
    }

    public func setActive(_ active: Bool) {
        requested = active
        updateScheduling()
    }

    private var drawingIsAllowed: Bool {
        requested && !isHiddenOrHasHiddenAncestor && window?.isVisible == true
            && window?.occlusionState.contains(.visible) == true
    }

    private var backingScale: CGFloat { max(1, window?.backingScaleFactor ?? 2) }
    private var canvasPixels: Int { max(1, Int((bounds.width * backingScale).rounded())) }

    private func updateScheduling() {
        if drawingIsAllowed {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.redraw() }
            }
            self.timer = timer
            timerIsRunning = true
            RunLoop.main.add(timer, forMode: .common)
            redraw()
        } else {
            timer?.invalidate()
            timer = nil
            timerIsRunning = false
        }
    }

    public func redraw() {
        guard drawingIsAllowed else { updateScheduling(); return }
        requestFrame { [weak self] in
            guard let self, drawingIsAllowed else { return nil }
            return drawing?(ProcessInfo.processInfo.systemUptime)
        }
    }

    /// A hidden window must have real layer contents before AppKit orders it front.
    @discardableResult public func prepareFrame() -> Bool {
        isPreparingFrame = true
        defer { isPreparingFrame = false }
        guard let drawing = drawing?(ProcessInfo.processInfo.systemUptime) else { return false }
        do {
            let bitmap = try drawing.capture(at: canvasPixels)
            let image = try bitmap.image()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            drawableSource?.layer.removeFromSuperlayer()
            drawableSource = nil
            layer?.contentsScale = CGFloat(bitmap.width) / max(1, bounds.width)
            layer?.contents = image
            CATransaction.commit()
            record(drawing, pixels: bitmap.width, bitmap: bitmap)
            return true
        } catch {
            stopAfterError()
            return false
        }
    }

    private func updateGeometry(_ metal: CAMetalLayer) {
        let size = CGSize(width: canvasPixels, height: canvasPixels)
        guard let layer, metal.frame != layer.bounds || metal.contentsScale != backingScale || metal.drawableSize != size else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.frame = layer.bounds
        metal.contentsScale = backingScale
        metal.drawableSize = size
        CATransaction.commit()
    }

    /// nextDrawable can wait up to a second. Keep at most one acquisition in flight per canvas, off the UI thread.
    /// Sample the animation after acquisition so a slow drawable cannot consume the first visible Park frame.
    func requestFrame(didSubmit: (@MainActor () -> Void)? = nil, _ draw: @escaping @MainActor () -> Drawing?) {
        guard !acquiringDrawable else { return }
        guard let renderer = try? MoonRenderer.shared.get() else { stopAfterError(); return }
        let source = drawableSource ?? MoonDrawableSource()
        let metal = source.layer
        if drawableSource == nil {
            metal.device = renderer.device
            metal.pixelFormat = .bgra8Unorm
            metal.isOpaque = false
            metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            metal.magnificationFilter = .nearest
            metal.minificationFilter = .nearest
            drawableSource = source
        }
        updateGeometry(metal)
        acquiringDrawable = true
        Task { [weak self] in
            let drawable = await source.acquireDrawable()
            guard let self else { return }
            acquiringDrawable = false
            guard metal === drawableSource?.layer, let drawable, drawable.texture.width == canvasPixels,
                  let drawing = draw(), metal === drawableSource?.layer else { return }
            do {
                try renderer.present(drawing, on: drawable) { [weak self] in
                    guard let self, drawableSource?.layer === source.layer else { return }
                    stopAfterError()
                }
                if metal.superlayer == nil {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    layer?.contents = nil
                    layer?.addSublayer(metal)
                    CATransaction.commit()
                }
                record(drawing, pixels: drawable.texture.width)
                didSubmit?()
            } catch {
                stopAfterError()
            }
        }
    }

    private func record(_ drawing: Drawing, pixels: Int, bitmap: MoonBitmap? = nil) {
        displayed = (drawing, pixels)
        capturedBitmap = bitmap
        switch drawing {
        case .shader(let frame), .park(let frame, _, _): currentShader = frame
        default: break
        }
        renderedFrames += 1
    }

    private func stopAfterError() {
        setActive(false)
        setAccessibilityLabel("Visual indicator unavailable")
    }
}

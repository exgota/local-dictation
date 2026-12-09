#if DEBUG || MOON_DIAGNOSTICS
import AppKit
import DictationCore
import MoonRendering
import UniformTypeIdentifiers

/// Deterministic samples of the production Metal drawing and the recording indicator. No application services are
/// constructed.
@MainActor enum MotionDiagnostics {
    /// The transitions of the build specification's verify list, as the dictation drives them. Times are seconds from
    /// the first action. The second action is the transition under test, except for `appear`.
    enum IndicatorAction {
        case listen, instruct, stop, cancel, work(HeadsUpDisplayController.Work), silence, resume, stopThenMiss(DictationMiss)
        case paste, hide
    }

    static let indicatorSequences: [(name: String, steps: [(time: Double, action: IndicatorAction)])] = [
        ("appear", [(0, .listen)]),
        ("stopped", [(0, .listen), (1, .stop)]),
        ("cancelled", [(0, .listen), (1, .cancel)]),
        ("polishing", [(0, .listen), (1, .work(.polishing)), (2.5, .hide)]),
        ("waiting", [(0, .listen), (1, .work(.waitingForModel)), (3.2, .hide)]),
        ("editing", [(0, .instruct), (1, .work(.editing)), (2.5, .hide)]),
        ("microphone_silent", [(0, .listen), (1, .silence), (2.2, .resume), (3.2, .stop)]),
        ("copied", [(0, .listen), (1, .stopThenMiss(.focusMoved))]),
        ("clipboard_newer", [(0, .listen), (1, .stopThenMiss(.clipboardChanged))]),
        ("password_refused", [(0, .listen), (1, .stopThenMiss(.secureField))]),
        ("delivery_timed_out", [(0, .listen), (1, .stopThenMiss(.deliveryTimedOut))]),
        ("transcription_timed_out", [(0, .listen), (1, .stopThenMiss(.transcriptionTimedOut))]),
        ("pasted", [(0, .listen), (1, .stopThenMiss(.focusMoved)), (2.4, .paste)]),
        ("copied_to_recording", [(0, .listen), (1, .stopThenMiss(.focusMoved)), (2.4, .listen), (3.4, .stop)]),
        ("pasted_to_recording", [(0, .listen), (1, .stopThenMiss(.focusMoved)), (2.4, .paste), (3.0, .listen), (4.0, .stop)]),
    ]
    /// The moments after the trigger that the acceptance check puts side by side, in milliseconds.
    static let indicatorMoments = [0, 33, 67, 100, 150, 200, 267, 333, 450, 600, 800]

    /// A deterministic voice for listening: loud enough to fill the bars, moving, gate open.
    static func syntheticLevel(_ seconds: Double) -> (level: Double, isOpen: Bool) {
        (min(1, max(0, 0.55 + 0.25 * sin(seconds * 13) + 0.1 * sin(seconds * 31))), true)
    }

    static func perform(_ action: IndicatorAction, on display: HeadsUpDisplayController, screen: NSScreen) {
        switch action {
        case .listen: display.showListening(on: screen)
        case .instruct: display.showListening(on: screen, instruction: true)
        case .stop: display.showStopped()
        case .cancel: display.showCancelled()
        case .work(let work): display.showWorking(work)
        case .silence: display.showSilentMicrophone()
        case .resume: display.resumeListening()
        case .stopThenMiss(let reason):
            display.showStopped()
            display.showPark(reason: reason, clipboardChangeCount: 1, pasteShortcut: KeyChord.defaultRepaste.displayName)
        case .paste: display.observePaste(clipboardChangeCount: 1)
        case .hide: display.hide()
        }
    }

    /// Steps the production indicator through every verify-list transition at 1/120 s, offscreen, and draws the
    /// acceptance moments at 1x and 2x with Reduce Motion off and on. Widths for every step go to timing.json.
    static func renderIndicator(directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let step = 1.0 / 120
        var timing: [[String: Any]] = []
        for sequence in indicatorSequences {
            let trigger = sequence.steps.count > 1 ? sequence.steps[1].time : 0
            let end = (sequence.steps.last?.time ?? 0) + 2.2
            for reduceMotion in [false, true] {
                for scale in [1.0, 2.0] {
                    let folder = directory.appendingPathComponent("\(sequence.name)_\(Int(scale))x\(reduceMotion ? "_reduce_motion" : "")")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let display = HeadsUpDisplayController(observesPasteEvents: false, displaysPanel: false)
                    display.reduceMotionOverride = reduceMotion
                    display.levelOverride = syntheticLevel
                    var pending = sequence.steps
                    var samples: [[String: Any]] = []
                    var moments = indicatorMoments
                    var tick = 0
                    while Double(tick) * step <= end + 1e-9 {
                        let time = Double(tick) * step
                        while let first = pending.first, first.time <= time + 1e-9 {
                            perform(first.action, on: display, screen: NSScreen.main ?? NSScreen.screens[0])
                            pending.removeFirst()
                        }
                        // The playground updates before it draws, so the first frame after an action is one step on.
                        display.advance(by: step)
                        let frame = display.model.frame()
                        samples.append(["seconds": time + step, "state": display.state.rawValue, "width": frame?.width ?? 0,
                                        "presence": frame?.presence ?? 0])
                        let sinceTrigger = (time + step - trigger) * 1000
                        if let moment = moments.first, sinceTrigger >= Double(moment) - 1e-6 {
                            moments.removeFirst()
                            let image = frame.flatMap { RecordingIndicatorDrawing.image($0, scale: scale) }
                            try writeImage(image, scale: scale, to: folder.appendingPathComponent(String(format: "moment_%03d.png", moment)))
                            // The settled listening pill on a transparent background, as the README shows it.
                            if sequence.name == "appear", scale == 2, !reduceMotion, moment == indicatorMoments.last, let image {
                                try writeImage(image, scale: scale, background: nil, to: directory.appendingPathComponent("listening.png"))
                            }
                        }
                        tick += 1
                    }
                    timing.append(["sequence": sequence.name, "scale": scale, "reduceMotion": reduceMotion, "trigger": trigger,
                                   "samples": samples])
                }
            }
        }
        try JSONSerialization.data(withJSONObject: timing, options: [.sortedKeys])
            .write(to: directory.appendingPathComponent("timing.json"))
        print("Rendered \(indicatorSequences.count) indicator sequences at 1x and 2x, Reduce Motion off and on")
    }

    /// Plays one verify-list sequence through the real panel on screen, in real time, over a plain grey backdrop, and
    /// prints when each action ran on the display clock. For screen recordings in the acceptance check.
    static func demonstrateIndicator(sequence name: String, scale: Double?, reduceMotion: Bool) throws {
        guard let sequence = indicatorSequences.first(where: { $0.name == name }) else {
            throw NSError(domain: "MotionDiagnostics", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Unknown sequence \(name). Known: \(indicatorSequences.map(\.name).joined(separator: ", "))"])
        }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let backdrop = NSWindow(contentRect: NSRect(x: (screen.visibleFrame.midX - 200).rounded(), y: screen.visibleFrame.minY,
                                                    width: 400, height: 140), styleMask: .borderless, backing: .buffered, defer: false)
        backdrop.backgroundColor = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        backdrop.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
        backdrop.ignoresMouseEvents = true
        // A timing mark in the backdrop's top-left corner: it turns white, then black, at logged times, so a recording
        // can map its own clock to the display clock without relying on when the panel first reached the screen.
        let mark = NSView(frame: NSRect(x: 0, y: 120, width: 20, height: 20))
        mark.wantsLayer = true
        mark.layer?.backgroundColor = backdrop.backgroundColor.cgColor
        backdrop.contentView?.addSubview(mark)
        backdrop.orderFrontRegardless()
        let display = HeadsUpDisplayController(observesPasteEvents: false)
        display.reduceMotionOverride = reduceMotion
        display.scaleOverride = scale
        display.levelOverride = syntheticLevel
        let end = (sequence.steps.last?.time ?? 0) + 2.5
        // Give the backdrop time to reach the screen before the first action.
        let origin = CACurrentMediaTime() + 1
        for step in sequence.steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1 + step.time) {
                perform(step.action, on: display, screen: screen)
                print(String(format: "action %@ at %.4f s", String(describing: step.action), CACurrentMediaTime() - origin))
                fflush(stdout)
            }
        }
        for (delay, color, name) in [(0.6, NSColor.white, "white"), (1 + end - 0.5, NSColor.black, "black")] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                mark.layer?.backgroundColor = color.cgColor
                print(String(format: "mark %@ at %.4f s", name, CACurrentMediaTime() - origin))
                fflush(stdout)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1 + end) {
            backdrop.orderOut(nil)
            exit(0)
        }
        print(String(format: "origin %.6f", origin))
        fflush(stdout)
        NSApp.run()
    }

    private static func writeImage(_ image: CGImage?, scale: Double, background: CGColor? = CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1),
                                    to url: URL) throws {
        let width = Int(RecordingIndicatorDrawing.canvasSize.width * scale), height = Int(RecordingIndicatorDrawing.canvasSize.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw MoonRenderingError.imageCreation }
        if let background {
            context.setFillColor(background)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        if let image { context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)) }
        guard let composed = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw MoonRenderingError.imageCreation }
        CGImageDestinationAddImage(destination, composed, nil)
        guard CGImageDestinationFinalize(destination) else { throw MoonRenderingError.imageCreation }
    }

    static func renderShadow(directory: URL) throws {
        let renderer = try MoonRenderer.shared.get()
        let shapes: [(String, Float)] = [("microphone", 1), ("function_key", 2), ("downloading_moon", 0)]
        for (shape, identifier) in shapes {
            let destination = directory.appendingPathComponent(shape)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for index in 0..<90 {
                var frame = MoonFrame()
                frame.mode = 2
                frame.time = Float(index) / 30
                frame.previousShape = identifier
                frame.nextShape = identifier
                frame.transition = 1
                frame.download = identifier == 0 ? 0.52 : 0
                var bitmap = try renderer.render(frame, pixels: 480)
                compositeDarkBackground(&bitmap)
                try bitmap.write(to: destination.appendingPathComponent(String(format: "frame_%03d.png", index)))
            }
        }
        try """
        240 pt setup tiles at 2x, 480 x 480 pixels, dark background RGB 41/255.
        90 frames per shape, 30 fps, 3 seconds. Frame time is index / 30, from 0 through 89/30.
        Shapes: microphone, Function key, downloading moon at a fixed 52%.
        Centered radial shadow, radius 0.56, peak tone 0.16, cubic falloff.
        The shape rises 0.0372 world units over a 3-second cosine cycle; shadow radius falls to 0.47 and tone to 65%.
        Reduce Motion removes the vertical movement and holds the full-size shadow.
        These are offscreen drawing samples, not desktop interaction checks.
        """.write(to: directory.appendingPathComponent("render.txt"), atomically: true, encoding: .utf8)
        print("Rendered 270 shadow frames on \(renderer.device.name)")
    }

    /// Setup's three objects across one rocking period, at both display scales, and as Reduce Motion holds them.
    static func renderSetupObjects(directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let renderer = try MoonRenderer.shared.get()
        // Moon.metal's TURN_RATE: one period of the rocking, and one turn of the moon.
        let period = 2 * Double.pi / 1.15
        for (name, shape) in [("microphone", Float(1)), ("function_key", 2), ("downloading_moon", 0)] {
            for scale in [1, 2] {
                func write(_ frame: MoonFrame, _ suffix: String) throws {
                    var bitmap = try renderer.render(frame, pixels: 240 * scale)
                    compositeDarkBackground(&bitmap)
                    try bitmap.write(to: directory.appendingPathComponent("\(name)_\(scale)x_\(suffix).png"))
                }
                var frame = MoonFrame()
                frame.mode = 2
                frame.previousShape = shape
                frame.nextShape = shape
                frame.transition = 1
                frame.download = shape == 0 ? 0.52 : 0
                for index in 0..<8 {
                    frame.time = Float(period * Double(index) / 8)
                    try write(frame, "eighth_\(index)")
                }
                frame.reduceMotion = true
                frame.time = Float(MoonSetupAnimation.shaderTime(elapsed: 0, reduceMotion: true))
                try write(frame, "reduce_motion")
            }
        }
        try """
        240 pt setup tiles at 1x and 2x on dark background RGB 41/255. Eighths 0 through 7 sample one 5.46 s period.
        The microphone and the fn key rock 0.5 radians either side of facing front; eighths 2 and 6 are the extremes.
        The downloading moon, at a fixed 52%, turns once in the same period.
        """.write(to: directory.appendingPathComponent("render.txt"), atomically: true, encoding: .utf8)
        print("Rendered 54 setup object frames on \(renderer.device.name)")
    }

    private static func compositeDarkBackground(_ bitmap: inout MoonBitmap) {
        for offset in stride(from: 0, to: bitmap.bytes.count, by: 4) {
            let alpha = Int(bitmap.bytes[offset + 3])
            for channel in 0..<3 {
                bitmap.bytes[offset + channel] = UInt8((Int(bitmap.bytes[offset + channel]) * alpha + 41 * (255 - alpha) + 127) / 255)
            }
            bitmap.bytes[offset + 3] = 255
        }
    }
}
#endif

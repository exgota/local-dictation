import AppKit
import CoreText
import DictationCore
import MoonRendering

/// Draws one frame of the recording indicator into a bitmap: the capsule, bars, words and countdown as smooth vector
/// shapes, and the dithered icons from Metal placed unscaled on device pixels. It follows the approved playground's
/// `draw` (build specification, sections 2 to 4 and Appendix B).
@MainActor enum RecordingIndicatorDrawing {
    /// The drawing area in points. The capsule's bottom edge sits 18 pt above its bottom.
    static let canvasSize = CGSize(width: 300, height: 96)
    static let capsuleCenter = CGPoint(x: 150, y: 96 - 18 - RecordingIndicatorModel.Layout.pillHeight / 2)
    private static let ink = (red: 242.0 / 255, green: 240.0 / 255, blue: 234.0 / 255)
    private static let wordFont = NSFont.systemFont(ofSize: 13, weight: .semibold) as CTFont
    private static let keyFont = NSFont.systemFont(ofSize: 12, weight: .semibold) as CTFont

    /// A label part with its text measured in the font it is drawn in.
    static func labelPart(_ kind: RecordingIndicatorModel.Label.Part.Kind, _ text: String) -> RecordingIndicatorModel.Label.Part {
        .init(kind: kind, text: text, textWidth: line(text, font: kind == .key ? keyFont : wordFont, alpha: 1).width)
    }

    /// Renders `frame` at `scale` device pixels per point. Rows run from the top.
    static func image(_ frame: RecordingIndicatorModel.Frame, scale: Double) -> CGImage? {
        let pixelsWide = Int((canvasSize.width * scale).rounded()), pixelsHigh = Int((canvasSize.height * scale).rounded())
        guard let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(frame, scale: scale, in: context, pixelsHigh: Double(pixelsHigh))
        return context.makeImage()
    }

    private static func draw(_ frame: RecordingIndicatorModel.Frame, scale s: Double, in g: CGContext, pixelsHigh: Double) {
        let cx = capsuleCenter.x, cy = capsuleCenter.y, w = frame.width, h = RecordingIndicatorModel.Layout.pillHeight
        func snap(_ value: Double) -> Double { (value * s).rounded() / s }
        g.setShouldSmoothFonts(false)
        g.interpolationQuality = .none
        // Points, y down, scaled about the capsule's centre while arriving and leaving.
        g.translateBy(x: 0, y: pixelsHigh)
        g.scaleBy(x: s, y: -s)
        g.translateBy(x: cx * (1 - frame.grow), y: cy * (1 - frame.grow))
        g.scaleBy(x: frame.grow, y: frame.grow)
        drawChassis(g, s: s, cx: cx, cy: cy, w: w, h: h, alpha: frame.presence)
        g.saveGState()
        g.addPath(capsulePath(x: snap(cx - w / 2), y: snap(cy - h / 2), width: snap(w), height: snap(h), radius: h / 2))
        g.clip()
        if let bars = frame.bars { drawBars(g, s: s, cx: cx, cy: cy, bars: bars) }
        if let icons = frame.icons, let renderer = try? IndicatorIconRenderer.shared.get() {
            // The dither is drawn unscaled, so its grid stays on device pixels.
            let regionWidth = 2 * Int((w * s / 2).rounded()), regionHeight = 2 * Int((h * s / 2).rounded())
            if let bitmap = try? renderer.render(icons, width: regionWidth, height: regionHeight, scale: s), let image = try? bitmap.image() {
                let left = (cx * s - Double(regionWidth) / 2).rounded(), top = (cy * s - Double(regionHeight) / 2).rounded()
                g.saveGState()
                g.concatenate(g.ctm.inverted())
                g.draw(image, in: CGRect(x: left, y: pixelsHigh - top - Double(regionHeight), width: Double(regionWidth),
                                         height: Double(regionHeight)))
                g.restoreGState()
            }
        }
        for placed in frame.labels { drawLabel(g, placed.label, x: cx + placed.x, cy: cy, s: s, alpha: placed.alpha) }
        if let countdown = frame.countdown {
            let inset = h / 2, x = snap(cx - w / 2 + inset), full = snap(w - 2 * inset), y = cy + h / 2 - 5
            g.setFillColor(inkColor(0.14 * frame.presence * countdown.shown))
            g.fill(CGRect(x: x, y: y, width: full, height: 1 / s))
            g.setFillColor(inkColor((countdown.hovered ? 0.9 : 0.5) * frame.presence * countdown.shown))
            g.fill(CGRect(x: x, y: y, width: (full * countdown.remaining * s).rounded() / s, height: 1 / s))
        }
        g.restoreGState()
    }

    /// 1.0's capsule in the setup window's colour: flat #1E1E1E at 94 % and a one device pixel inner line of white at 8 %.
    private static func drawChassis(_ g: CGContext, s: Double, cx: Double, cy: Double, w: Double, h: Double, alpha: Double) {
        guard alpha > 0.001 else { return }
        func snap(_ value: Double) -> Double { (value * s).rounded() / s }
        let x = snap(cx - w / 2), y = snap(cy - h / 2), width = snap(w), height = snap(h), radius = h / 2
        g.saveGState()
        g.setAlpha(alpha)
        // Shadow parameters are in device pixels and y up, as the playground's canvas shadow ignores its transform.
        g.setShadow(offset: CGSize(width: 0, height: -3 * s), blur: 14 * s, color: CGColor(gray: 0, alpha: 0.3))
        g.addPath(capsulePath(x: x, y: y, width: width, height: height, radius: radius))
        g.setFillColor(CGColor(srgbRed: 30.0 / 255, green: 30.0 / 255, blue: 30.0 / 255, alpha: 0.94))
        g.fillPath()
        g.setShadow(offset: .zero, blur: 0, color: nil)
        g.addPath(capsulePath(x: x + 0.5 / s, y: y + 0.5 / s, width: width - 1 / s, height: height - 1 / s, radius: radius - 0.5 / s))
        g.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08))
        g.setLineWidth(1 / s)
        g.strokePath()
        g.restoreGState()
    }

    private static func capsulePath(x: Double, y: Double, width: Double, height: Double, radius: Double) -> CGPath {
        let corner = max(0, min(radius, width / 2, height / 2))
        return CGPath(roundedRect: CGRect(x: x, y: y, width: max(0, width), height: max(0, height)),
                      cornerWidth: corner, cornerHeight: corner, transform: nil)
    }

    private static func drawBars(_ g: CGContext, s: Double, cx: Double, cy: Double, bars: RecordingIndicatorModel.Frame.Bars) {
        guard bars.alpha > 0.004 else { return }
        typealias Layout = RecordingIndicatorModel.Layout
        func snap(_ value: Double) -> Double { (value * s).rounded() / s }
        for index in 0..<Layout.barCount {
            let visibility = bars.visibility[index]
            guard visibility > 0.002 else { continue }
            let height = (Layout.barRest + (Layout.barMaximum - Layout.barRest) * bars.values[index])
                * (bars.reduceMotion ? 1 : RecordingIndicatorModel.easeOutCubic(visibility)) * (1 - bars.shrink)
            guard height >= 0.25 else { continue }
            let width = min(Layout.barWidth, height)
            let x = cx + bars.x + (Double(index) - Layout.barMiddle) * Layout.barPitch
            let tone = 1 + (0.6 - 1) * bars.dim
            let alpha = 0.95 * tone * bars.alpha * (bars.reduceMotion ? visibility : min(1, visibility * 1.6))
            g.setFillColor(inkColor(alpha))
            g.addPath(capsulePath(x: snap(x - width / 2), y: cy + bars.sink - height / 2, width: width, height: height, radius: width / 2))
            g.fillPath()
        }
    }

    private static func drawLabel(_ g: CGContext, _ label: RecordingIndicatorModel.Label, x: Double, cy: Double, s: Double, alpha: Double) {
        guard alpha > 0.004 else { return }
        func snap(_ value: Double) -> Double { (value * s).rounded() / s }
        var cursor = x
        for (index, part) in label.parts.enumerated() {
            if index > 0 { cursor += 4 }
            switch part.kind {
            case .key:
                let width = part.width
                g.setStrokeColor(inkColor(0.34 * alpha))
                g.setLineWidth(1 / s)
                g.addPath(CGPath(roundedRect: CGRect(x: snap(cursor) + 0.5 / s, y: snap(cy - 9.5) + 0.5 / s, width: snap(width) - 1 / s,
                                                     height: 19 - 1 / s), cornerWidth: 4.5, cornerHeight: 4.5, transform: nil))
                g.strokePath()
                drawText(g, part.text, font: keyFont, x: snap(cursor + 5), middle: snap(cy) + 0.5, s: s, alpha: alpha)
                cursor += width
            case .text:
                drawText(g, part.text, font: wordFont, x: snap(cursor), middle: snap(cy) + 0.5, s: s, alpha: alpha)
                cursor += part.textWidth
            }
        }
    }

    /// Text placed as a canvas places it with a middle baseline: the middle of the em square, which takes the font's
    /// ascent and descent in proportion. The baseline then snaps to a device pixel, as the playground's text lands.
    private static func drawText(_ g: CGContext, _ text: String, font: CTFont, x: Double, middle: Double, s: Double, alpha: Double) {
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font), size = CTFontGetSize(font)
        let baseline = ((middle + size * (ascent - descent) / (2 * (ascent + descent))) * s).rounded() / s
        g.saveGState()
        g.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        g.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line(text, font: font, alpha: alpha).line, g)
        g.restoreGState()
    }

    private static func line(_ text: String, font: CTFont, alpha: Double) -> (line: CTLine, width: Double) {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): inkColor(alpha),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        return (line, CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private static func inkColor(_ alpha: Double) -> CGColor {
        CGColor(srgbRed: ink.red, green: ink.green, blue: ink.blue, alpha: max(0, min(1, alpha)))
    }
}

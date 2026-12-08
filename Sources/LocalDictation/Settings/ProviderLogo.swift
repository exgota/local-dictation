import AppKit
import SwiftUI

/// The providers' own marks, as vector paths copied verbatim from each company's published artwork. Packaging/NOTICE
/// records where each came from. The marks are their owners' trademarks and are not covered by this project's MIT
/// License. A custom server uses the `server.rack` symbol.
enum ProviderMark {
    /// The Anthropic “A\” symbol as served on https://www.anthropic.com (viewBox 0 0 35 24).
    static let anthropic = "M-0.00143743 24L9.56656 -1.90735e-06H15.0546L24.6226 24H19.2626L17.3106 18.96H7.29456L5.34256 24H-0.00143743ZM9.02256 14.496H15.5826L12.3026 6.064L9.02256 14.496ZM29.0386 24L19.4706 -1.90735e-06H24.7186L34.2866 24H29.0386Z"

    /// The OpenAI Blossom from OAI_OpenAI-Blossom_Black.svg in https://cdn.openai.com/brand/openai-logos.zip
    /// (viewBox 0 0 716 716).
    static let openAI = "M508.749 317.399C516.777 287.314 508.991 253.884 485.389 230.282C461.788 206.681 428.36 198.895 398.273 206.923C376.231 184.928 343.39 174.956 311.148 183.596C278.906 192.234 255.45 217.292 247.36 247.361C217.291 255.451 192.233 278.91 183.595 311.149C174.957 343.391 184.927 376.232 206.924 398.274C198.896 428.359 206.683 461.789 230.284 485.391C253.885 508.992 287.313 516.779 317.401 508.75C339.442 530.745 372.286 540.717 404.525 532.079C436.767 523.441 460.223 498.384 468.313 468.315C498.383 460.224 523.44 436.766 532.078 404.526C540.716 372.285 530.747 339.443 508.749 317.402V317.399ZM470.899 244.776C486.892 260.77 493.488 282.601 490.687 303.412L415.577 260.046C412.411 258.218 408.509 258.218 405.345 260.046L317.401 310.82V277.526C317.401 275.191 318.652 273.005 320.676 271.837L387.644 233.174C414.178 218.353 448.346 222.223 470.901 244.776H470.899ZM357.837 311.144L398.275 334.491V381.185L357.837 404.532L317.398 381.185V334.491L357.837 311.144ZM264.776 269.693C265.207 239.305 285.644 211.649 316.453 203.393C338.3 197.54 360.505 202.744 377.127 215.573L302.014 258.937C298.848 260.764 296.898 264.144 296.898 267.798V369.346L268.065 352.699C266.043 351.531 264.776 349.353 264.776 347.017V269.691V269.693ZM203.391 316.454C209.244 294.608 224.854 277.978 244.276 269.999V356.73C244.276 360.384 246.226 363.763 249.392 365.591L337.337 416.365L308.503 433.013C306.481 434.181 303.961 434.188 301.939 433.02L234.971 394.357C208.868 378.789 195.138 347.261 203.391 316.454ZM244.775 470.9C228.781 454.906 222.186 433.075 224.986 412.264L300.096 455.63C303.263 457.457 307.164 457.457 310.328 455.63L398.273 404.856V438.149C398.273 440.485 397.022 442.671 394.997 443.839L328.029 482.502C301.495 497.322 267.327 493.452 244.772 470.9H244.775ZM450.897 445.982C450.466 476.371 430.029 504.027 399.22 512.283C377.373 518.136 355.168 512.932 338.547 500.102L413.659 456.738C416.826 454.911 418.775 451.532 418.775 447.877V346.329L447.609 362.977C449.631 364.145 450.897 366.323 450.897 368.659V445.985V445.982ZM512.282 399.221C506.429 421.068 490.819 437.697 471.397 445.676V358.946C471.397 355.292 469.448 351.912 466.281 350.085L378.336 299.311L407.17 282.663C409.192 281.495 411.712 281.487 413.734 282.655L480.702 321.318C506.805 336.887 520.536 368.415 512.282 399.221Z"

    /// The OpenRouter symbol as served on https://openrouter.ai (viewBox 0 0 401.4 293.7).
    static let openRouter = "M303.9475,17.19926c42.79734,0,77.48933,34.69327,77.48933,77.48933s-34.69199,77.48933-77.48933,77.48933l76.86166,76.86244c9.76367,9.76313,2.84903,26.45667-10.95697,26.45667h-220.88335c-71.32686,0-129.14889-57.82202-129.14889-129.14889S77.64197,17.19926,148.96884,17.19926h154.97866ZM148.96884,68.85881c-42.79607,0-77.48933,34.69327-77.48933,77.48933s34.69327,77.48933,77.48933,77.48933,77.48933-34.69327,77.48933-77.48933-34.69327-77.48933-77.48933-77.48933Z"

    static let serverSymbol = "server.rack"

    // An immutable CGPath is safe to read from any thread; CoreGraphics does not mark it Sendable.
    nonisolated(unsafe) private static let parsed: [CloudRepairProvider: CGPath] = [
        .anthropic: SVGPathData.path(anthropic), .openai: SVGPathData.path(openAI), .openrouter: SVGPathData.path(openRouter),
    ]

    /// The mark's outline in its own coordinates, or nil for a custom server.
    static func path(for provider: CloudRepairProvider) -> CGPath? { parsed[provider] }

    /// The share of a tile's side the mark spans, balanced by eye so the three marks read at one size.
    static func scale(for provider: CloudRepairProvider) -> CGFloat {
        switch provider {
        case .anthropic: 0.64
        case .openai: 0.66
        case .openrouter: 0.66
        case .custom: 0.56
        }
    }

    /// `path` scaled to fit `rect` at `scale`, centered, with SVG's downward y axis kept.
    static func fitted(_ path: CGPath, in rect: CGRect, scale: CGFloat) -> CGPath {
        let bounds = path.boundingBoxOfPath
        guard bounds.width > 0, bounds.height > 0 else { return path }
        let side = min(rect.width, rect.height) * scale
        let factor = side / max(bounds.width, bounds.height)
        var transform = CGAffineTransform(translationX: rect.midX - bounds.midX * factor, y: rect.midY - bounds.midY * factor)
            .scaledBy(x: factor, y: factor)
        return path.copy(using: &transform) ?? path
    }

    /// A template image of the mark for menus, `size` points square. AppKit tints it with the menu's text color.
    @MainActor static func templateImage(for provider: CloudRepairProvider, size: CGFloat = 16) -> NSImage {
        let key = "\(provider.rawValue)-\(size)"
        if let cached = imageCache[key] { return cached }
        let image: NSImage
        if let path = path(for: provider) {
            image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.addPath(fitted(path, in: rect, scale: 0.86))
                context.setFillColor(NSColor.black.cgColor)
                context.fillPath()
                return true
            }
        } else {
            let configuration = NSImage.SymbolConfiguration(pointSize: size * 0.8, weight: .regular)
            image = NSImage(systemSymbolName: serverSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) ?? NSImage()
        }
        image.isTemplate = true
        image.accessibilityDescription = provider == .custom ? "Custom server" : provider.shortName
        imageCache[key] = image
        return image
    }

    @MainActor private static var imageCache: [String: NSImage] = [:]
}

/// The provider's mark on a small rounded tile, the same in every row: white with a dark mark in Light appearance,
/// graphite with a light mark in Dark, edged with a hairline so it holds its shape on either background.
struct ProviderLogoTile: View {
    let provider: CloudRepairProvider
    var size: CGFloat = 20
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        let dark = colorScheme == .dark
        ZStack {
            shape.fill(dark ? Color(white: 0.24) : .white)
            if provider == .custom {
                Image(systemName: ProviderMark.serverSymbol)
                    .font(.system(size: size * ProviderMark.scale(for: provider), weight: .medium))
                    .foregroundStyle(dark ? Color.white.opacity(0.92) : Color(white: 0.12))
            } else {
                ProviderMarkShape(provider: provider)
                    .fill(dark ? Color.white.opacity(0.95) : Color(white: 0.1))
            }
        }
        .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ProviderMarkShape: Shape {
    let provider: CloudRepairProvider

    func path(in rect: CGRect) -> Path {
        guard let mark = ProviderMark.path(for: provider) else { return Path() }
        return Path(ProviderMark.fitted(mark, in: rect, scale: ProviderMark.scale(for: provider)))
    }
}

/// Reads SVG path data: moves, lines, cubic and quadratic curves, their smooth forms and close, absolute or relative.
/// Elliptical arcs are not used by the marks and are rejected.
enum SVGPathData {
    private enum Token: Equatable {
        case command(Character)
        case number(CGFloat)
    }

    static func path(_ data: String) -> CGPath {
        let path = CGMutablePath()
        let tokens = tokenize(data)
        var index = 0
        var current = CGPoint.zero, subpathStart = CGPoint.zero
        var lastCubicControl: CGPoint?, lastQuadraticControl: CGPoint?
        var command: Character = "M"

        func hasNumber() -> Bool {
            if index < tokens.count, case .number = tokens[index] { return true }
            return false
        }
        func number() -> CGFloat {
            guard index < tokens.count, case .number(let value) = tokens[index] else { return 0 }
            index += 1
            return value
        }
        func point(relative: Bool) -> CGPoint {
            let x = number(), y = number()
            return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
        }

        var previousIndex = -1
        while index < tokens.count {
            // Numbers after a close have no command to belong to.
            guard index != previousIndex else { break }
            previousIndex = index
            if case .command(let letter) = tokens[index] {
                command = letter
                index += 1
            } else if !hasNumber() { break }
            let relative = command.isLowercase
            switch command.uppercased().first ?? "Z" {
            case "M":
                current = point(relative: relative)
                subpathStart = current
                path.move(to: current)
                // Further pairs after a move are lines.
                command = relative ? "l" : "L"
                lastCubicControl = nil; lastQuadraticControl = nil
                continue
            case "L":
                current = point(relative: relative)
                path.addLine(to: current)
                lastCubicControl = nil; lastQuadraticControl = nil
            case "H":
                let x = number()
                current.x = relative ? current.x + x : x
                path.addLine(to: current)
                lastCubicControl = nil; lastQuadraticControl = nil
            case "V":
                let y = number()
                current.y = relative ? current.y + y : y
                path.addLine(to: current)
                lastCubicControl = nil; lastQuadraticControl = nil
            case "C":
                let first = point(relative: relative), second = point(relative: relative), end = point(relative: relative)
                path.addCurve(to: end, control1: first, control2: second)
                lastCubicControl = second; lastQuadraticControl = nil
                current = end
            case "S":
                let first = lastCubicControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let second = point(relative: relative), end = point(relative: relative)
                path.addCurve(to: end, control1: first, control2: second)
                lastCubicControl = second; lastQuadraticControl = nil
                current = end
            case "Q":
                let control = point(relative: relative), end = point(relative: relative)
                path.addQuadCurve(to: end, control: control)
                lastQuadraticControl = control; lastCubicControl = nil
                current = end
            case "T":
                let control = lastQuadraticControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let end = point(relative: relative)
                path.addQuadCurve(to: end, control: control)
                lastQuadraticControl = control; lastCubicControl = nil
                current = end
            case "Z":
                path.closeSubpath()
                current = subpathStart
                lastCubicControl = nil; lastQuadraticControl = nil
                continue
            default:
                assertionFailure("Unsupported SVG path command \(command)")
                return path
            }
        }
        return path
    }

    private static func tokenize(_ data: String) -> [Token] {
        var tokens: [Token] = []
        let characters = Array(data)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character.isLetter && character != "e" && character != "E" {
                tokens.append(.command(character))
                index += 1
            } else if character.isNumber || character == "-" || character == "+" || character == "." {
                var end = index
                var seenDot = false, seenExponent = false
                if characters[end] == "-" || characters[end] == "+" { end += 1 }
                while end < characters.count {
                    let next = characters[end]
                    if next.isNumber { end += 1 }
                    else if next == "." && !seenDot && !seenExponent { seenDot = true; end += 1 }
                    else if (next == "e" || next == "E") && !seenExponent {
                        seenExponent = true
                        end += 1
                        if end < characters.count, characters[end] == "-" || characters[end] == "+" { end += 1 }
                    } else { break }
                }
                tokens.append(.number(CGFloat(Double(String(characters[index..<end])) ?? 0)))
                index = end
            } else { index += 1 }
        }
        return tokens
    }
}

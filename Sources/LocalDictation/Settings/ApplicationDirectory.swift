import AppKit

/// Application locations, names and row icons by bundle identifier. Launch Services lookups and icon decoding are slow
/// enough to stall the main thread: the first `icon(forFile:)` of a set of applications took about 200 ms on an M4 Mac
/// mini, and every hover over an app row re-evaluates the list. The directory reads each application once, and Settings
/// prepares the ones it lists on a background queue before a pane needs them.
final class ApplicationDirectory: @unchecked Sendable {
    struct Application: Sendable {
        let url: URL?
        /// The name Finder shows, without the `.app` extension; nil when the application is not installed.
        let name: String?
    }

    static let shared = ApplicationDirectory()

    /// Row icons are drawn at this many points square.
    static let iconSide: CGFloat = SettingsListMetrics.iconSize

    private let lock = NSLock()
    private var applications: [String: Application] = [:]
    private var icons: [String: NSImage] = [:]

    /// The installed application with `identifier`, compared ignoring case.
    func application(for identifier: String) -> Application {
        let key = identifier.lowercased()
        if let known = lock.withLock({ applications[key] }) { return known }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
        let application = Application(url: url, name: url.map(Self.displayName))
        lock.withLock { applications[key] = application }
        return application
    }

    /// Records an application the person picked, so it shows at once even if it was installed after a lookup.
    func register(_ url: URL, for identifier: String) {
        lock.withLock { applications[identifier.lowercased()] = Application(url: url, name: Self.displayName(url)) }
    }

    /// The application's icon, rendered once at row size.
    func icon(for url: URL) -> NSImage {
        if let known = lock.withLock({ icons[url.path] }) { return known }
        let icon = Self.rowIcon(NSWorkspace.shared.icon(forFile: url.path))
        lock.withLock { icons[url.path] = icon }
        return icon
    }

    /// Looks up `identifiers` and renders their icons on a background queue.
    func prepare(_ identifiers: [String]) {
        DispatchQueue.global(qos: .utility).async { [self] in
            for identifier in identifiers {
                if let url = application(for: identifier).url { _ = icon(for: url) }
            }
        }
    }

    private static func displayName(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Draws `icon` into a bitmap at row size, so decoding happens here rather than when SwiftUI first draws the row.
    private static func rowIcon(_ icon: NSImage) -> NSImage {
        let side = iconSide
        let image = NSImage(size: NSSize(width: side, height: side))
        for scale in [1, 2] as [CGFloat] {
            let pixels = Int(side * scale)
            guard let representation = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                let context = NSGraphicsContext(bitmapImageRep: representation) else { return icon }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            representation.size = image.size
            image.addRepresentation(representation)
        }
        return image
    }
}

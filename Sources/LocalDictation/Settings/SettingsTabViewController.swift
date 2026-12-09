@preconcurrency import AppKit
import Combine
import SwiftUI

/// The actions Settings asks the rest of the app to perform.
struct SettingsActions {
    var showHistory: () -> Void = {}
    var suspendShortcuts: (Bool) -> Void = { _ in }
    var previewSound: () -> Void = {}
    var openPermission: (String) -> Void = { _ in }
    var download: () -> Void = {}
    var cancelDownload: () -> Void = {}
    var downloadVocabulary: () -> Void = {}
    var cancelVocabularyDownload: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var showReleaseNotes: () -> Void = {}
    /// Opens a System Settings pane from a problem's link. The preview harness replaces it, so a fix opens nothing there.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
}

/// State shared by the four Settings panes and the toolbar that switches between them.
@MainActor final class SettingsPresentation: ObservableObject {
    let settings: DictationSettings
    let actions: SettingsActions
    @Published var notices: SettingsNotices
    @Published var availability: AppleIntelligenceAvailability
    @Published var hasStoredHistory = false
    @Published var selectedPane = SettingsPane.general
    @Published private(set) var highlighted: SettingsAnchor?
    private var highlightTask: Task<Void, Never>?
    #if DEBUG || MOON_DIAGNOSTICS
    var diagnosticApplicationRules: [AppExceptionEntry]?
    #endif

    init(settings: DictationSettings, notices: SettingsNotices = .init(),
         availability: AppleIntelligenceAvailability = FoundationModelsRepairer.availability, actions: SettingsActions = .init()) {
        self.settings = settings
        self.notices = notices
        self.availability = availability
        self.actions = actions
    }

    var attention: [SettingsAttention] {
        let configuration = settings.configuration, catalogs = settings.modelCatalogs, repair = configuration.textRepair
        let catalogState = catalogs.state(for: .repair)
        return SettingsAttention.items(configuration: configuration, notices: notices, availability: availability,
            status: catalogState.status, problem: catalogState.problem, hasKey: catalogState.location != nil,
            modelID: repair.resolvedModel(catalog: catalogs.models(for: repair.endpoint)),
            folderFailed: settings.failedTranscriptFolder == configuration.transcriptFolder.url, update: settings.pendingUpdateVersion)
    }

    /// Briefly tints the row that needs attention and scrolls it into view.
    func highlight(_ anchor: SettingsAnchor) {
        highlightTask?.cancel()
        highlighted = nil
        highlightTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            highlighted = anchor
            try? await Task.sleep(for: .milliseconds(1200))
            if !Task.isCancelled { highlighted = nil }
        }
    }
}

/// The selected pane alone, as a native grouped form: full-width rounded sections, labels on the leading edge and
/// controls on the trailing edge. The root takes the height of the selected pane's content, up to `maximumHeight`, so each
/// tab sizes the window to itself. Long lists scroll inside their sections, which keeps every pane below the maximum.
struct SettingsPaneRoot: View {
    static let width: CGFloat = 520
    static let maximumHeight: CGFloat = 760
    @ObservedObject var presentation: SettingsPresentation
    /// The selected form's content height, measured by its scroll view. A tab switch builds a new form, which reports
    /// its own height.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        content(presentation.selectedPane)
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .scrollBounceBehavior(.basedOnSize)
            // Long lists scroll inside their sections, so the form fits the window and never shows a scroll bar.
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom }) {
                contentHeight = $1
            }
            .id(presentation.selectedPane)
            .frame(width: Self.width, height: Self.fittedHeight(contentHeight))
            .environment(\.highlightedSettingsAnchor, presentation.highlighted)
            .environment(\.openURL, OpenURLAction { [actions = presentation.actions] url in
                actions.openURL(url)
                return .handled
            })
            #if DEBUG || MOON_DIAGNOSTICS
            .environment(\.diagnosticApplicationRules, presentation.diagnosticApplicationRules)
            #endif
    }

    /// The window content height for a form whose content measures `contentHeight`.
    static func fittedHeight(_ contentHeight: CGFloat) -> CGFloat { min(max(contentHeight.rounded(.up), 1), maximumHeight) }

    @ViewBuilder private func content(_ pane: SettingsPane) -> some View {
        let settings = presentation.settings, actions = presentation.actions
        switch pane {
        case .general:
            GeneralPane(settings: settings, notices: presentation.notices, suspendShortcuts: actions.suspendShortcuts,
                        previewSound: actions.previewSound, openPermission: actions.openPermission, download: actions.download,
                        cancelDownload: actions.cancelDownload, checkForUpdates: actions.checkForUpdates,
                        showReleaseNotes: actions.showReleaseNotes)
        case .text:
            TextPane(settings: settings, vocabularyModel: presentation.notices.vocabularyModel,
                     downloadVocabulary: actions.downloadVocabulary, cancelVocabularyDownload: actions.cancelVocabularyDownload)
        case .ai: AIPane(settings: settings, catalogs: settings.modelCatalogs, availability: presentation.availability)
        case .history: HistoryPane(settings: settings, hasStoredHistory: presentation.hasStoredHistory, showHistory: actions.showHistory)
        }
    }
}

/// Toolbar tabs in the Settings style. The title follows the tab, and the window fits the selected pane, keeping its top
/// edge in place. A tab switch animates the resize, as the system Settings panes do.
@MainActor final class SettingsTabViewController: NSHostingController<SettingsPaneRoot>, NSToolbarDelegate {
    static let selectedPaneDefaultsKey = "SettingsSelectedPane"
    let presentation: SettingsPresentation
    let toolbar = NSToolbar(identifier: "Settings")
    private let remembersSelection: Bool
    private var observation: AnyCancellable?
    private let announcer = SettingsAttentionAnnouncer()
    private var markedPanes: Set<SettingsPane> = []

    init(presentation: SettingsPresentation, initialPane: SettingsPane? = nil) {
        self.presentation = presentation
        remembersSelection = initialPane == nil
        let remembered = UserDefaults.standard.string(forKey: Self.selectedPaneDefaultsKey).flatMap(SettingsPane.init(rawValue:))
        presentation.selectedPane = initialPane ?? remembered ?? .general
        super.init(rootView: SettingsPaneRoot(presentation: presentation))
        sizingOptions = [.preferredContentSize]
        title = presentation.selectedPane.title
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconAndLabel
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(presentation.selectedPane.rawValue)
        let settings = presentation.settings
        observation = Publishers.Merge3(settings.objectWillChange, settings.modelCatalogs.objectWillChange, presentation.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateAttentionMarks() }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var selectedPane: SettingsPane { presentation.selectedPane }

    /// Set by a tab switch, so the resize that follows it animates. Edits within a pane resize at once.
    private var animatesNextFit = false

    override var preferredContentSize: NSSize {
        didSet { if preferredContentSize != oldValue { fitWindow(animate: animatesNextFit) } }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        fitWindow()
        updateAttentionMarks()
    }

    /// Shows `pane`. Its tab is selected, the window title follows, and the first problem on it is highlighted.
    func select(_ pane: SettingsPane) {
        toolbar.selectedItemIdentifier = NSToolbarItem.Identifier(pane.rawValue)
        guard pane != presentation.selectedPane else { return }
        animatesNextFit = view.window?.isVisible == true
        presentation.selectedPane = pane
        title = pane.title
        if remembersSelection { UserDefaults.standard.set(pane.rawValue, forKey: Self.selectedPaneDefaultsKey) }
        if let item = presentation.attention.first(where: { $0.marksTab && $0.id.pane == pane }) { presentation.highlight(item.id) }
    }

    @objc private func selectTab(_ sender: NSToolbarItem) {
        if let pane = SettingsPane(rawValue: sender.itemIdentifier.rawValue) { select(pane) }
    }

    /// Resizes the window around the selected pane while its top edge stays put.
    func fitWindow(animate: Bool = false) {
        guard let window = view.window else { return }
        let size = preferredContentSize
        // A pane that has not measured its content yet reports the 1 pt placeholder; the real height follows.
        guard size.width > 0, size.height > 1 else { return }
        animatesNextFit = false
        let frame = Self.fittedFrame(contentSize: size, in: window)
        guard frame != window.frame else { return }
        guard animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.setFrame(frame, display: true)
            return
        }
        // `setFrame(_:display:animate:)` spends 0.2 s per 150 pt of change and blocks the main thread until it ends, so a
        // switch between a short and a tall pane took about half a second. A fixed, short ease-out runs in the
        // window server and leaves the main thread free.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.tabSwitchResizeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            window.animator().setFrame(frame, display: true)
        }
    }

    /// The length of the resize that follows a tab switch.
    static let tabSwitchResizeDuration: TimeInterval = 0.15

    /// The window frame that holds `contentSize` with the window's top-left corner where it is now.
    static func fittedFrame(contentSize: NSSize, in window: NSWindow) -> NSRect {
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        return frame
    }

    /// A tab whose pane holds a problem carries a small caution triangle set into its glyph and names the problems in
    /// its help tag. A problem that appears while the window is open is announced.
    func updateAttentionMarks() {
        let attention = presentation.attention
        announcer.update(attention, window: view.window)
        for item in toolbar.items {
            guard let pane = SettingsPane(rawValue: item.itemIdentifier.rawValue) else { continue }
            let problems = attention.filter { $0.marksTab && $0.id.pane == pane }
            let needsAttention = !problems.isEmpty
            if markedPanes.contains(pane) != needsAttention {
                if needsAttention { markedPanes.insert(pane) } else { markedPanes.remove(pane) }
                item.image = SettingsTabGlyph.image(for: pane, showsWarning: needsAttention)
            }
            item.toolTip = needsAttention ? problems.map(\.headline).joined(separator: "\n") : nil
        }
    }

    private var paneIdentifiers: [NSToolbarItem.Identifier] { SettingsPane.allCases.map { NSToolbarItem.Identifier($0.rawValue) } }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { paneIdentifiers }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { paneIdentifiers }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { paneIdentifiers }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = SettingsPane(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = pane.title
        item.image = SettingsTabGlyph.image(for: pane)
        item.target = self
        item.action = #selector(selectTab(_:))
        return item
    }
}

/// Tab glyphs in the moon's 1-bit ordered dither (4 × 4 Bayer, as in Moon.metal) at 2x. At 1x the pattern's cell is a
/// sixth of the glyph and erased its strokes, so that representation draws the same shapes solid, with smooth edges.
@MainActor enum SettingsTabGlyph {
    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }
    private static let points = 24
    private static var cache: [String: NSImage] = [:]

    /// The tab's glyph. With `showsWarning`, a small caution triangle is set into its lower right, cut free of the
    /// symbol by a clear ring. The glyph stays a template, so the triangle takes the toolbar's tint.
    static func image(for pane: SettingsPane, showsWarning: Bool = false) -> NSImage {
        let key = "\(pane.rawValue)-\(showsWarning)"
        if let cached = cache[key] { return cached }
        let image = NSImage(size: NSSize(width: points, height: points))
        for scale in [1, 2] {
            let pixels = points * scale, dithers = scale > 1
            var coverage = pane == .general
                ? (dithers ? moonCoverage(pixels) : smoothMoonCoverage(pixels))
                : symbolCoverage(symbolName(pane), pixels, fades: dithers)
            if showsWarning { cutWarning(into: &coverage, pixels: pixels) }
            let rep = bitmap(pixels)
            let data = rep.bitmapData!
            for y in 0..<pixels {
                for x in 0..<pixels {
                    let value = coverage[y * pixels + x]
                    let alpha = dithers ? (value > bayer[(y % 4) * 4 + x % 4] ? 1 : 0) : min(1, max(0, value))
                    data[(y * pixels + x) * 4 + 3] = UInt8((alpha * 255).rounded())
                }
            }
            rep.size = image.size
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        image.accessibilityDescription = pane.title
        cache[key] = image
        return image
    }

    /// Clears a ring in the lower right of `coverage`, then draws a solid caution triangle in it with its stem and dot
    /// left clear.
    private static func cutWarning(into coverage: inout [Double], pixels: Int) {
        let size = Double(pixels)
        let centerX = 0.80, apex = 0.55, base = 0.94, halfWidth = 0.225
        for index in 0..<pixels * pixels {
            let x = (Double(index % pixels) + 0.5) / size, y = (Double(index / pixels) + 0.5) / size
            if hypot(x - centerX, y - 0.79) < 0.27 { coverage[index] = 0 }
            guard y >= apex, y <= base else { continue }
            let reach = (y - apex) / (base - apex) * halfWidth
            guard abs(x - centerX) <= reach else { continue }
            let stem = abs(x - centerX) < 0.034 && y > apex + 0.11 && y < base - 0.12
            let dot = abs(x - centerX) < 0.034 && y > base - 0.085 && y < base - 0.03
            coverage[index] = stem || dot ? 0 : 1
        }
    }

    private static func symbolName(_ pane: SettingsPane) -> String {
        switch pane {
        case .general: "moon.fill"
        case .text: "textformat"
        case .ai: "sparkles"
        case .history: "clock"
        }
    }

    private static func bitmap(_ pixels: Int) -> NSBitmapImageRep {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: pixels * 4, bitsPerPixel: 32)!
    }

    /// The symbol's alpha. With `fades`, it thins from full at the top to a sparse dither at the bottom; without, the
    /// symbol sits on whole pixels so its strokes stay sharp.
    private static func symbolCoverage(_ name: String, _ pixels: Int, fades: Bool) -> [Double] {
        let rep = bitmap(pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let configuration = NSImage.SymbolConfiguration(pointSize: CGFloat(pixels) * 0.62, weight: .semibold)
        if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
            let size = symbol.size
            var origin = NSPoint(x: (CGFloat(pixels) - size.width) / 2, y: (CGFloat(pixels) - size.height) / 2)
            if !fades { origin = NSPoint(x: origin.x.rounded(), y: origin.y.rounded()) }
            symbol.draw(in: NSRect(origin: origin, size: size))
        }
        NSGraphicsContext.restoreGraphicsState()
        let data = rep.bitmapData!
        return (0..<pixels * pixels).map { index in
            let row = Double(index / pixels) / Double(pixels - 1)
            let fade = !fades || row <= 0.15 ? 1 : 1 - (row - 0.15) / 0.85 * 0.82
            return Double(data[index * 4 + 3]) / 255 * fade
        }
    }

    /// The moon for 1x: sampled sixteen times a pixel for a round edge, with a shadow side bright enough to keep the
    /// whole disc in view.
    private static func smoothMoonCoverage(_ pixels: Int) -> [Double] {
        let samples = 4, fine = moonCoverage(pixels * samples, shadow: 0.35)
        return (0..<pixels * pixels).map { index in
            let column = index % pixels * samples, row = index / pixels * samples
            var total = 0.0
            for y in row..<row + samples {
                for x in column..<column + samples { total += fine[y * pixels * samples + x] }
            }
            return total / Double(samples * samples)
        }
    }

    /// A lit sphere with a mottled surface, the same light as the heads-up display moon. `shadow` is the least coverage
    /// anywhere on the disc.
    private static func moonCoverage(_ pixels: Int, shadow: Double = 0) -> [Double] {
        let radius = Double(pixels) * 0.4, center = Double(pixels) / 2
        return (0..<pixels * pixels).map { index in
            let x = (Double(index % pixels) + 0.5 - center) / radius, y = (Double(index / pixels) + 0.5 - center) / radius
            let r2 = x * x + y * y
            guard r2 <= 1 else { return 0 }
            let z = (1 - r2).squareRoot()
            let light = pow(max(0, x * -0.58 + y * -0.5 + z * 0.64), 1.4) * (0.45 + 0.6 * albedo(x, y))
            return shadow + (1 - shadow) * min(1, light * 270 / 255)
        }
    }

    private static func albedo(_ x: Double, _ y: Double) -> Double {
        0.62 * noise(x * 3 + 7, y * 3 + 2) + 0.38 * noise(x * 7 + 1, y * 7 + 9)
    }

    private static func noise(_ x: Double, _ y: Double) -> Double {
        func hash(_ x: Double, _ y: Double) -> Double { let s = sin(x * 127.1 + y * 311.7) * 43758.5453; return s - s.rounded(.down) }
        let xi = x.rounded(.down), yi = y.rounded(.down), xf = x - xi, yf = y - yi
        let u = xf * xf * (3 - 2 * xf), w = yf * yf * (3 - 2 * yf)
        let a = hash(xi, yi), b = hash(xi + 1, yi), c = hash(xi, yi + 1), d = hash(xi + 1, yi + 1)
        return a + (b - a) * u + (c - a) * w + (a - b - c + d) * u * w
    }
}

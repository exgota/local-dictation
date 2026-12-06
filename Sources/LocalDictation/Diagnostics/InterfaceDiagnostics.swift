#if DEBUG || MOON_DIAGNOSTICS
import AppKit
import SwiftUI
import TextProcessing
import TranscriptHistory

extension EnvironmentValues {
    @Entry var diagnosticApplicationRules: [AppExceptionEntry]? = nil
}

/// Renders the production views without constructing recording, permission, model, or command services.
@MainActor enum InterfaceDiagnostics {
    static func render(directory: URL, settingsOnly: Bool = false) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(settingsOnly ? .regular : .prohibited)
        if settingsOnly { NSApp.finishLaunching() }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixtureDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        try renderSettings(directory: directory, fixtureDirectory: fixtureDirectory, captureWindow: settingsOnly)
        if settingsOnly { return }
        let settings = DictationSettings(fileURL: fixtureDirectory.appendingPathComponent("settings.json"))
        settings.configuration.profiles.defaultProfile = .chat
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.keepsHistory = true
        settings.configuration.cueVolume = 0.55
        let pipeline = TranscriptPipeline(settings: settings)
        let vocabularyURL = fixtureDirectory.appendingPathComponent("vocabulary.json")
        try VocabularyCorrections(corrections: [
            .init(canonical: "Claude Code", mishearings: ["cloud code", "clawed code"]),
            .init(canonical: "Supabase", mishearings: ["super base"]),
            .init(canonical: "Codex", mishearings: ["codec"]),
            .init(canonical: "Wispr Flow", mishearings: ["whisper flow"]),
        ]).save(to: vocabularyURL)
        try capture(CorrectionsSheet(fileURL: vocabularyURL), name: "corrections", directory: directory)
        settings.learnedCorrections.update {
            $0.corrections = [
                .init(mishearing: "codec", canonical: "codex", observations: 3, isActive: true, applicationName: "Notes"),
                .init(mishearing: "velvet tray", canonical: "velvet trace", observations: 1, needsExtraConfirmation: true,
                      applicationName: "Messages"),
                .init(mishearing: "DVB", canonical: "dev VM", observations: 1, isActive: true, applicationName: "Slack"),
            ]
        }
        try capture(LearnedCorrectionsSheet(settings: settings), name: "learned_corrections", directory: directory)
        settings.configuration.profiles.overrides["com.google.Chrome"] = .verbatim
        settings.configuration.profiles.overrides["com.apple.Notes"] = .chat
        try capture(AddCorrectionSheet(save: { _, _ in }, heard: "super base"), name: "add_correction", directory: directory)
        try capture(DictationKeyCaptureSheet(suspendShortcuts: { _ in }, finish: { _ in }), name: "key_capture", directory: directory)
        let entries = sampleEntries
        try capture(HistoryView(pipeline: pipeline, entries: entries, loadsArchive: false, selection: 1).frame(width: 660, height: 470), name: "history", title: "History", directory: directory)
        try capture(HistoryView(pipeline: pipeline, entries: entries, loadsArchive: false).frame(width: 660, height: 470), name: "history_no_selection", title: "History", directory: directory)
        try capture(HistoryView(pipeline: pipeline, loadsArchive: false).frame(width: 660, height: 470), name: "history_empty", title: "History", directory: directory)
        try renderMenu(directory: directory)
        for (name, icon) in [("plain", StatusItemIcon.normal), ("lock", StatusItemIcon.blocked)] {
            let view = NSImageView(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
            view.image = icon.image
            view.imageScaling = .scaleNone
            view.contentTintColor = .labelColor
            try capture(view, name: "status_icon_" + name, directory: directory)
        }
        print("Rendered production interface views without starting application services.")
    }

    private static func renderSettings(directory: URL, fixtureDirectory: URL, captureWindow: Bool) throws {
        let customURL = "http://localhost:11434/v1"
        let catalogURL = fixtureDirectory.appendingPathComponent("catalog.json")
        var cache: [String: CloudModelCatalogStore.Cached] = [:]
        for provider in [CloudRepairProvider.openrouter, .custom] {
            let endpoint = provider.endpoint(customURL: customURL)!
            let id = provider.recommendedModel ?? "example-local"
            let models = provider == .openrouter
                ? [CloudModel(id: id, title: "GPT-6 Luna", vendor: "OpenAI"), .init(id: "sample/second", title: "Second model", vendor: "Sample")]
                : [CloudModel(id: id, title: id)]
            cache[endpoint.account.rawValue] = .init(models: models, loadedAt: Date(), baseURL: endpoint.baseURL)
        }
        try JSONEncoder().encode(cache).write(to: catalogURL)
        let catalogs = CloudModelCatalogStore(fileURL: catalogURL, secrets: DiagnosticRepairKeyStatus())
        let settings = DictationSettings(fileURL: fixtureDirectory.appendingPathComponent("preview.json"), modelCatalogs: catalogs)
        settings.configuration.profiles.defaultProfile = .chat
        settings.configuration.keepsHistory = true
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.textRepair.excludedApplications = ["com.apple.MobileSMS"]
        let applicationRules = [
            AppExceptionEntry(id: "com.apple.MobileSMS", name: "Messages",
                              url: URL(fileURLWithPath: "/System/Applications/Messages.app"), builtIn: true),
            AppExceptionEntry(id: "com.apple.Notes", name: "Notes",
                              url: URL(fileURLWithPath: "/System/Applications/Notes.app"), builtIn: false),
        ]
        for (theme, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            func pane(_ name: String, _ pane: SettingsPane, notices: SettingsNotices = .init(),
                      availability: AppleIntelligenceAvailability = .available, expanded: Bool = false) throws {
                NSApp.appearance = NSAppearance(named: appearance)
                let view = SettingsView(settings: settings, notices: notices, availability: availability, initialPane: pane, startsExpanded: expanded)
                    .environment(\.diagnosticApplicationRules, applicationRules)
                let hosting = NSHostingController(rootView: view)
                hosting.sizingOptions = []
                let window = SettingsWindowController.makeWindow(hosting)
                window.appearance = NSAppearance(named: appearance)
                if captureWindow {
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    ApplicationPresence.activate()
                }
                window.layoutIfNeeded()
                let deadline = Date().addingTimeInterval(0.45)
                while Date() < deadline {
                    if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
                    NSApp.updateWindows()
                }
                window.layoutIfNeeded()
                window.makeFirstResponder(nil)
                guard let frame = window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
                if captureWindow {
                    let capture = Process()
                    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    capture.arguments = ["-x", "-o", "-l", String(window.windowNumber),
                                         directory.appendingPathComponent(name + "_" + theme + ".png").path]
                    try capture.run()
                    capture.waitUntilExit()
                    guard capture.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
                } else { try capture(frame, name: name + "_" + theme, directory: directory) }
                window.close()
            }
            settings.configuration.textRepair.mode = .appleIntelligence
            try pane("general", .general)
            try pane("models_repair", .modelsAndRepair)
            try pane("text_rules", .textAndRules)
            try pane("privacy_history", .privacyAndHistory)
            try pane("models_apple_intelligence_off", .modelsAndRepair, availability: .disabledInSystemSettings)
            try pane("models_downloading", .modelsAndRepair, notices: .init(model: .installing(.downloading, fraction: 0.42)))
            try pane("models_failed", .modelsAndRepair, notices: .init(model: .failed("Unavailable")))
            settings.pendingUpdateVersion = "1.4"
            let notices = SettingsNotices(accessibilityOff: true, microphoneOff: true, model: .notInstalled, functionKeyConflict: true)
            try pane("general_all_notices", .general, notices: notices)
            try pane("warning_banner", .modelsAndRepair, notices: notices)
            try pane("sidebar_attention_expanded", .general, notices: notices, expanded: true)
            settings.pendingUpdateVersion = nil
            settings.configuration.textRepair.provider = .openrouter
            settings.configuration.textRepair.mode = .cloud
            try pane("models_repair_cloud", .modelsAndRepair)
            settings.configuration.textRepair.modelID = "sample/second"
            try pane("models_cloud_model_list", .modelsAndRepair)
            settings.configuration.textRepair.modelID = ""
            settings.configuration.textRepair.baseURL = customURL
            settings.configuration.textRepair.provider = .custom
            try pane("models_cloud_custom", .modelsAndRepair)
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    static func renderMenu(directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let states: [(String, StatusMenu.State)] = [
            ("menu", .init(canPaste: true, keepsHistory: true, opensAtLogin: true)),
            ("menu_empty", .init()),
            ("menu_recording", .init(recording: true, canPaste: true)),
            ("menu_update_available", .init(canPaste: true, keepsHistory: true, opensAtLogin: true, hasPendingUpdate: true)),
        ]
        for (name, state) in states {
            let menu = NSMenu()
            StatusMenu.populate(menu, state: state, target: nil)
            try capture(MenuDiagnosticView(menu: menu), name: name, directory: directory)
        }
        try "Production NSMenu model with AppKit text and separators, dark at 2x. Tracking and compositor vibrancy need a desktop check.\n"
            .write(to: directory.appendingPathComponent("render.txt"), atomically: true, encoding: .utf8)
    }

    static func renderMoveAlert(directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let alert = ApplicationRelocation.makeMoveAlert()
        // The unbundled diagnostics executable borrows the icon of the most recent build.
        if FileManager.default.fileExists(atPath: "dist/Local Dictation.app") {
            alert.icon = NSWorkspace.shared.icon(forFile: "dist/Local Dictation.app")
        }
        alert.window.appearance = NSAppearance(named: .darkAqua)
        alert.layout()
        alert.window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        guard let frame = alert.window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
        try capture(frame, name: "move-to-applications", directory: directory)
        try "The production NSAlert frame view, dark at 2x. The alert was not shown and no application was moved or relaunched.\n"
            .write(to: directory.appendingPathComponent("render.txt"), atomically: true, encoding: .utf8)
    }

    private static func capture<Content: View>(_ view: Content, name: String, title: String = "Local Dictation Settings", directory: URL) throws {
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = title
        window.appearance = NSAppearance(named: .darkAqua)
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        guard let frame = window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
        try capture(frame, name: name, directory: directory)
    }

    private static func capture(_ view: NSView, name: String, directory: URL) throws {
        view.appearance = NSApp.appearance
        view.layoutSubtreeIfNeeded()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: directory.appendingPathComponent(name + ".png"))
        print("\(name): \(bitmap.pixelsWide) × \(bitmap.pixelsHigh)")
    }

    private static var sampleEntries: [TranscriptHistoryEntry] {
        let samples = [
            ("2026-11-02T21:41:00-05:00", "T3 Code", "Can you move the standup to Thursday at ten, and send the notes from Monday to everyone who missed it? Also check whether the room is free, and if it isn’t, book the small one on the third floor and put the link in the invite so people can join remotely."),
            ("2026-11-02T21:12:00-05:00", "Google Chrome", "Thanks, that works for me. Let’s lock it in for next week."),
            ("2026-11-02T18:03:00-05:00", "Messages", "On my way, be there in ten."),
            ("2026-11-01T16:20:00-05:00", "Claude", "Rewrite the onboarding copy so it reads in plain words."),
            ("2026-11-01T11:02:00-05:00", "Slack", "Pushed the fix, can you take a look when you get a sec?"),
        ]
        return samples.enumerated().map { index, sample in
            TranscriptHistoryEntry(identifier: Int64(index + 1), timestamp: ISO8601DateFormatter().date(from: sample.0)!, durationSeconds: 10,
                                   rawText: sample.2, finalText: sample.2, applicationName: sample.1)
        }
    }
}

/// Simulates credential presence only. The preview never opens Keychain or constructs a credential.
private struct DiagnosticRepairKeyStatus: RepairSecretStoring {
    func hasKey(for provider: RepairCredentialAccount) throws -> Bool { true }
    func key(for provider: RepairCredentialAccount) throws -> String? { nil }
    func save(_ key: String, for provider: RepairCredentialAccount) throws { throw CocoaError(.userCancelled) }
    func remove(for provider: RepairCredentialAccount) throws { throw CocoaError(.userCancelled) }
}

/// The real menu model, using AppKit text and separators offscreen. Tracking and vibrancy require a desktop session.
@MainActor private final class MenuDiagnosticView: NSView {
    private let sourceMenu: NSMenu
    override var isFlipped: Bool { true }
    init(menu: NSMenu) {
        self.sourceMenu = menu
        let height = menu.items.reduce(CGFloat(12)) { $0 + ($1.isSeparatorItem ? 12 : 24) }
        super.init(frame: NSRect(x: 0, y: 0, width: 268, height: height))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        var top: CGFloat = 6
        for item in sourceMenu.items {
            let height: CGFloat = item.isSeparatorItem ? 12 : 24
            let frame = NSRect(x: 8, y: top, width: 252, height: height)
            if item.isSeparatorItem {
                let cell = NSMenuItemCell(textCell: "")
                cell.menuItem = item
                cell.drawSeparatorItem(withFrame: frame, in: self)
            } else {
                let color = item.isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor
                let title = NSMutableAttributedString(attributedString: item.attributedTitle ?? NSAttributedString(string: item.title))
                title.addAttributes([.font: NSFont.menuFont(ofSize: 13), .foregroundColor: color], range: NSRange(location: 0, length: title.length))
                title.draw(in: NSRect(x: 24, y: top + 4, width: 226, height: 19))
                if item.state == .on {
                    NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(paletteColors: [.labelColor]))?.draw(in: NSRect(x: 8, y: top + 6, width: 12, height: 12))
                }
                if !item.keyEquivalent.isEmpty {
                    let modifiers = item.keyEquivalentModifierMask
                    let legend = (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
                        + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "")
                        + item.keyEquivalent.uppercased()
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .right
                    NSAttributedString(string: legend, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: color, .paragraphStyle: paragraph])
                        .draw(in: NSRect(x: 206, y: top + 4, width: 42, height: 19))
                }
            }
            top += height
        }
    }
}
#endif

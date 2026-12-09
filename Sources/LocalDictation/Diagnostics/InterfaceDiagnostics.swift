#if DEBUG || MOON_DIAGNOSTICS
import AppKit
import DictationCore
import SwiftUI
import Synchronization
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
        if settingsOnly || ["edit-selection", "long-lists"].contains(ProcessInfo.processInfo.environment["LOCAL_DICTATION_RENDER_SET"]) { return }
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
        settings.learnedCorrections.update {
            $0.blockedBoosts = [.init(term: "Kustomer", original: "customers"), .init(term: "Supabase", original: "")]
        }
        try capture(LearnedCorrectionsSheet(settings: settings), name: "learned_corrections_blocked", directory: directory)
        settings.learnedCorrections.update { $0.corrections = [] }
        try capture(LearnedCorrectionsSheet(settings: settings), name: "learned_corrections_blocked_only", directory: directory)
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

    /// Rules shown in the AI pane's application list, without reading the installed applications.
    static let applicationRules = [
        AppExceptionEntry(id: "com.apple.MobileSMS", name: "Messages",
                          url: URL(fileURLWithPath: "/System/Applications/Messages.app"), builtIn: true),
        AppExceptionEntry(id: "com.apple.Notes", name: "Notes",
                          url: URL(fileURLWithPath: "/System/Applications/Notes.app"), builtIn: false),
    ]
    private static let customURL = "http://localhost:11434/v1"

    /// A long list of rules from system applications, for checking that long lists scroll inside their sections.
    static let manyApplicationRules: [AppExceptionEntry] = [
        ("com.apple.iCal", "Calendar", "/System/Applications/Calendar.app"), ("com.apple.mail", "Mail", "/System/Applications/Mail.app"),
        ("com.apple.Maps", "Maps", "/System/Applications/Maps.app"), ("com.apple.MobileSMS", "Messages", "/System/Applications/Messages.app"),
        ("com.apple.Music", "Music", "/System/Applications/Music.app"), ("com.apple.Notes", "Notes", "/System/Applications/Notes.app"),
        ("com.apple.Passwords", "Passwords", "/System/Applications/Passwords.app"),
        ("com.apple.reminders", "Reminders", "/System/Applications/Reminders.app"), ("com.apple.Safari", "Safari", "/Applications/Safari.app"),
        ("com.apple.Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app"),
        ("com.apple.TextEdit", "TextEdit", "/System/Applications/TextEdit.app"), ("com.apple.dt.Xcode", "Xcode", "/Applications/Xcode.app"),
    ].map { AppExceptionEntry(id: $0.0, name: $0.1, url: URL(fileURLWithPath: $0.2), builtIn: false) }

    /// Settings backed by files in `fixtureDirectory`, with cached model catalogs and a key store that never opens
    /// Keychain. No provider has a key until `showSavedKeys` names some. Nothing is read from or written to the user's
    /// own settings.
    static func makeFixtureSettings(fixtureDirectory: URL) throws -> DictationSettings {
        let catalogURL = fixtureDirectory.appendingPathComponent("catalog.json")
        var cache: [String: CloudModelCatalogStore.Cached] = [:]
        let catalogs: [CloudRepairProvider: [CloudModel]] = [
            .anthropic: [.init(id: "claude-haiku-5-5", title: "Claude Haiku 5.5"), .init(id: "claude-sonnet-5-5", title: "Claude Sonnet 5.5"),
                         .init(id: "claude-opus-5-5", title: "Claude Opus 5.5")],
            .openrouter: [.init(id: "openai/gpt-6-luna", title: "GPT-6 Luna", vendor: "OpenAI"),
                          .init(id: "sample/second", title: "Second model", vendor: "Sample")],
            .custom: [.init(id: "example-local", title: "example-local")],
        ]
        for (provider, models) in catalogs {
            let endpoint = provider.endpoint(customURL: customURL)!
            cache[endpoint.account.rawValue] = .init(models: models, loadedAt: Date(), baseURL: endpoint.baseURL)
        }
        try JSONEncoder().encode(cache).write(to: catalogURL)
        let store = CloudModelCatalogStore(fileURL: catalogURL, secrets: DiagnosticRepairKeyStatus())
        let settings = DictationSettings(fileURL: fixtureDirectory.appendingPathComponent("preview.json"), modelCatalogs: store)
        settings.configuration.profiles.defaultProfile = .chat
        settings.configuration.keepsHistory = true
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.textRepair.excludedApplications = ["com.apple.MobileSMS"]
        return settings
    }

    /// Shows `providers` as having saved keys and lists the local fixture server when `server` is set.
    static func showSavedKeys(_ providers: Set<CloudRepairProvider>, server: Bool = false, in settings: DictationSettings) {
        (settings.modelCatalogs.secrets as? DiagnosticRepairKeyStatus)?.saved.withLock { $0 = providers }
        settings.configuration.customServers = server ? [customURL] : []
        settings.modelCatalogs.discardCredentialLocations()
        settings.modelCatalogs.refresh(settings)
    }

    private static func renderSettings(directory: URL, fixtureDirectory: URL, captureWindow: Bool) throws {
        let settings = try makeFixtureSettings(fixtureDirectory: fixtureDirectory)
        // LOCAL_DICTATION_RENDER_SET=attention renders only the states that show problems, for comparing designs.
        let renderSet = ProcessInfo.processInfo.environment["LOCAL_DICTATION_RENDER_SET"]
        // Documentation renders the production Settings frames for docs/screenshots directly from the app's own window,
        // in both appearances.
        let documentation = renderSet == "documentation"
        for (theme, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            func pane(_ name: String, _ pane: SettingsPane, notices: SettingsNotices = .init(),
                      availability: AppleIntelligenceAvailability = .available, hasStoredHistory: Bool = false,
                      rules: [AppExceptionEntry] = applicationRules, sheet: NSAlert? = nil,
                      change: ((SettingsPresentation) -> Void)? = nil) throws {
                NSApp.appearance = NSAppearance(named: appearance)
                let presentation = SettingsPresentation(settings: settings, notices: notices, availability: availability)
                presentation.hasStoredHistory = hasStoredHistory
                presentation.diagnosticApplicationRules = rules
                let window = SettingsWindowController.makeWindow(SettingsTabViewController(presentation: presentation, initialPane: pane))
                window.appearance = NSAppearance(named: appearance)
                if captureWindow {
                    window.center()
                    window.makeKeyAndOrderFront(nil)
                    ApplicationPresence.activate()
                }
                window.layoutIfNeeded()
                if let sheet {
                    sheet.window.appearance = NSAppearance(named: appearance)
                    sheet.beginSheetModal(for: window) { _ in }
                }
                func runEvents(for seconds: TimeInterval) {
                    let deadline = Date().addingTimeInterval(seconds)
                    while Date() < deadline {
                        if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
                        NSApp.updateWindows()
                    }
                }
                runEvents(for: sheet == nil ? 0.45 : 0.9)
                // A change made while the window is on screen exercises the live update path, not only the first layout.
                if let change {
                    change(presentation)
                    runEvents(for: 0.6)
                }
                window.layoutIfNeeded()
                window.makeFirstResponder(nil)
                // LOCAL_DICTATION_DUMP_ACCESSIBILITY=1 writes the accessibility tree VoiceOver reads, beside each image.
                if ProcessInfo.processInfo.environment["LOCAL_DICTATION_DUMP_ACCESSIBILITY"] == "1", theme == "dark" {
                    try accessibilityLines(window, depth: 0).joined(separator: "\n")
                        .write(to: directory.appendingPathComponent(name + "_accessibility.txt"), atomically: true, encoding: .utf8)
                }
                guard let frame = window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
                if captureWindow && !documentation {
                    let output = directory.appendingPathComponent(name + "_" + theme + ".png")
                    try captureWindowImage(window.windowNumber, to: output)
                    if let sheet {
                        // A sheet is its own window. Both are captured by window number, so other windows on screen
                        // never appear, and the sheet is drawn over the parent where it sits.
                        let sheetOutput = directory.appendingPathComponent(name + "_" + theme + "_sheet.png")
                        try captureWindowImage(sheet.window.windowNumber, to: sheetOutput)
                        try composite(sheetOutput, over: output, at: NSPoint(
                            x: sheet.window.frame.minX - window.frame.minX, y: window.frame.maxY - sheet.window.frame.maxY),
                            parentWidth: window.frame.width)
                        try FileManager.default.removeItem(at: sheetOutput)
                    }
                } else { try capture(frame, name: name + "_" + theme, directory: directory) }
                if let sheet { window.endSheet(sheet.window) }
                window.close()
            }
            /// The AI pane on first run, with keys for both tasks, and with each task on a different provider. The
            /// documentation set renders the first two.
            func aiPanes(documentation: Bool = false) throws {
                showSavedKeys([], in: settings)
                settings.configuration.textRepair.mode = .appleIntelligence
                settings.configuration.selectionEdit.mode = .followRepair
                try pane("ai_first_run", .ai)
                showSavedKeys([.anthropic, .openrouter], server: true, in: settings)
                let anthropic = CloudRepairProvider.anthropic.endpoint()!
                settings.configuration.setRoute(.model(anthropic, ""), for: .repair)
                settings.configuration.setRoute(.model(anthropic, "claude-sonnet-5-5"), for: .selectionEdit)
                try pane("ai_configured", .ai)
                if documentation { return }
                settings.configuration.setRoute(.model(CloudRepairProvider.openrouter.endpoint()!, ""), for: .repair)
                settings.configuration.setRoute(.model(CloudRepairProvider.custom.endpoint(customURL: customURL)!, ""), for: .selectionEdit)
                try pane("ai_two_providers", .ai)
                showSavedKeys([], in: settings)
                settings.configuration.textRepair.mode = .appleIntelligence
                settings.configuration.selectionEdit.mode = .followRepair
            }
            /// Ten app rules; then eight excluded apps and six providers, with the AI pane scrolled to neither end.
            func longListPanes() throws {
                try pane("text_ten_rules", .text, rules: Array(manyApplicationRules.prefix(10)))
                try pane("text_four_rules", .text, rules: Array(manyApplicationRules.prefix(4)))
                let excluded = settings.configuration.textRepair.excludedApplications
                settings.configuration.textRepair.excludedApplications = Set(manyApplicationRules.prefix(8).map(\.id))
                showSavedKeys([.anthropic, .openai, .openrouter], in: settings)
                settings.configuration.customServers = [customURL, "http://localhost:8080/v1", "https://models.example.com/v1"]
                settings.configuration.setRoute(.model(CloudRepairProvider.anthropic.endpoint()!, ""), for: .repair)
                try pane("ai_long_lists", .ai, rules: manyApplicationRules)
                settings.configuration.textRepair.excludedApplications = excluded
                showSavedKeys([], in: settings)
                settings.configuration.textRepair.mode = .appleIntelligence
                settings.configuration.selectionEdit.mode = .followRepair
            }
            /// Each fixture state in turn, then the clean state again.
            func attentionPanes(_ fixtures: [SettingsAttentionFixture]) throws {
                for fixture in fixtures {
                    fixture.apply(to: settings)
                    try pane(fixture.name, fixture.pane, notices: fixture.notices, availability: fixture.availability,
                             change: fixture.change)
                }
                SettingsAttentionFixture.clean.apply(to: settings)
            }
            settings.configuration.textRepair.mode = .appleIntelligence
            showSavedKeys([], in: settings)
            settings.configuration.selectionEdit.mode = .followRepair
            if renderSet == "edit-selection" {
                settings.configuration.editModifierChord = ModifierChord([.function, .control])
                try pane("general", .general)
                try aiPanes()
                continue
            }
            // LOCAL_DICTATION_RENDER_SET=long-lists renders every list long enough to scroll inside its section.
            if renderSet == "long-lists" {
                try longListPanes()
                continue
            }
            if renderSet == "attention" {
                try attentionPanes(SettingsAttentionFixture.attention)
                continue
            }
            try pane("general", .general)
            try pane("text", .text)
            if documentation {
                try aiPanes(documentation: true)
                try pane("history", .history)
                continue
            }
            try pane("history", .history)
            // A built-in rule changed from its default shows the reset button.
            settings.configuration.profiles.overrides["com.apple.MobileSMS"] = .verbatim
            try pane("text_rule_changed", .text)
            settings.configuration.profiles.overrides["com.apple.MobileSMS"] = nil
            try pane("ai_apple_intelligence_off", .ai, availability: .disabledInSystemSettings)
            try pane("general_downloading", .general, notices: .init(model: .installing(.downloading, fraction: 0.42)))
            try pane("general_failed", .general, notices: .init(model: .failed(.download, message: "Unavailable")))
            try pane("general_save_failed", .general, sheet: SettingsWindowController.makeSaveFailureAlert())
            try pane("general_load_failed", .general, notices: .init(model: .failed(.load, message: "Unavailable")))
            settings.configuration.keepsHistory = false
            try pane("history_off_with_saved_dictations", .history, hasStoredHistory: true)
            try pane("history_off_empty", .history)
            settings.configuration.keepsHistory = true
            try attentionPanes(SettingsAttentionFixture.attention.filter { $0.name.hasPrefix("attention_") })
            try aiPanes()
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    static func renderMenu(directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let states: [(String, StatusMenu.State)] = [
            ("menu", .init(canPaste: true, showsHistory: true)),
            ("menu_edit_selection", .init(offersEditSelection: true, canPaste: true, showsHistory: true)),
            ("menu_edit_selection_modifiers", .init(offersEditSelection: true,
                editShortcut: ModifierChord([.function, .control]).map(RecordedShortcut.modifiers), canPaste: true, showsHistory: true)),
            ("menu_edit_selection_chord", .init(offersEditSelection: true,
                editShortcut: .key(KeyChord(keyCode: 14, modifiers: [.option, .shift])), canPaste: true, showsHistory: true)),
            ("menu_empty", .init()),
            ("menu_recording", .init(recording: true, canPaste: true)),
            ("menu_paused", .init(canPaste: true, showsHistory: true, paused: true)),
            ("menu_secure_input", .init(canPaste: true, showsHistory: true,
                                        secureInput: .init(processIdentifier: nil, applicationName: "1Password"))),
            ("menu_update_available", .init(canPaste: true, showsHistory: true, hasPendingUpdate: true)),
            ("menu_failure", .init(canPaste: true, showsHistory: true, failure: FailureMessage.submissionHeldBack)),
        ]
        for (name, state) in states {
            let menu = NSMenu()
            StatusMenu.populate(menu, state: state, target: nil)
            try capture(MenuDiagnosticView(menu: menu), name: name, directory: directory)
        }
        try "Production NSMenu model with AppKit text, symbols, subtitles, badges and separators, dark at 2x. Tracking and compositor vibrancy need a desktop check.\n"
            .write(to: directory.appendingPathComponent("render.txt"), atomically: true, encoding: .utf8)
    }

    static func renderReleaseNotes(directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (theme, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            let window = ReleaseNotesWindowController.makeWindow()
            window.appearance = NSAppearance(named: appearance)
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
            guard let frame = window.contentView?.superview else { throw CocoaError(.fileWriteUnknown) }
            try capture(frame, name: "release_notes_" + theme, directory: directory)
        }
    }

    /// Each Settings tab glyph with and without its warning, as its own pixels at 1x and 2x. An enlarged copy of both
    /// follows, so the 1x pixels can be judged on any display.
    static func renderTabIcons(directory: URL) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let panes = SettingsPane.allCases, cell = 224, sheetWidth = cell * panes.count, sheetHeight = cell * 4
        guard let sheet = CGContext(data: nil, width: sheetWidth, height: sheetHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        sheet.setFillColor(CGColor(gray: 0.16, alpha: 1))
        sheet.fill(CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight))
        sheet.interpolationQuality = .none
        for (column, pane) in panes.enumerated() {
            for (row, variant) in [(1, false), (2, false), (1, true), (2, true)].enumerated() {
                let (scale, warning) = variant
                let image = SettingsTabGlyph.image(for: pane, showsWarning: warning)
                guard let glyph = image.representations.compactMap({ $0 as? NSBitmapImageRep })
                    .first(where: { $0.pixelsWide == 24 * scale }), let mask = glyph.cgImage else { throw CocoaError(.fileReadCorruptFile) }
                let name = "tab_\(pane.rawValue)\(warning ? "_warning" : "")_\(scale)x"
                try glyph.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
                // The toolbar tints the template, so the sheet draws its alpha in a light gray.
                let box = CGRect(x: column * cell + 16, y: sheetHeight - (row + 1) * cell + 16, width: 192, height: 192)
                sheet.saveGState()
                sheet.beginTransparencyLayer(in: box, auxiliaryInfo: nil)
                sheet.draw(mask, in: box)
                sheet.setBlendMode(.sourceIn)
                sheet.setFillColor(CGColor(gray: 0.8, alpha: 1))
                sheet.fill(box)
                sheet.endTransparencyLayer()
                sheet.restoreGState()
            }
        }
        guard let result = sheet.makeImage(),
              let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: directory.appendingPathComponent("tab_icons.png"))
        try "Columns: general, text, ai, history. Rows: 1x ×8, 2x ×4, 1x with warning ×8, 2x with warning ×4.\n"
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

    /// Each accessibility element under `object` with its role, label, value and help, indented by depth. The
    /// accessors are read through key-value coding, which every AppKit and SwiftUI accessibility element answers.
    private static func accessibilityLines(_ object: Any, depth: Int) -> [String] {
        guard depth < 60, let object = object as? NSObject else { return [] }
        func read(_ key: String) -> Any? {
            object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
        }
        let role = read("accessibilityRole") as? String ?? "?"
        let label = read("accessibilityLabel") as? String ?? ""
        let title = read("accessibilityTitle") as? String ?? ""
        let value = read("accessibilityValue").map { "\($0)" } ?? ""
        let help = read("accessibilityHelp") as? String ?? ""
        let isElement = read("isAccessibilityElement") as? Bool ?? false
        var lines: [String] = []
        if isElement || !label.isEmpty || !title.isEmpty {
            var line = String(repeating: "  ", count: depth) + role
            if !label.isEmpty { line += " label=\"\(label)\"" }
            if !title.isEmpty { line += " title=\"\(title)\"" }
            if !value.isEmpty { line += " value=\"\(value)\"" }
            if !help.isEmpty { line += " help=\"\(help.replacingOccurrences(of: "\n", with: " | "))\"" }
            lines.append(line)
        }
        for child in read("accessibilityChildren") as? [Any] ?? [] { lines += accessibilityLines(child, depth: depth + 1) }
        return lines
    }

    private static func captureWindowImage(_ windowNumber: Int, to output: URL) throws {
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", String(windowNumber), output.path]
        try capture.run()
        capture.waitUntilExit()
        guard capture.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Draws the image at `overlay` onto the image at `base`, offset by `point` in window points from the top left.
    private static func composite(_ overlay: URL, over base: URL, at point: NSPoint, parentWidth: CGFloat) throws {
        guard let baseImage = NSImage(contentsOf: base)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let overlayImage = NSImage(contentsOf: overlay)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: baseImage.width, height: baseImage.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileReadCorruptFile) }
        let scale = CGFloat(baseImage.width) / parentWidth
        let height = CGFloat(baseImage.height)
        context.draw(baseImage, in: CGRect(x: 0, y: 0, width: CGFloat(baseImage.width), height: height))
        let size = CGSize(width: CGFloat(overlayImage.width), height: CGFloat(overlayImage.height))
        context.draw(overlayImage, in: CGRect(x: point.x * scale, y: height - point.y * scale - size.height, width: size.width, height: size.height))
        guard let result = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: base)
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
final class DiagnosticRepairKeyStatus: RepairSecretStoring {
    let saved = Mutex<Set<CloudRepairProvider>>([])
    func hasKey(for provider: RepairCredentialAccount) throws -> Bool {
        saved.withLock { saved in saved.contains { $0.endpoint()?.account == provider } }
    }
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
        let height = menu.items.reduce(CGFloat(12)) { $0 + Self.height(of: $1) }
        super.init(frame: NSRect(x: 0, y: 0, width: 268, height: height))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private static func subtitleLines(of item: NSMenuItem) -> Int {
        item.subtitle?.split(separator: "\n").count ?? 0
    }

    private static func height(of item: NSMenuItem) -> CGFloat {
        item.isSeparatorItem ? 12 : 24 + 16 * CGFloat(subtitleLines(of: item))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        var top: CGFloat = 6
        for item in sourceMenu.items {
            let height = Self.height(of: item)
            let frame = NSRect(x: 8, y: top, width: 252, height: height)
            if item.isSeparatorItem {
                let cell = NSMenuItemCell(textCell: "")
                cell.menuItem = item
                cell.drawSeparatorItem(withFrame: frame, in: self)
            } else {
                let color = item.isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor
                // The symbol column, as AppKit draws a menu whose items have images and no state column.
                var titleX: CGFloat = 20
                if let image = item.image {
                    let symbol = image.isTemplate ? image.withSymbolConfiguration(.init(paletteColors: [color])) ?? image : image
                    let size = symbol.size
                    symbol.draw(in: NSRect(x: 18 + (16 - size.width) / 2, y: top + (24 - size.height) / 2, width: size.width, height: size.height))
                    titleX = 42
                }
                let title = NSMutableAttributedString(attributedString: item.attributedTitle ?? NSAttributedString(string: item.title))
                title.addAttributes([.font: NSFont.menuFont(ofSize: 13), .foregroundColor: color], range: NSRange(location: 0, length: title.length))
                title.draw(in: NSRect(x: titleX, y: top + 4, width: 250 - titleX, height: 19))
                if let subtitle = item.subtitle {
                    NSAttributedString(string: subtitle, attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
                        .draw(in: NSRect(x: titleX, y: top + 21, width: 250 - titleX, height: 16 * CGFloat(Self.subtitleLines(of: item))))
                }
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .right
                if !item.keyEquivalent.isEmpty {
                    let modifiers = item.keyEquivalentModifierMask
                    let legend = (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
                        + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "")
                        + item.keyEquivalent.uppercased()
                    NSAttributedString(string: legend, attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: color, .paragraphStyle: paragraph])
                        .draw(in: NSRect(x: 196, y: top + 4, width: 52, height: 19))
                } else if let badge = item.badge?.stringValue {
                    NSAttributedString(string: badge, attributes: [.font: NSFont.menuFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
                                                                   .paragraphStyle: paragraph])
                        .draw(in: NSRect(x: 176, y: top + 5, width: 72, height: 18))
                }
            }
            top += height
        }
    }
}
#endif

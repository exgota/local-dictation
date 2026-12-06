#if DEBUG || MOON_DIAGNOSTICS
import AppKit
import SwiftUI

/// A state of Settings, shared by the attention renders and the interactive preview.
struct SettingsAttentionFixture {
    let name: String
    let pane: SettingsPane
    var notices = SettingsNotices()
    var availability = AppleIntelligenceAvailability.available
    var update: String?
    var folderEnabled = false
    var folderFailed = false
    /// A change made while the window is on screen, to exercise the live update path.
    var change: (@MainActor (SettingsPresentation) -> Void)?

    /// Sets the parts of `settings` a fixture controls. The folder comes first, because changing it clears a failure.
    @MainActor func apply(to settings: DictationSettings) {
        settings.pendingUpdateVersion = update
        settings.configuration.transcriptFolder.isEnabled = folderEnabled
        settings.failedTranscriptFolder = folderFailed ? settings.configuration.transcriptFolder.url : nil
    }

    static let clean = Self(name: "general", pane: .general)

    /// The states rendered by `LOCAL_DICTATION_RENDER_SET=attention`, in render order.
    static let attention: [Self] = [
        clean,
        .init(name: "general_downloading", pane: .general, notices: .init(model: .installing(.downloading, fraction: 0.42))),
        .init(name: "general_failed", pane: .general, notices: .init(model: .failed(.download, message: "Unavailable"))),
        .init(name: "attention_one_problem", pane: .general, notices: .init(microphoneOff: true)),
        .init(name: "attention_update_only", pane: .general, update: "1.4"),
        .init(name: "attention_all_problems", pane: .general,
              notices: .init(accessibilityOff: true, microphoneOff: true, model: .notInstalled, functionKeyConflict: true),
              availability: .disabledInSystemSettings, update: "1.4", folderEnabled: true, folderFailed: true),
        .init(name: "attention_folder", pane: .history, folderEnabled: true, folderFailed: true),
        .init(name: "attention_other_tab", pane: .history, notices: .init(microphoneOff: true), availability: .disabledInSystemSettings),
        .init(name: "attention_repair", pane: .repair, availability: .disabledInSystemSettings),
        // Opens with microphone access off, then access is granted while the window is shown.
        .init(name: "attention_resolved_live", pane: .general, notices: .init(microphoneOff: true), change: { $0.notices = .init() }),
    ]
}

/// Opens Settings in a fixture state and leaves it open for clicking: no capture and no quitting until the window is
/// closed. Settings live in a temporary folder, the key store never opens Keychain, the remembered tab is not written,
/// and every fix is simulated in place instead of opening System Settings, downloading or updating.
@MainActor enum SettingsPreview {
    private static var retained: [AnyObject] = []

    static func run(fixture name: String) throws {
        guard let fixture = SettingsAttentionFixture.attention.first(where: { $0.name == name }) else {
            let names = SettingsAttentionFixture.attention.map(\.name).joined(separator: ", ")
            print("Unknown fixture “\(name)”. Fixtures: \(names)")
            exit(2)
        }
        // Each simulated action prints a line; flush per line so a redirected log reads live.
        setvbuf(stdout, nil, _IOLBF, 0)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)
        switch ProcessInfo.processInfo.environment["LOCAL_DICTATION_PREVIEW_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        let fixtureDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        let settings = try InterfaceDiagnostics.makeFixtureSettings(fixtureDirectory: fixtureDirectory)
        settings.configuration.textRepair.mode = .appleIntelligence
        fixture.apply(to: settings)

        let simulator = SettingsPreviewSimulator()
        let presentation = SettingsPresentation(settings: settings, notices: fixture.notices, availability: fixture.availability,
                                                actions: simulator.actions)
        simulator.presentation = presentation
        presentation.diagnosticApplicationRules = InterfaceDiagnostics.applicationRules
        let window = SettingsWindowController.makeWindow(SettingsTabViewController(presentation: presentation, initialPane: fixture.pane))
        NSApp.mainMenu = menu()
        let center = NotificationCenter.default
        let closing = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        let terminating = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            try? FileManager.default.removeItem(at: fixtureDirectory)
        }
        retained = [simulator, presentation, window, closing as AnyObject, terminating as AnyObject]
        window.center()
        window.makeKeyAndOrderFront(nil)
        ApplicationPresence.activate()
        if let change = fixture.change {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { change(presentation) }
        }
        print("Previewing \(fixture.name). Fixes are simulated. Close the window or press Command-Q to quit.")
        NSApp.run()
    }

    private static func menu() -> NSMenu {
        let menu = NSMenu()
        let applicationItem = NSMenuItem()
        let applicationMenu = NSMenu()
        applicationMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        applicationMenu.addItem(withTitle: "Quit Settings Preview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        applicationItem.submenu = applicationMenu
        menu.addItem(applicationItem)
        return menu
    }
}

/// The preview's stand-ins for the app's actions. Each prints what the app would do, then shows the problem resolved,
/// so the way each design clears itself can be watched.
@MainActor final class SettingsPreviewSimulator {
    weak var presentation: SettingsPresentation?
    private var downloadTask: Task<Void, Never>?

    var actions: SettingsActions {
        SettingsActions(
            showHistory: { print("Preview: the History window would open.") },
            openPermission: { [weak self] anchor in self?.grant(anchor) },
            download: { [weak self] in self?.download() },
            cancelDownload: { [weak self] in self?.cancelDownload() },
            checkForUpdates: { [weak self] in
                print("Preview: the updater would install version \(self?.presentation?.settings.pendingUpdateVersion ?? "?").")
                self?.presentation?.settings.pendingUpdateVersion = nil
            },
            openURL: { [weak self] url in self?.open(url) })
    }

    private func grant(_ anchor: String) {
        print("Preview: System Settings would open at \(anchor). Simulating access being granted.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let presentation = self?.presentation else { return }
            if anchor == PermissionMonitor.microphoneSettingsAnchor { presentation.notices.microphoneOff = false }
            if anchor == PermissionMonitor.accessibilitySettingsAnchor { presentation.notices.accessibilityOff = false }
        }
    }

    private func open(_ url: URL) {
        print("Preview: would open \(url.absoluteString). Simulating the setting being changed.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let presentation = self?.presentation else { return }
            if url == SettingsAttention.keyboardSettingsURL { presentation.notices.functionKeyConflict = false }
            if url == SettingsAttention.appleIntelligenceSettingsURL { presentation.availability = .available }
        }
    }

    private func download() {
        print("Preview: simulating the speech model download.")
        downloadTask?.cancel()
        downloadTask = Task { @MainActor [weak self] in
            for step in 0..<40 {
                self?.presentation?.notices.model = .installing(.downloading, fraction: Double(step) / 40)
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            self?.presentation?.notices.model = .ready
        }
    }

    private func cancelDownload() {
        print("Preview: download cancelled.")
        downloadTask?.cancel()
        presentation?.notices.model = .notInstalled
    }
}
#endif

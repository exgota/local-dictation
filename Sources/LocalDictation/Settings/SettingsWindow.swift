import AppKit
import SwiftUI

@MainActor struct SettingsContext {
    let settings: DictationSettings
    let permissions: PermissionMonitor
    let model: ModelController
    let controller: DictationController
}

@MainActor final class SettingsWindowController: NSWindowController {
    init(context: SettingsContext, checkForUpdates: @escaping () -> Void, showHistory: @escaping () -> Void) {
        let hosting = NSHostingController(rootView: SettingsRootView(context: context, checkForUpdates: checkForUpdates, showHistory: showHistory))
        hosting.sizingOptions = []
        let window = Self.makeWindow(hosting)
        window.setFrameAutosaveName("Settings")
        super.init(window: window)
    }

    static func makeWindow(_ hosting: NSViewController) -> NSWindow {
        let size = NSSize(width: 680, height: 500)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Local Dictation Settings"
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "Settings")
        window.toolbarStyle = .unified
        window.contentViewController = hosting
        window.setContentSize(size)
        return window
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show() {
        if window?.isVisible != true, let window {
            let frame = NSScreen.screenWithMouse().visibleFrame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2,
                                          y: max(frame.minY, frame.maxY - window.frame.height - 120)))
        }
        showWindow(nil)
        if let window { ApplicationPresence.shared.bringToFront(window) }
    }
}

private struct SettingsRootView: View {
    let context: SettingsContext
    let checkForUpdates: () -> Void
    let showHistory: () -> Void
    @State private var availability = FoundationModelsRepairer.availability
    @State private var functionKeyConflict = false
    @ObservedObject var permissions: PermissionMonitor
    @ObservedObject var model: ModelController

    init(context: SettingsContext, checkForUpdates: @escaping () -> Void, showHistory: @escaping () -> Void) {
        self.checkForUpdates = checkForUpdates
        self.context = context
        self.showHistory = showHistory
        permissions = context.permissions
        model = context.model
    }

    var body: some View {
        SettingsView(settings: context.settings,
                     notices: SettingsNotices(accessibilityOff: !permissions.accessibilityGranted,
                                              microphoneOff: !permissions.microphoneGranted, model: model.state, functionKeyConflict: functionKeyConflict),
                     availability: availability,
                     showHistory: showHistory,
                     suspendShortcuts: { context.controller.setHotkeysSuspended($0, for: .shortcutCapture) },
                     previewSound: { context.controller.playStartCuePreview() },
                     openPermission: { permissions.openSystemSettings(anchor: $0) },
                     download: { model.install() }, cancelDownload: { model.cancelInstallation() }, checkForUpdates: checkForUpdates)
            .onAppear { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if (note.object as? NSWindow)?.frameAutosaveName == "Settings" { refresh() }
            }
    }

    private func refresh() {
        availability = FoundationModelsRepairer.availability
        let usage = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? NSNumber
        functionKeyConflict = (usage?.intValue ?? 0) != 0
        context.settings.modelCatalogs.load(context.settings)
    }
}
